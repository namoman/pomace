#Requires -Version 5.1
<#
.SYNOPSIS
    Streaming hashing helpers.
.DESCRIPTION
    Files are hashed while they are copied so that a 1 GB hive is read from disk only
    once. Both the copy loop and the standalone hash function use the same streaming
    routine.
#>

Set-StrictMode -Off

$script:PomaceHashAlgorithms = @('SHA256', 'SHA1', 'MD5')

function New-PomaceHashInstance {
    [CmdletBinding()]
    param(
        [ValidateSet('SHA256', 'SHA1', 'MD5')]
        [string] $Algorithm = 'SHA256'
    )

    switch ($Algorithm.ToUpperInvariant()) {
        'SHA256' { return [System.Security.Cryptography.SHA256]::Create() }
        'SHA1'   { return [System.Security.Cryptography.SHA1]::Create() }
        'MD5'    { return [System.Security.Cryptography.MD5]::Create() }
        default  { throw "Unsupported hash algorithm: $Algorithm" }
    }
}

function ConvertTo-PomaceHexString {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]] $Bytes
    )

    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }
    $sb = New-Object System.Text.StringBuilder ($Bytes.Length * 2)
    foreach ($b in $Bytes) { [void]$sb.Append($b.ToString('x2', [System.Globalization.CultureInfo]::InvariantCulture)) }
    return $sb.ToString()
}

function Get-PomaceFileHash {
    <#
    .SYNOPSIS
        Streaming hash of a single file, using shared read access so live files can be read.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [ValidateSet('SHA256', 'SHA1', 'MD5')]
        [string] $Algorithm = 'SHA256',
        [int] $BufferSize = 1048576
    )

    $extended = ConvertTo-PomaceExtendedPath -Path $Path
    $hasher = New-PomaceHashInstance -Algorithm $Algorithm
    $buffer = New-Object byte[] $BufferSize
    $bytesRead = 0L

    $stream = [System.IO.File]::Open($extended, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
        ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
    try {
        while (($read = $stream.Read($buffer, 0, $BufferSize)) -gt 0) {
            [void]$hasher.TransformBlock($buffer, 0, $read, $null, 0)
            $bytesRead += $read
        }
        [void]$hasher.TransformFinalBlock((New-Object byte[] 0), 0, 0)
        return [pscustomobject]@{
            Hash      = (ConvertTo-PomaceHexString -Bytes $hasher.Hash)
            Algorithm = $Algorithm.ToUpperInvariant()
            Bytes     = $bytesRead
        }
    } finally {
        $stream.Dispose()
        $hasher.Dispose()
    }
}

function Copy-PomaceFileHashed {
    <#
    .SYNOPSIS
        Copies a file and computes its hash in a single pass, preserving timestamps.
    .DESCRIPTION
        The source is opened with FILE_SHARE_READ|WRITE|DELETE, which allows live registry
        hives, event logs and ESE databases to be copied without a shadow copy. If the
        source can still not be opened (some kernel-locked objects), the caller decides
        whether to retry through VSS.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $SourcePath,
        [Parameter(Mandatory = $true)][string] $DestinationPath,
        [ValidateSet('SHA256', 'SHA1', 'MD5')]
        [string] $Algorithm = 'SHA256',
        [long] $MaxBytes = 0,
        [int] $BufferSize = 1048576,
        [switch] $PreserveTimestamps
    )

    $srcExtended = ConvertTo-PomaceExtendedPath -Path $SourcePath
    $dstExtended = ConvertTo-PomaceExtendedPath -Path $DestinationPath

    $dstDir = [System.IO.Path]::GetDirectoryName($dstExtended)
    if ($dstDir -and -not [System.IO.Directory]::Exists($dstDir)) { [void][System.IO.Directory]::CreateDirectory($dstDir) }

    $sourceInfo = New-Object System.IO.FileInfo($srcExtended)
    if ($MaxBytes -gt 0 -and $sourceInfo.Length -gt $MaxBytes) {
        return [pscustomobject]@{
            Status  = 'skipped'
            Reason  = ('size {0} exceeds maxBytes {1}' -f $sourceInfo.Length, $MaxBytes)
            Bytes   = 0L
            Hash    = $null
            Source  = $SourcePath
            Destination = $DestinationPath
        }
    }

    $hasher = New-PomaceHashInstance -Algorithm $Algorithm
    $buffer = New-Object byte[] $BufferSize
    $total = 0L
    $hashHex = $null

    $src = $null
    $dst = $null
    try {
        $src = [System.IO.File]::Open($srcExtended, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read,
            ([System.IO.FileShare]::ReadWrite -bor [System.IO.FileShare]::Delete))
        $dst = [System.IO.File]::Open($dstExtended, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write,
            [System.IO.FileShare]::None)

        while (($read = $src.Read($buffer, 0, $BufferSize)) -gt 0) {
            $dst.Write($buffer, 0, $read)
            [void]$hasher.TransformBlock($buffer, 0, $read, $null, 0)
            $total += $read
            if ($script:Run -and $script:Run.MaxTotalBytes -gt 0) {
                if (($script:Run.BytesCopied + $total) -ge $script:Run.MaxTotalBytes) {
                    throw (New-Object System.OperationCanceledException('global size cap reached'))
                }
            }
        }
        [void]$hasher.TransformFinalBlock((New-Object byte[] 0), 0, 0)

        # Read the digest before the hasher is disposed in the finally block.
        $hashHex = ConvertTo-PomaceHexString -Bytes $hasher.Hash
        $dst.Flush()
    } catch {
        $message = $_.Exception.Message
        if ($dst) { $dst.Dispose(); $dst = $null }
        if ($src) { $src.Dispose(); $src = $null }
        try { if ([System.IO.File]::Exists($dstExtended)) { [System.IO.File]::Delete($dstExtended) } } catch { }
        return [pscustomobject]@{
            Status  = 'failed'
            Reason  = $message
            Bytes   = $total
            Hash    = $null
            Source  = $SourcePath
            Destination = $DestinationPath
        }
    } finally {
        if ($dst) { $dst.Dispose() }
        if ($src) { $src.Dispose() }
        $hasher.Dispose()
    }

    if ($PreserveTimestamps) {
        try {
            [System.IO.File]::SetCreationTimeUtc($dstExtended, $sourceInfo.CreationTimeUtc)
            [System.IO.File]::SetLastWriteTimeUtc($dstExtended, $sourceInfo.LastWriteTimeUtc)
            [System.IO.File]::SetLastAccessTimeUtc($dstExtended, $sourceInfo.LastAccessTimeUtc)
        } catch {
            # Timestamp preservation is best effort; a failure must not lose the file.
        }
    }

    return [pscustomobject]@{
        Status  = 'collected'
        Reason  = $null
        Bytes   = $total
        Hash    = $hashHex
        Source  = $SourcePath
        Destination = $DestinationPath
        CreatedUtc  = $sourceInfo.CreationTimeUtc
        ModifiedUtc = $sourceInfo.LastWriteTimeUtc
        AccessedUtc = $sourceInfo.LastAccessTimeUtc
        Attributes  = [string]$sourceInfo.Attributes
    }
}
