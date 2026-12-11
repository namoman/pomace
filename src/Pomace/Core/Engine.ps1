#Requires -Version 5.1
<#
.SYNOPSIS
    Collection orchestrator.
.DESCRIPTION
    Turns a profile plus CLI switches into a session directory that mirrors the CIDER
    layout:

        <Output>\<SESSION>\
            NonVolatile\<DRIVE>\<CATEGORY>\...
            Volatile\<CATEGORY>\...
            manifest\collection.json
            manifest\files.csv
            logs\collection.log
            cider_log.json          (compatibility copy of the log)

    Each artifact runs inside its own try/catch so a single failure cannot abort the
    acquisition, and the manifest is flushed as files arrive.
#>

Set-StrictMode -Off

function Write-PomaceBanner {
    [CmdletBinding()]
    param()

    $lines = @(
        '  POMACE ' + $script:PomaceVersion + ' - open forensic collection',
        '  CIDER-compatible artifact layout / Apache-2.0'
    )
    foreach ($line in $lines) { Write-Host $line -ForegroundColor Cyan }
    Write-Host ''
}

function Invoke-PomaceArtifactDispatch {
    <#
    .SYNOPSIS
        Routes one artifact to its collector.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Artifact,
        [Parameter(Mandatory = $true)][hashtable] $Context
    )

    switch ($Artifact.collection) {
        'file'     { return (Invoke-PomaceFileArtifact -Artifact $Artifact -Context $Context) }
        'command'  { return (Invoke-PomaceCommandArtifact -Artifact $Artifact -Context $Context) }
        'tasks'    { return (Invoke-PomaceTasksArtifact -Artifact $Artifact -Context $Context) }
        'registry' { return (Invoke-PomaceRegistryArtifact -Artifact $Artifact -Context $Context) }
        'wmi'      { return (Invoke-PomaceWmiArtifact -Artifact $Artifact -Context $Context) }
        'tool'     { return (Invoke-PomaceToolArtifact -Artifact $Artifact -Context $Context) }
        'ntfs'     { return (Invoke-PomaceNtfsArtifact -Artifact $Artifact -Context $Context) }
        'process'  { return (Invoke-PomaceProcessArtifact -Artifact $Artifact -Context $Context) }
        default    { throw "Unsupported collection kind '$($Artifact.collection)' for artifact $($Artifact.id)" }
    }
}

function New-PomaceSessionReadme {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][hashtable] $Context,
        [Parameter(Mandatory = $true)][hashtable] $Environment
    )

    $text = @'
POMACE collection
=================

Layout
------
NonVolatile\<DRIVE>\<CATEGORY>\...   files copied from that volume, with the original
                                     relative path preserved underneath.
Volatile\<CATEGORY>\...              live state captured at acquisition time.
manifest\files.csv                   one row per file: size, digest, timestamps.
manifest\collection.json             tool version, host facts, per-artifact results.
logs\collection.log                  JSONL run log (one JSON object per line).
cider_log.json                       compatibility copy of the run log.

Digests
-------
Every row in manifest/files.csv carries the digest of the stored copy, computed while the
file was streamed to disk. Verify an extracted tree with:

    pomace.ps1 -Action verify -Input <this folder>

Caveats
-------
* Entries collected from a shadow copy are marked 'via-shadow-copy' in the note column.
* Live hives, event logs and ESE databases are captured with shared read access; they are
  consistent enough for parsing but are not a crash-consistent disk image.
* Volatile artifacts are point-in-time. Two runs minutes apart will differ.

'@
    $header = @(
        ('Session     : ' + $Context.SessionName),
        ('Collected at: ' + (Get-PomaceTimestamp)),
        ('Host        : ' + $Environment.hostName + '  (' + $Environment.osCaption + ' build ' + $Environment.osBuild + ')'),
        ('Operator    : ' + $Environment.userName + '  elevated=' + $Environment.elevated),
        ('Profile     : ' + $Context.ProfileName),
        ('Tool        : POMACE ' + $script:PomaceVersion),
        ''
    ) -join "`r`n"

    [System.IO.File]::WriteAllText((ConvertTo-PomaceExtendedPath -Path $Path), $header + $text, (New-Object System.Text.UTF8Encoding($false)))
}

