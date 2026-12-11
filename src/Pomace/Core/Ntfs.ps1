#Requires -Version 5.1
<#
.SYNOPSIS
    Raw NTFS access for $MFT and $LogFile.
.DESCRIPTION
    Live $MFT cannot be opened through the file system namespace: the volume metadata
    files are held by the NTFS driver. The only portable way to read them without
    third-party binaries is to read the raw volume, parse the boot sector, follow the
    $MFT data runs and copy the requested record.

    Parsing is deliberately split into pure functions that take byte[] so the logic can
    be unit tested with synthetic buffers, without an elevated session or a real volume.
#>

Set-StrictMode -Off

function Read-PomaceUInt16 {
    [CmdletBinding()]
    [OutputType([uint16])]
    param([byte[]] $Buffer, [int] $Offset)
    return [System.BitConverter]::ToUInt16($Buffer, $Offset)
}

function Read-PomaceUInt32 {
    [CmdletBinding()]
    [OutputType([uint32])]
    param([byte[]] $Buffer, [int] $Offset)
    return [System.BitConverter]::ToUInt32($Buffer, $Offset)
}

function Read-PomaceInt64 {
    [CmdletBinding()]
    [OutputType([int64])]
    param([byte[]] $Buffer, [int] $Offset)
    return [System.BitConverter]::ToInt64($Buffer, $Offset)
}

function Read-PomaceNtfsBootInfo {
    <#
    .SYNOPSIS
        Parses an NTFS boot sector.
    .OUTPUTS
        Hashtable with BytesPerSector, SectorsPerCluster, BytesPerCluster, MftLcn,
        RecordSize, TotalSectors, IsNtfs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][byte[]] $BootSector
    )

    if ($BootSector.Length -lt 512) { throw "Boot sector must be at least 512 bytes (got $($BootSector.Length))" }

    $oem = [System.Text.Encoding]::ASCII.GetString($BootSector, 3, 8)
    $isNtfs = ($oem -eq 'NTFS    ')

    $bytesPerSector = [int](Read-PomaceUInt16 -Buffer $BootSector -Offset 0x0B)
    $sectorsPerCluster = [int]$BootSector[0x0D]
    if ($bytesPerSector -le 0) { $bytesPerSector = 512 }
    if ($sectorsPerCluster -le 0) { $sectorsPerCluster = 8 }

    $bytesPerCluster = $bytesPerSector * $sectorsPerCluster
    $mftLcn = Read-PomaceInt64 -Buffer $BootSector -Offset 0x30

    # A negative value means "2^-n bytes"; a positive value means "n clusters".
    # The field is a signed byte, but [sbyte] in PowerShell refuses 128..255 instead of
    # reinterpreting the bits, so the two's-complement conversion is done by hand.
    $clustersPerRecordRaw = [int]$BootSector[0x40]
    $clustersPerRecord = if ($clustersPerRecordRaw -gt 127) { $clustersPerRecordRaw - 256 } else { $clustersPerRecordRaw }
    $recordSize = if ($clustersPerRecord -gt 0) {
        $clustersPerRecord * $bytesPerCluster
    } else {
        [int][Math]::Pow(2, [Math]::Abs($clustersPerRecord))
    }
    if ($recordSize -le 0) { $recordSize = 1024 }

    return @{
        IsNtfs            = $isNtfs
        OemId             = $oem
        BytesPerSector    = $bytesPerSector
        SectorsPerCluster = $sectorsPerCluster
        BytesPerCluster   = $bytesPerCluster
        MftLcn            = $mftLcn
        RecordSize        = $recordSize
        TotalSectors      = (Read-PomaceInt64 -Buffer $BootSector -Offset 0x28)
    }
}

