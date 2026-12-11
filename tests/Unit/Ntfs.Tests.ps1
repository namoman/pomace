#Requires -Version 5.1
# NTFS parsing. These run against synthetic byte buffers built here, so the on-disk
# format logic is covered without elevation and without a real volume.

function New-TestBootSector {
    param(
        [string] $OemId = 'NTFS    ',
        [int] $BytesPerSector = 512,
        [int] $SectorsPerCluster = 8,
        [long] $MftLcn = 786432,
        [int] $ClustersPerRecord = -10
    )

    $buffer = New-Object byte[] 512
    $oem = [System.Text.Encoding]::ASCII.GetBytes($OemId)
    [System.Array]::Copy($oem, 0, $buffer, 3, [Math]::Min($oem.Length, 8))
    [System.Array]::Copy([System.BitConverter]::GetBytes([uint16]$BytesPerSector), 0, $buffer, 0x0B, 2)
    $buffer[0x0D] = [byte]$SectorsPerCluster
    [System.Array]::Copy([System.BitConverter]::GetBytes([int64]$MftLcn), 0, $buffer, 0x30, 8)
    [System.Array]::Copy([System.BitConverter]::GetBytes([int64]2048000), 0, $buffer, 0x28, 8)
    $buffer[0x40] = [byte]($ClustersPerRecord -band 0xFF)
    return $buffer
}

function New-TestDataRecord {
    param(
        [long] $RealSize = 1048576,
        [byte[]] $Runlist = [byte[]](0x11, 0x10, 0x20, 0x00),
        [int] $NonResident = 1,
        [uint32] $Type = 0x80
    )

    $record = New-Object byte[] 1024
    $signature = [System.Text.Encoding]::ASCII.GetBytes('FILE')
    [System.Array]::Copy($signature, 0, $record, 0, 4)

    $attributeOffset = 56
    [System.Array]::Copy([System.BitConverter]::GetBytes([uint16]$attributeOffset), 0, $record, 0x04, 2)

    $runlistOffset = 0x40
    $attributeLength = $runlistOffset + $Runlist.Length
    [System.Array]::Copy([System.BitConverter]::GetBytes($Type), 0, $record, $attributeOffset, 4)
    [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]$attributeLength), 0, $record, $attributeOffset + 4, 4)
    $record[$attributeOffset + 8] = [byte]$NonResident
    $record[$attributeOffset + 9] = 0

    if ($NonResident -ne 0) {
        [System.Array]::Copy([System.BitConverter]::GetBytes([uint16]$runlistOffset), 0, $record, $attributeOffset + 0x20, 2)
        [System.Array]::Copy([System.BitConverter]::GetBytes([int64]$RealSize), 0, $record, $attributeOffset + 0x28, 8)
        [System.Array]::Copy([System.BitConverter]::GetBytes([int64]$RealSize), 0, $record, $attributeOffset + 0x30, 8)
        [System.Array]::Copy($Runlist, 0, $record, $attributeOffset + $runlistOffset, $Runlist.Length)
    } else {
        [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]4), 0, $record, $attributeOffset + 0x10, 4)
        [System.Array]::Copy([System.BitConverter]::GetBytes([uint16]0x18), 0, $record, $attributeOffset + 0x14, 2)
    }

    $endOffset = $attributeOffset + $attributeLength
    [System.Array]::Copy([System.BitConverter]::GetBytes([uint32]::MaxValue), 0, $record, $endOffset, 4)
    return $record
}

Test-Case 'boot sector is parsed into cluster geometry' {
    $info = Read-PomaceNtfsBootInfo -BootSector (New-TestBootSector)
    Assert-True $info.IsNtfs 'OEM id should be detected as NTFS'
    Assert-Equal 512 $info.BytesPerSector
    Assert-Equal 8 $info.SectorsPerCluster
    Assert-Equal 4096 $info.BytesPerCluster
    Assert-Equal 786432 $info.MftLcn
}

Test-Case 'a negative clusters-per-record value means 2^n bytes' {
    $info = Read-PomaceNtfsBootInfo -BootSector (New-TestBootSector -ClustersPerRecord -10)
    Assert-Equal 1024 $info.RecordSize
}

Test-Case 'a positive clusters-per-record value means n clusters' {
    $info = Read-PomaceNtfsBootInfo -BootSector (New-TestBootSector -ClustersPerRecord 2)
    Assert-Equal 8192 $info.RecordSize
}

Test-Case 'a non-NTFS boot sector is flagged' {
    $info = Read-PomaceNtfsBootInfo -BootSector (New-TestBootSector -OemId 'FAT32   ')
    Assert-False $info.IsNtfs 'FAT32 must not be reported as NTFS'
    Assert-Equal 'FAT32   ' $info.OemId
}

Test-Case 'a short boot sector is rejected' {
    Assert-Throws { Read-PomaceNtfsBootInfo -BootSector (New-Object byte[] 100) } 'a truncated boot sector must throw'
}

Test-Case 'runlist decodes relative LCN deltas' {
    $runs = @(Get-PomaceNtfsRunlist -Buffer ([byte[]](0x11, 0x10, 0x20, 0x11, 0x08, 0x10, 0x00)))
    Assert-Equal 2 $runs.Count
    Assert-Equal 32 $runs[0].Lcn
    Assert-Equal 16 $runs[0].Length
    Assert-Equal 48 $runs[1].Lcn
    Assert-Equal 8 $runs[1].Length
}