function Invoke-PomaceCollection {
    <#
    .SYNOPSIS
        Runs a collection session.
    .OUTPUTS
        Object with SessionRoot, SessionName, Summary, ArchivePath, ManifestPath.
    #>
    [CmdletBinding()]
    param(
        [string] $OutputPath = (Get-Location).Path,
        [string] $Profile = 'full',
        [string[]] $Include = @(),
        [string[]] $Exclude = @(),
        [ValidateSet('SHA256', 'SHA1', 'MD5')]
        [string] $HashAlgorithm = 'SHA256',
        [switch] $DryRun,
        [switch] $UseVss,
        [switch] $KeepVss,
        [switch] $Compress,
        [switch] $Encrypt,
        [string] $Password,
        [string] $ToolsPath,
        [long] $MaxTotalBytes = 0,
        [string] $SessionName,
        [switch] $Quiet
    )

    $startedAt = Get-Date
    Write-PomaceBanner

    # --- catalog + profile ------------------------------------------------
    $catalog = Get-PomaceCatalog
    $problems = @(Test-PomaceCatalog -Catalog $catalog)
    if ($problems.Count -gt 0) {
        throw ("Catalog validation failed:`r`n  " + ($problems -join "`r`n  "))
    }

    $profileObject = Get-PomaceProfile -Name $Profile
    $artifacts = @(Select-PomaceArtifact -Catalog $catalog -Profile $profileObject -Include $Include -Exclude $Exclude)
    if ($artifacts.Count -eq 0) { throw "Profile '$Profile' selected no artifacts (check -Include / -Exclude)" }

    # --- paths ------------------------------------------------------------
    if ([string]::IsNullOrWhiteSpace($SessionName)) { $SessionName = Get-PomaceSessionName }
    $outputRoot = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputPath)
    $sessionRoot = Join-PomacePath -Base $outputRoot -Child $SessionName

    if ([System.IO.Directory]::Exists((ConvertTo-PomaceExtendedPath -Path $sessionRoot))) {
        throw "Session directory already exists: $sessionRoot"
    }
    [void](New-PomaceDirectory -Path $sessionRoot)

    $null = New-PomaceRunState -OutputRoot $sessionRoot -SessionName $SessionName -HashAlgorithm $HashAlgorithm -MaxTotalBytes $MaxTotalBytes -Quiet:$Quiet
    $null = Initialize-PomaceLog -Path (Join-PomacePath -Base $sessionRoot -Child 'logs\collection.log')
    $null = Initialize-PomaceManifest -ManifestDirectory (Join-PomacePath -Base $sessionRoot -Child 'manifest')

    $environment = Get-PomaceFileVersionInfo

    $script:Run.Options = @{
        profile       = $Profile
        include       = @($Include)
        exclude       = @($Exclude)
        hashAlgorithm = $HashAlgorithm.ToUpperInvariant()
        dryRun        = [bool]$DryRun
        useVss        = [bool]$UseVss
        compress      = [bool]$Compress
        encrypt       = [bool]$Encrypt
        maxTotalBytes = $MaxTotalBytes
        toolsPath     = $ToolsPath
        catalogVersion = [string]$catalog.catalogVersion
    }

    $context = @{
        OutputRoot      = $sessionRoot
        SessionName     = $SessionName
        ProfileName     = $Profile
        DryRun          = [bool]$DryRun
        HashAlgorithm   = $HashAlgorithm.ToUpperInvariant()
        VssRoots        = @{}
        ToolsPath       = $ToolsPath
        BinPath         = (Join-PomacePath -Base $script:PomaceRepositoryRoot -Child 'bin')
        RepositoryRoot  = $script:PomaceRepositoryRoot
    }

    Write-PomaceLog -Message ("POMACE {0} starting (profile={1}, artifacts={2})" -f $script:PomaceVersion, $Profile, $artifacts.Count) -Level INFO
    Write-PomaceLog -Message ("Session directory: {0}" -f $sessionRoot) -Level INFO -Fields @{ event = 'session'; path = $sessionRoot }
    Write-PomaceLog -Message ("Host: {0} / {1} build {2} / elevated={3} / ps={4}" -f $environment.hostName, $environment.osCaption, $environment.osBuild, $environment.elevated, $environment.powershell) -Level INFO

    if ($DryRun) { Add-PomaceWarning -Message 'Dry-run: no artifacts will be written and no files copied.' }

    if (-not $environment.elevated) {
        Add-PomaceWarning -Message 'Not running elevated: raw NTFS artifacts, VSS and several hives will fail or be skipped.'
    }

    # --- shadow copies ----------------------------------------------------
    $shadowCopies = @()
    if ($UseVss -and -not $DryRun) {
        if (Test-PomaceVssAvailable) {
            Write-PomaceLog -Message 'Requesting volume shadow copies...' -Level INFO
            $volumes = @()
            try { $volumes = @(Get-PomaceVolumeList) } catch { $volumes = @((Get-PomaceSystemVolume)) }
            $shadowCopies = @(New-PomaceShadowCopy -Volumes $volumes)
            if ($shadowCopies.Count -gt 0) { $context.VssRoots = $script:Run.VssRoots }
            else { Add-PomaceWarning -Message 'No shadow copy could be created; falling back to live reads.' }
        } else {
            Add-PomaceWarning -Message 'VSS requested but unavailable (needs elevation and a running Volume Shadow Copy service). Continuing with live reads.'
        }
    }

    # --- collection -------------------------------------------------------
    $artifactIndex = 0
    try {
        foreach ($artifact in $artifacts) {
            $artifactIndex++
            $label = ("[{0}/{1}] {2}" -f $artifactIndex, $artifacts.Count, $artifact.id)
            Write-Host $label -ForegroundColor White
            Write-PomaceLog -Message ("Execute Module: {0}" -f $artifact.id) -Level INFO -Fields @{ artifact = $artifact.id; event = 'artifact-start' }

            try {
                $result = Invoke-PomaceArtifactDispatch -Artifact $artifact -Context $context
                $statusColor = switch ($result.Status) {
                    'ok'      { 'Green' }
                    'dry-run' { 'DarkGray' }
                    'skipped' { 'DarkYellow' }
                    default   { 'Yellow' }
                }
                Write-Host ("       {0}  collected={1} skipped={2} failed={3} bytes={4}" -f `
                    $result.Status, $result.Collected, $result.Skipped, $result.Failed, (Format-PomaceByteSize -Bytes $result.Bytes)) -ForegroundColor $statusColor
            } catch {
                $message = $_.Exception.Message
                Add-PomaceWarning -Message ("{0} failed: {1}" -f $artifact.id, $message)
                $null = Add-PomaceArtifactResult -ArtifactId $artifact.id -Category ([string]$artifact.category) -Status 'failed' -Error $message
            }
        }
    } finally {
        Close-PomaceManifest
    }

    # --- manifest ---------------------------------------------------------
    $manifestPath = Join-PomacePath -Base $sessionRoot -Child 'manifest\collection.json'
    $null = Save-PomaceManifest -Path $manifestPath -Environment $environment
    $null = New-PomaceSessionReadme -Path (Join-PomacePath -Base $sessionRoot -Child 'manifest\README.txt') -Context $context -Environment $environment

    # CIDER-compatible log copy at the session root.
    try {
        $logPath = Join-PomacePath -Base $sessionRoot -Child 'logs\collection.log'
        $compatPath = Join-PomacePath -Base $sessionRoot -Child 'cider_log.json'
        if ([System.IO.File]::Exists((ConvertTo-PomaceExtendedPath -Path $logPath))) {
            [System.IO.File]::Copy((ConvertTo-PomaceExtendedPath -Path $logPath), (ConvertTo-PomaceExtendedPath -Path $compatPath), $true)
        }
    } catch { }

    # --- archive ----------------------------------------------------------
    $archivePath = $null
    if ($Compress -and -not $DryRun) {
        Write-PomaceLog -Message 'Packaging archive...' -Level INFO
        $archivePath = Join-PomacePath -Base $outputRoot -Child ($SessionName + '.zip')
        try {
            $archive = New-PomaceArchive -SourceDirectory $sessionRoot -ArchivePath $archivePath
            $digest = Get-PomaceArchiveDigest -ArchivePath $archivePath
            Write-PomaceLog -Message ("Archive: {0} ({1} entries, {2}, {3})" -f $archivePath, $archive.EntryCount, (Format-PomaceByteSize -Bytes $archive.ArchiveBytes), $digest.Hash) -Level INFO -Fields @{ event = 'archive'; path = $archivePath; hash = $digest.Hash }
            foreach ($failure in $archive.Failed) {
                Add-PomaceWarning -Message ("archive entry failed: {0} ({1})" -f $failure.Path, $failure.Error)
            }
        } catch {
            Add-PomaceWarning -Message ("archive creation failed: {0}" -f $_.Exception.Message)
            $archivePath = $null
        }
    }

    $encryptedPath = $null
    if ($Encrypt -and -not $DryRun) {
        $effectivePassword = $Password
        if (-not [string]::IsNullOrWhiteSpace($Password)) {
            Add-PomaceWarning -Message ('Password was supplied as -Password, so it is visible in the process table and may have been written to this host''s shell history - which this collector also captures. Prefer the POMACE_ARCHIVE_PASSWORD environment variable or an interactive prompt.')
        } else {
            $effectivePassword = Read-PomacePassword -Quiet:$Quiet
        }

        if ([string]::IsNullOrWhiteSpace($effectivePassword)) {
            Add-PomaceWarning -Message 'Encryption requested but no password was available (set POMACE_ARCHIVE_PASSWORD, pass -Password, or run interactively); skipping.'
        } else {
            $encryptedPath = Join-PomacePath -Base $outputRoot -Child ($SessionName + '.7z')
            $encryptResult = New-PomaceEncryptedArchive -SourceDirectory $sessionRoot -ArchivePath $encryptedPath -Password $effectivePassword
            if ($encryptResult.Status -eq 'ok') {
                Write-PomaceLog -Message ("Encrypted archive: {0}" -f $encryptedPath) -Level INFO -Fields @{ event = 'archive-encrypted'; path = $encryptedPath }
            } else {
                Add-PomaceWarning -Message ("encryption failed: {0}" -f $encryptResult.Error)
                $encryptedPath = $null
            }
        }
        $effectivePassword = $null
    }

    # --- shadow copy cleanup ---------------------------------------------
    if ($shadowCopies.Count -gt 0 -and -not $KeepVss) {
        Remove-PomaceShadowCopy -ShadowCopies $shadowCopies
    } elseif ($shadowCopies.Count -gt 0) {
        Add-PomaceWarning -Message ('Shadow copies were kept: ' + (($shadowCopies | ForEach-Object { $_.DeviceObject }) -join ', '))
    }

    # --- summary ----------------------------------------------------------
    $elapsed = (Get-Date) - $startedAt
    $summary = [pscustomobject]@{
        SessionRoot  = $sessionRoot
        SessionName  = $SessionName
        ManifestPath = $manifestPath
        ArchivePath  = $archivePath
        EncryptedPath = $encryptedPath
        FilesCollected = $script:Run.Counters.Collected
        FilesSkipped   = $script:Run.Counters.Skipped
        FilesFailed    = $script:Run.Counters.Failed
        ArtifactsRun   = $script:Run.Counters.ArtifactsRun
        ArtifactsFailed = $script:Run.Counters.ArtifactsFail
        Bytes         = $script:Run.BytesCopied
        DurationSec   = [Math]::Round($elapsed.TotalSeconds, 1)
        DryRun        = [bool]$DryRun
    }

    Write-PomaceLog -Message 'Collecting Artifacts Done!' -Level INFO
    Write-Host ''
    Write-Host ('  Collected : {0} file(s), {1}' -f $summary.FilesCollected, (Format-PomaceByteSize -Bytes $summary.Bytes)) -ForegroundColor Green
    Write-Host ('  Skipped   : {0}    Failed: {1}' -f $summary.FilesSkipped, $summary.FilesFailed) -ForegroundColor Gray
    Write-Host ('  Artifacts : {0} run, {1} failed' -f $summary.ArtifactsRun, $summary.ArtifactsFailed) -ForegroundColor Gray
    Write-Host ('  Duration  : {0}s' -f $summary.DurationSec) -ForegroundColor Gray
    Write-Host ('  Output    : {0}' -f $sessionRoot) -ForegroundColor Cyan
    if ($script:Run.Warnings.Count -gt 0) {
        Write-Host ('  Warnings  : {0} (see manifest/collection.json)' -f $script:Run.Warnings.Count) -ForegroundColor Yellow
    }
    Write-Host ''

    return $summary
}