function Get-PomaceNtfsRunlist {
    <#
    .SYNOPSIS
        Decodes an NTFS mapping-pairs runlist.
    .DESCRIPTION
        Each entry starts with a header byte: low nibble is the byte width of the cluster
        count, high nibble the byte width of the (signed, relative) LCN delta. A zero byte
        terminates the list, and a zero delta width marks a sparse run.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][byte[]] $Buffer,
        [int] $Offset = 0,
        [int] $MaxBytes = 0
    )

    $runs = New-Object System.Collections.ArrayList
    $position = $Offset
    $limit = if ($MaxBytes -gt 0) { [Math]::Min($Buffer.Length, $Offset + $MaxBytes) } else { $Buffer.Length }
    $previousLcn = 0L
    $guard = 0

    while ($position -lt $limit) {
        $guard++
        if ($guard -gt 100000) { break }

        $header = [int]$Buffer[$position]
        $position++
        if ($header -eq 0) { break }

        $countBytes = $header -band 0x0F
        $deltaBytes = ($header -shr 4) -band 0x0F
        if ($countBytes -eq 0) { break }
        if ($position + $countBytes + $deltaBytes -gt $limit) { break }

        $clusterCount = 0L
        for ($i = 0; $i -lt $countBytes; $i++) {
            $clusterCount = $clusterCount -bor ([long]$Buffer[$position + $i] -shl (8 * $i))
        }
        $position += $countBytes

        $delta = 0L
        if ($deltaBytes -gt 0) {
            if ($deltaBytes -ge 8) {
                # A 64-bit shift cannot be sign-extended with -shl, so read it directly.
                $delta = [System.BitConverter]::ToInt64($Buffer, $position)
            } else {
                $raw = 0L
                for ($i = 0; $i -lt $deltaBytes; $i++) {
                    $raw = $raw -bor ([long]$Buffer[$position + $i] -shl (8 * $i))
                }
                # Sign extend.
                $signBit = [long]1 -shl (8 * $deltaBytes - 1)
                if (($raw -band $signBit) -ne 0) {
                    $raw = $raw - ([long]1 -shl (8 * $deltaBytes))
                }
                $delta = $raw
            }
            $position += $deltaBytes
        }

        if ($clusterCount -le 0) { continue }

        $lcn = if ($deltaBytes -eq 0) { -1L } else { $previousLcn + $delta }
        if ($lcn -ge 0) { $previousLcn = $lcn }

        [void]$runs.Add([pscustomobject]@{
            Lcn    = $lcn
            Length = $clusterCount
        })
    }

    return @($runs)
}

function Get-PomaceNtfsRecordAttribute {
    <#
    .SYNOPSIS
        Parses the attributes of one FILE record.
    .OUTPUTS
        Array of hashtables: Type, NonResident, NameLength, Length, RealSize,
        AllocatedSize, RunlistOffset, ValueLength, ValueOffset, DataOffset.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][byte[]] $Record
    )

    if ($Record.Length -lt 48) { return @() }
    $signature = [System.Text.Encoding]::ASCII.GetString($Record, 0, 4)
    if ($signature -ne 'FILE') { return @() }

    $firstAttribute = [int](Read-PomaceUInt16 -Buffer $Record -Offset 0x04)
    if ($firstAttribute -le 0 -or $firstAttribute -ge $Record.Length) { return @() }

    $attributes = New-Object System.Collections.ArrayList
    $position = $firstAttribute
    $guard = 0

    while ($position + 8 -le $Record.Length) {
        $guard++
        if ($guard -gt 512) { break }

        $type = Read-PomaceUInt32 -Buffer $Record -Offset $position
        # 0xFFFFFFFF is the end marker. Compare against the UInt32 value: the literal is
        # parsed as Int32 (-1) and comparing it with a UInt32 throws.
        if ($type -eq [uint32]::MaxValue) { break }

        $length = [int](Read-PomaceUInt32 -Buffer $Record -Offset ($position + 4))
        if ($length -le 0 -or ($position + $length) -gt $Record.Length) { break }

        $nonResident = [int]$Record[$position + 0x08]
        $nameLength = [int]$Record[$position + 0x09]

        $attribute = [ordered]@{
            Type          = [uint32]$type
            Length        = $length
            NonResident   = $nonResident
            NameLength    = $nameLength
            Flags         = (Read-PomaceUInt16 -Buffer $Record -Offset ($position + 0x0C))
            Offset        = $position
            RealSize      = 0L
            AllocatedSize = 0L
            RunlistOffset = 0
            ValueLength   = 0
            ValueOffset   = 0
        }

        if ($nonResident -ne 0) {
            $attribute.RunlistOffset = [int](Read-PomaceUInt16 -Buffer $Record -Offset ($position + 0x20))
            $attribute.AllocatedSize = Read-PomaceInt64 -Buffer $Record -Offset ($position + 0x28)
            $attribute.RealSize = Read-PomaceInt64 -Buffer $Record -Offset ($position + 0x30)
        } else {
            $attribute.ValueLength = [int](Read-PomaceUInt32 -Buffer $Record -Offset ($position + 0x10))
            $attribute.ValueOffset = [int](Read-PomaceUInt16 -Buffer $Record -Offset ($position + 0x14))
        }

        [void]$attributes.Add([pscustomobject]$attribute)
        $position += $length
    }

    return @($attributes)
}