Test-Case 'runlist marks a zero-width delta as a sparse run' {
    $runs = @(Get-PomaceNtfsRunlist -Buffer ([byte[]](0x01, 0x04, 0x11, 0x02, 0x05, 0x00)))
    Assert-Equal 2 $runs.Count
    Assert-Equal -1 $runs[0].Lcn
    Assert-Equal 5 $runs[1].Lcn
}

Test-Case 'runlist stops at the terminator byte' {
    $runs = @(Get-PomaceNtfsRunlist -Buffer ([byte[]](0x11, 0x01, 0x01, 0x00, 0x11, 0x01, 0x01)))
    Assert-Equal 1 $runs.Count
}

Test-Case 'a multi-byte cluster count is decoded little endian' {
    # header 0x12: two-byte count, one-byte delta; count = 0x0100 = 256
    $runs = @(Get-PomaceNtfsRunlist -Buffer ([byte[]](0x12, 0x00, 0x01, 0x0A, 0x00)))
    Assert-Equal 1 $runs.Count
    Assert-Equal 256 $runs[0].Length
    Assert-Equal 10 $runs[0].Lcn
}

Test-Case 'a negative LCN delta moves backwards' {
    # first run at 100, then delta -4 -> 96
    $runs = @(Get-PomaceNtfsRunlist -Buffer ([byte[]](0x11, 0x01, 0x64, 0x11, 0x01, 0xFC, 0x00)))
    Assert-Equal 2 $runs.Count
    Assert-Equal 100 $runs[0].Lcn
    Assert-Equal 96 $runs[1].Lcn
}

Test-Case '$DATA attribute of a record yields runs and real size' {
    $record = New-TestDataRecord -RealSize 1048576 -Runlist ([byte[]](0x11, 0x10, 0x20, 0x00))
    $data = Get-PomaceNtfsDataRuns -Record $record
    Assert-NotNull $data
    Assert-Equal 1048576 $data.RealSize
    Assert-Equal 1 $data.Runs.Count
    Assert-Equal 32 $data.Runs[0].Lcn
}

Test-Case 'a resident $DATA stream is not a valid metadata source' {
    $record = New-TestDataRecord -NonResident 0
    Assert-Null (Get-PomaceNtfsDataRuns -Record $record)
}

Test-Case 'a record without a FILE signature yields no attributes' {
    $buffer = New-Object byte[] 1024
    Assert-Equal 0 @(Get-PomaceNtfsRecordAttribute -Record $buffer).Count
}

Test-Case 'records with an unrelated attribute type are ignored' {
    $record = New-TestDataRecord -Type 0x10
    Assert-Null (Get-PomaceNtfsDataRuns -Record $record)
}

Test-Case 'linear offset maps to an absolute volume offset' {
    $runs = @([pscustomobject]@{ Lcn = 32; Length = 16 })
    Assert-Equal (32L * 4096) (Get-PomaceNtfsVolumeOffset -Runs $runs -LinearOffset 0 -BytesPerCluster 4096)
    Assert-Equal (32L * 4096 + 4096) (Get-PomaceNtfsVolumeOffset -Runs $runs -LinearOffset 4096 -BytesPerCluster 4096)
    Assert-Equal -1 (Get-PomaceNtfsVolumeOffset -Runs $runs -LinearOffset (16L * 4096) -BytesPerCluster 4096)
}

Test-Case 'linear offset across two runs maps into the second run' {
    $runs = @(
        [pscustomobject]@{ Lcn = 32; Length = 16 },
        [pscustomobject]@{ Lcn = 48; Length = 8 }
    )
    $offset = 16L * 4096 + 4096
    Assert-Equal (48L * 4096 + 4096) (Get-PomaceNtfsVolumeOffset -Runs $runs -LinearOffset $offset -BytesPerCluster 4096)
}

Test-Case 'a sparse run has no volume offset' {
    $runs = @([pscustomobject]@{ Lcn = -1; Length = 4 })
    Assert-Equal -1 (Get-PomaceNtfsVolumeOffset -Runs $runs -LinearOffset 0 -BytesPerCluster 4096)
}

Test-Case 'raw export fails cleanly on an unavailable volume' {
    $destination = Join-Path ([System.IO.Path]::GetTempPath()) ('pomace-ntfs-' + [guid]::NewGuid().ToString('n') + '.bin')
    try {
        $result = Export-PomaceNtfsSystemFile -Volume 'Q:' -RecordIndex 0 -Destination $destination
        Assert-Equal 'failed' $result.Status
        Assert-NotNull $result.Error
        Assert-False (Test-Path -LiteralPath $destination) 'a failed export must not leave a partial file'
    } finally {
        if (Test-Path -LiteralPath $destination) { Remove-Item -LiteralPath $destination -Force -ErrorAction SilentlyContinue }
    }
}

Test-Case 'elevation state is reported as a boolean' {
    $elevated = Test-PomaceElevated
    Assert-True ($elevated -is [bool]) 'Test-PomaceElevated must return a boolean'
}
