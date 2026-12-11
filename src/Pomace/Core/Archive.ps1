#Requires -Version 5.1
<#
.SYNOPSIS
    Archive packaging and optional encryption.
.DESCRIPTION
    POMACE writes Zip64 archives entry by entry, which avoids the 2 GB limit of
    Compress-Archive and keeps memory use flat. Encryption is delegated to 7-Zip when it
    is present, because .NET Framework cannot write AES-encrypted zip entries; POMACE
    itself never invents a crypto format.
#>

Set-StrictMode -Off

Add-Type -AssemblyName System.IO.Compression | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null

function New-PomaceArchive {
    <#
    .SYNOPSIS
        Zips a directory tree (Zip64, UTF-8 entry names, no top-level folder by default).
    .OUTPUTS
        Object with ArchivePath, EntryCount, Bytes.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $SourceDirectory,
        [Parameter(Mandatory = $true)][string] $ArchivePath,
        [ValidateSet('Optimal', 'Fastest', 'NoCompression')]
        [string] $CompressionLevel = 'Optimal',
        [string] $RootPrefix = '',
        [string[]] $Exclude = @('*.zip')
    )

    $sourceExtended = ConvertTo-PomaceExtendedPath -Path $SourceDirectory
    if (-not [System.IO.Directory]::Exists($sourceExtended)) { throw "Source directory not found: $SourceDirectory" }

    $archiveExtended = ConvertTo-PomaceExtendedPath -Path $ArchivePath
    $archiveDirectory = [System.IO.Path]::GetDirectoryName($archiveExtended)
    if ($archiveDirectory -and -not [System.IO.Directory]::Exists($archiveDirectory)) {
        [void][System.IO.Directory]::CreateDirectory($archiveDirectory)
    }
    if ([System.IO.File]::Exists($archiveExtended)) { [System.IO.File]::Delete($archiveExtended) }

    $level = switch ($CompressionLevel) {
        'Optimal'       { [System.IO.Compression.CompressionLevel]::Optimal }
        'Fastest'       { [System.IO.Compression.CompressionLevel]::Fastest }
        'NoCompression' { [System.IO.Compression.CompressionLevel]::NoCompression }
    }

    $files = Get-PomaceFilesUnder -Path $SourceDirectory
    $entryCount = 0
    $totalBytes = 0L
    $failed = New-Object System.Collections.ArrayList

    $zip = [System.IO.Compression.ZipFile]::Open($archiveExtended, [System.IO.Compression.ZipArchiveMode]::Create)
    try {
        foreach ($file in $files) {
            $skip = $false
            $leaf = [System.IO.Path]::GetFileName($file)
            foreach ($pattern in $Exclude) {
                if ($leaf -like $pattern) { $skip = $true; break }
            }
            if ($skip) { continue }

            $relative = $file.Substring($SourceDirectory.TrimEnd('\').Length).TrimStart('\')
            $entryName = if ([string]::IsNullOrEmpty($RootPrefix)) { $relative } else { ($RootPrefix.TrimEnd('/') + '/' + ($relative -replace '\\', '/')) }
            $entryName = $entryName -replace '\\', '/'

            try {
                $info = New-Object System.IO.FileInfo((ConvertTo-PomaceExtendedPath -Path $file))
                $totalBytes += $info.Length
                [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, (ConvertTo-PomaceExtendedPath -Path $file), $entryName, $level)
                $entryCount++
            } catch {
                [void]$failed.Add([pscustomobject]@{ Path = $file; Error = $_.Exception.Message })
            }
        }
    } finally {
        $zip.Dispose()
    }

    return [pscustomobject]@{
        ArchivePath = $ArchivePath
        EntryCount  = $entryCount
        SourceBytes = $totalBytes
        ArchiveBytes = if ([System.IO.File]::Exists($archiveExtended)) { (New-Object System.IO.FileInfo($archiveExtended)).Length } else { 0 }
        Failed      = @($failed)
    }
}

function Get-PomaceSevenZip {
    <#
    .SYNOPSIS
        Locates a 7-Zip executable, or $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $repoRoot = Split-Path -Parent (Split-Path -Parent (Split-Path -Parent $PSScriptRoot))
    $candidates = @(
        (Join-PomacePath -Base $repoRoot -Child 'bin\7z.exe'),
        (Join-PomacePath -Base $env:ProgramFiles -Child '7-Zip\7z.exe'),
        (Join-PomacePath -Base ${env:ProgramFiles(x86)} -Child '7-Zip\7z.exe'),
        'C:\Program Files\7-Zip\7z.exe'
    )
    foreach ($candidate in $candidates) {
        if ([string]::IsNullOrWhiteSpace($candidate)) { continue }
        if ([System.IO.File]::Exists((ConvertTo-PomaceExtendedPath -Path $candidate))) { return $candidate }
    }
    return (Resolve-PomaceExecutable -Name '7z.exe')
}

function New-PomaceEncryptedArchive {
    <#
    .SYNOPSIS
        Creates a 7z AES-256 encrypted archive of the session directory.
    .DESCRIPTION
        Requires 7-Zip. The password is never placed on the command line: 7-Zip is invoked
        with a bare -p switch, which makes it prompt, and the password is written to the
        child's stdin. That keeps it out of the process table and out of the run log.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $SourceDirectory,
        [Parameter(Mandatory = $true)][string] $ArchivePath,
        [Parameter(Mandatory = $true)][string] $Password
    )

    $sevenZip = Get-PomaceSevenZip
    if (-not $sevenZip) {
        return [pscustomobject]@{ Status = 'unavailable'; ArchivePath = $ArchivePath; Error = '7-Zip not found' }
    }

    $arguments = @('a', '-t7z', '-mhe=on', '-mx=5', '-p', '-y', $ArchivePath, ($SourceDirectory.TrimEnd('\') + '\*'))
    $result = Invoke-PomaceNative -Executable $sevenZip -Arguments $arguments -TimeoutSec 7200 -StandardInput ($Password + "`r`n")

    $status = if ($result.ExitCode -eq 0) { 'ok' } else { 'failed' }
    return [pscustomobject]@{
        Status      = $status
        ArchivePath = $ArchivePath
        Error       = $result.StdErr
        DurationMs  = $result.DurationMs
    }
}

function Get-PomaceArchiveDigest {
    <#
    .SYNOPSIS
        Writes a <archive>.sha256 sidecar containing the digest and the file name.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $ArchivePath,
        [ValidateSet('SHA256', 'SHA1', 'MD5')][string] $Algorithm = 'SHA256'
    )

    $hash = Get-PomaceFileHash -Path $ArchivePath -Algorithm $Algorithm
    $line = ('{0}  {1}' -f $hash.Hash, [System.IO.Path]::GetFileName($ArchivePath))
    $sidecar = $ArchivePath + '.' + $Algorithm.ToLowerInvariant()
    [System.IO.File]::WriteAllText((ConvertTo-PomaceExtendedPath -Path $sidecar), $line + "`r`n", (New-Object System.Text.UTF8Encoding($false)))
    return [pscustomobject]@{ Hash = $hash.Hash; Algorithm = $hash.Algorithm; Sidecar = $sidecar; Bytes = $hash.Bytes }
}