function Get-PomaceNtfsDataRuns {
    <#
    .SYNOPSIS
        Returns the unnamed $DATA stream of a FILE record: its runs and real size.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][byte[]] $Record
    )

    $attributes = Get-PomaceNtfsRecordAttribute -Record $Record
    $data = $attributes | Where-Object { $_.Type -eq 0x80 -and $_.NameLength -eq 0 } | Select-Object -First 1
    if (-not $data) { return $null }
    if ($data.NonResident -eq 0) { return $null }

    $runs = Get-PomaceNtfsRunlist -Buffer $Record -Offset ($data.Offset + $data.RunlistOffset) -MaxBytes ($data.Length - $data.RunlistOffset)
    return [pscustomobject]@{
        RealSize      = $data.RealSize
        AllocatedSize = $data.AllocatedSize
        Runs          = @($runs)
        BytesPerRun   = 0
    }
}

function Get-PomaceNtfsVolumeOffset {
    <#
    .SYNOPSIS
        Maps a linear byte offset inside a runlist to an absolute volume offset.
    .OUTPUTS
        Absolute byte offset, or -1 when the offset falls in a sparse run or past the end.
    #>
    [CmdletBinding()]
    [OutputType([long])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][object[]] $Runs,
        [Parameter(Mandatory = $true)][long] $LinearOffset,
        [Parameter(Mandatory = $true)][int] $BytesPerCluster
    )

    $remaining = $LinearOffset
    foreach ($run in $Runs) {
        $runBytes = [long]$run.Length * $BytesPerCluster
        if ($remaining -lt $runBytes) {
            if ($run.Lcn -lt 0) { return -1 }
            return ([long]$run.Lcn * $BytesPerCluster) + $remaining
        }
        $remaining -= $runBytes
    }
    return -1
}

function Read-PomaceNtfsVolumeBytes {
    <#
    .SYNOPSIS
        Reads an exact number of bytes from a raw volume stream at an absolute offset.
    #>
    [CmdletBinding()]
    [OutputType([byte[]])]
    param(
        [Parameter(Mandatory = $true)][System.IO.Stream] $Stream,
        [Parameter(Mandatory = $true)][long] $Offset,
        [Parameter(Mandatory = $true)][int] $Count
    )

    $buffer = New-Object byte[] $Count
    [void]$Stream.Seek($Offset, [System.IO.SeekOrigin]::Begin)
    $total = 0
    while ($total -lt $Count) {
        $read = $Stream.Read($buffer, $total, $Count - $total)
        if ($read -le 0) { break }
        $total += $read
    }
    if ($total -lt $Count) {
        $trimmed = New-Object byte[] $total
        [System.Array]::Copy($buffer, $trimmed, $total)
        return $trimmed
    }
    return $buffer
}

function Export-PomaceNtfsSystemFile {
    <#
    .SYNOPSIS
        Copies a metadata file ($MFT = record 0, $LogFile = record 2, ...) from a raw volume.
    .DESCRIPTION
        Requires an elevated context and read access to \\.\<drive>. The MFT itself is
        located through the boot sector; any other metadata record is located through the
        MFT runlist, which is why record 0 is parsed first in both cases.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Volume,
        [Parameter(Mandatory = $true)][int] $RecordIndex,
        [Parameter(Mandatory = $true)][string] $Destination,
        [long] $MaxBytes = 0,
        [int] $ChunkSize = 4194304
    )

    $result = [pscustomobject]@{
        Status     = 'failed'
        Bytes      = 0L
        Error      = $null
        RecordSize = 0
        RunCount   = 0
    }

    $device = '\\.\' + $Volume.TrimEnd('\')
    $stream = $null
    try {
        $stream = [System.IO.File]::Open($device, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
            ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))

        $boot = Read-PomaceNtfsVolumeBytes -Stream $stream -Offset 0 -Count 512
        $info = Read-PomaceNtfsBootInfo -BootSector $boot
        if (-not $info.IsNtfs) { throw "not an NTFS volume (OEM id '$($info.OemId)')" }
        $result.RecordSize = $info.RecordSize

        $mftRecordOffset = [long]$info.MftLcn * $info.BytesPerCluster
        $mftRecord = Read-PomaceNtfsVolumeBytes -Stream $stream -Offset $mftRecordOffset -Count $info.RecordSize
        $signature = if ($mftRecord.Length -ge 4) { [System.Text.Encoding]::ASCII.GetString($mftRecord, 0, 4) } else { '' }
        if ($signature -ne 'FILE') { throw "record 0 is not a valid FILE record (signature '$signature')" }

        $mftData = Get-PomaceNtfsDataRuns -Record $mftRecord
        if (-not $mftData) { throw 'record 0 has no resident $DATA stream' }

        if ($RecordIndex -eq 0) {
            $runs = @($mftData.Runs)
            $totalSize = [long]$mftData.RealSize
        } else {
            $recordOffset = [long]$RecordIndex * $info.RecordSize
            $volumeOffset = Get-PomaceNtfsVolumeOffset -Runs @($mftData.Runs) -LinearOffset $recordOffset -BytesPerCluster $info.BytesPerCluster
            if ($volumeOffset -lt 0) { throw "record $RecordIndex is not mapped by the MFT runlist" }

            $record = Read-PomaceNtfsVolumeBytes -Stream $stream -Offset $volumeOffset -Count $info.RecordSize
            if ($record.Length -lt $info.RecordSize) { throw "short read for record $RecordIndex" }
            $recordData = Get-PomaceNtfsDataRuns -Record $record
            if (-not $recordData) { throw "record $RecordIndex has no non-resident $DATA stream" }
            $runs = @($recordData.Runs)
            $totalSize = [long]$recordData.RealSize
        }

        $result.RunCount = $runs.Count
        if ($MaxBytes -gt 0 -and $totalSize -gt $MaxBytes) { $totalSize = $MaxBytes }

        $destinationExtended = ConvertTo-PomaceExtendedPath -Path $Destination
        $destinationDirectory = [System.IO.Path]::GetDirectoryName($destinationExtended)
        if ($destinationDirectory -and -not [System.IO.Directory]::Exists($destinationDirectory)) {
            [void][System.IO.Directory]::CreateDirectory($destinationDirectory)
        }

        $output = [System.IO.File]::Open($destinationExtended, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
        try {
            $remaining = $totalSize
            foreach ($run in $runs) {
                if ($remaining -le 0) { break }
                if ($run.Lcn -lt 0) {
                    # Sparse run: emit zeroes so offsets stay correct.
                    $sparseBytes = [Math]::Min([long]$run.Length * $info.BytesPerCluster, $remaining)
                    $zeroes = New-Object byte[] ([Math]::Min($sparseBytes, $ChunkSize))
                    $left = $sparseBytes
                    while ($left -gt 0) {
                        $n = [int][Math]::Min($left, $zeroes.Length)
                        $output.Write($zeroes, 0, $n)
                        $left -= $n
                        $remaining -= $n
                        $result.Bytes += $n
                    }
                    continue
                }

                $runStart = [long]$run.Lcn * $info.BytesPerCluster
                $runBytes = [Math]::Min([long]$run.Length * $info.BytesPerCluster, $remaining)
                $offsetInRun = 0L
                while ($offsetInRun -lt $runBytes) {
                    $toRead = [int][Math]::Min([long]$ChunkSize, $runBytes - $offsetInRun)
                    $chunk = Read-PomaceNtfsVolumeBytes -Stream $stream -Offset ($runStart + $offsetInRun) -Count $toRead
                    if ($chunk.Length -le 0) { break }
                    $output.Write($chunk, 0, $chunk.Length)
                    $offsetInRun += $chunk.Length
                    $remaining -= $chunk.Length
                    $result.Bytes += $chunk.Length
                    if ($chunk.Length -lt $toRead) { break }
                }
            }
            $output.Flush()
        } finally {
            $output.Dispose()
        }

        $result.Status = 'collected'
    } catch {
        $result.Error = $_.Exception.Message
        $result.Status = 'failed'
        try {
            if ([System.IO.File]::Exists((ConvertTo-PomaceExtendedPath -Path $Destination))) {
                [System.IO.File]::Delete((ConvertTo-PomaceExtendedPath -Path $Destination))
            }
        } catch { }
    } finally {
        if ($stream) { $stream.Dispose() }
    }

    return $result
}
