#Requires -Version 5.1
<#
.SYNOPSIS
    Run state, incremental manifest and summary generation.
.DESCRIPTION
    The per-file manifest is written incrementally as CSV while collection runs, so an
    interrupted acquisition still has a usable record of what was captured. A structured
    JSON summary is written at the end (and on failure) from the same state object.
#>

Set-StrictMode -Off

$script:PomaceManifestColumns = @(
    'artifact', 'status', 'bytes', 'hash_algorithm', 'hash',
    'local_path', 'source_path', 'relative_path', 'created_utc', 'modified_utc', 'accessed_utc',
    'attributes', 'note'
)

function Format-PomaceByteSize {
    [CmdletBinding()]
    [OutputType([string])]
    param([long] $Bytes)

    if ($Bytes -ge 1GB) { return ('{0:N2} GB' -f ($Bytes / 1GB)) }
    if ($Bytes -ge 1MB) { return ('{0:N2} MB' -f ($Bytes / 1MB)) }
    if ($Bytes -ge 1KB) { return ('{0:N1} KB' -f ($Bytes / 1KB)) }
    return ('{0} B' -f $Bytes)
}

function New-PomaceRunState {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $OutputRoot,
        [Parameter(Mandatory = $true)][string] $SessionName,
        [string] $HashAlgorithm = 'SHA256',
        [long] $MaxTotalBytes = 0,
        [switch] $Quiet
    )

    $script:Run = @{
        SessionName     = $SessionName
        OutputRoot      = $OutputRoot
        SessionRoot     = $OutputRoot
        StartedAt       = Get-Date
        FinishedAt      = $null
        LogPath         = $null
        LogLevel        = 'INFO'
        HashAlgorithm   = $HashAlgorithm.ToUpperInvariant()
        ManifestPath    = $null
        CsvPath         = $null
        CsvWriter       = $null
        Entries         = New-Object System.Collections.ArrayList
        ArtifactResults = New-Object System.Collections.ArrayList
        Warnings        = New-Object System.Collections.ArrayList
        Options         = @{}
        Counters        = @{
            Collected      = 0
            Skipped        = 0
            Failed         = 0
            ArtifactsRun   = 0
            ArtifactsOk    = 0
            ArtifactsFail  = 0
        }
        BytesCopied     = 0L
        MaxTotalBytes   = $MaxTotalBytes
        Quiet           = [bool]$Quiet
        VssRoots        = @{}
    }
    return $script:Run
}

function Initialize-PomaceManifest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $ManifestDirectory
    )

    $null = New-PomaceDirectory -Path $ManifestDirectory
    $csvPath = Join-PomacePath -Base $ManifestDirectory -Child 'files.csv'
    $csvExtended = ConvertTo-PomaceExtendedPath -Path $csvPath
    if ([System.IO.File]::Exists($csvExtended)) { [System.IO.File]::Delete($csvExtended) }

    $writer = New-Object System.IO.StreamWriter($csvExtended, $false, (New-Object System.Text.UTF8Encoding($false)))
    $writer.NewLine = "`r`n"
    $writer.WriteLine(($script:PomaceManifestColumns -join ','))

    $script:Run.CsvWriter = $writer
    $script:Run.CsvPath = $csvPath
    return $csvPath
}

function ConvertTo-PomaceCsvField {
    [CmdletBinding()]
    [OutputType([string])]
    param([AllowNull()][object] $Value)

    if ($null -eq $Value) { return '""' }
    $text = [string]$Value
    $text = $text.Replace('"', '""')
    return '"' + $text + '"'
}

function Add-PomaceFileEntry {
    <#
    .SYNOPSIS
        Records one collected (or skipped/failed) file in the manifest and counters.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $ArtifactId,
        [Parameter(Mandatory = $true)][ValidateSet('collected', 'skipped', 'failed')][string] $Status,
        [Parameter(Mandatory = $true)][string] $SourcePath,
        [string] $RelativePath = '',
        [string] $LocalPath = '',
        [long] $Bytes = 0,
        [AllowNull()][string] $Hash = $null,
        [AllowNull()][object] $CreatedUtc = $null,
        [AllowNull()][object] $ModifiedUtc = $null,
        [AllowNull()][object] $AccessedUtc = $null,
        [AllowNull()][string] $Attributes = '',
        [AllowNull()][string] $Note = ''
    )

    $hashAlgorithm = ''
    if ($Hash) { $hashAlgorithm = $script:Run.HashAlgorithm }
    $effectiveLocalPath = $RelativePath
    if ($LocalPath) { $effectiveLocalPath = $LocalPath }

    $entry = [pscustomobject]@{
        ArtifactId      = $ArtifactId
        Status          = $Status
        Bytes           = $Bytes
        HashAlgorithm   = $hashAlgorithm
        Hash            = $Hash
        LocalPath       = $effectiveLocalPath
        SourcePath      = $SourcePath
        RelativePath    = $RelativePath
        CreatedUtc      = $CreatedUtc
        ModifiedUtc     = $ModifiedUtc
        AccessedUtc     = $AccessedUtc
        Attributes      = $Attributes
        Note            = $Note
    }
    [void]$script:Run.Entries.Add($entry)

    switch ($Status) {
        'collected' { $script:Run.Counters.Collected++; $script:Run.BytesCopied += $Bytes }
        'skipped'   { $script:Run.Counters.Skipped++ }
        'failed'    { $script:Run.Counters.Failed++ }
    }

    if ($script:Run.CsvWriter) {
        $row = @(
            (ConvertTo-PomaceCsvField $ArtifactId),
            (ConvertTo-PomaceCsvField $Status),
            (ConvertTo-PomaceCsvField $Bytes),
            (ConvertTo-PomaceCsvField $entry.HashAlgorithm),
            (ConvertTo-PomaceCsvField $Hash),
            (ConvertTo-PomaceCsvField $entry.LocalPath),
            (ConvertTo-PomaceCsvField $SourcePath),
            (ConvertTo-PomaceCsvField $RelativePath),
            (ConvertTo-PomaceCsvField $(if ($CreatedUtc) { ([datetime]$CreatedUtc).ToString('o') } else { '' })),
            (ConvertTo-PomaceCsvField $(if ($ModifiedUtc) { ([datetime]$ModifiedUtc).ToString('o') } else { '' })),
            (ConvertTo-PomaceCsvField $(if ($AccessedUtc) { ([datetime]$AccessedUtc).ToString('o') } else { '' })),
            (ConvertTo-PomaceCsvField $Attributes),
            (ConvertTo-PomaceCsvField $Note)
        )
        $script:Run.CsvWriter.WriteLine(($row -join ','))
        $script:Run.CsvWriter.Flush()
    }

    return $entry
}

function Add-PomaceArtifactResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $ArtifactId,
        [Parameter(Mandatory = $true)][string] $Category,
        [Parameter(Mandatory = $true)][ValidateSet('ok', 'partial', 'skipped', 'failed', 'dry-run')][string] $Status,
        [int] $Collected = 0,
        [int] $Skipped = 0,
        [int] $Failed = 0,
        [long] $Bytes = 0,
        [long] $DurationMs = 0,
        [AllowNull()][string] $Error = $null
    )

    $result = [pscustomobject]@{
        ArtifactId = $ArtifactId
        Category   = $Category
        Status     = $Status
        Collected  = $Collected
        Skipped    = $Skipped
        Failed     = $Failed
        Bytes      = $Bytes
        DurationMs = $DurationMs
        Error      = $Error
    }
    [void]$script:Run.ArtifactResults.Add($result)
    $script:Run.Counters.ArtifactsRun++
    if ($Status -in @('ok', 'partial', 'dry-run')) { $script:Run.Counters.ArtifactsOk++ } else { $script:Run.Counters.ArtifactsFail++ }
    return $result
}

function Close-PomaceManifest {
    [CmdletBinding()]
    param()

    if ($script:Run -and $script:Run.CsvWriter) {
        try { $script:Run.CsvWriter.Flush(); $script:Run.CsvWriter.Dispose() } catch { }
        $script:Run.CsvWriter = $null
    }
}

function Save-PomaceManifest {
    <#
    .SYNOPSIS
        Writes manifest/collection.json.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [hashtable] $Environment = @{}
    )

    $script:Run.FinishedAt = Get-Date
    $durationSeconds = [Math]::Round((($script:Run.FinishedAt) - ($script:Run.StartedAt)).TotalSeconds, 1)

    $manifest = [ordered]@{
        schemaVersion = $script:PomaceSchemaVersion
        tool          = [ordered]@{
            name    = $script:PomaceName
            version = $script:PomaceVersion
        }
        session       = [ordered]@{
            name        = $script:Run.SessionName
            startedAt   = $script:Run.StartedAt.ToString('o')
            finishedAt  = $script:Run.FinishedAt.ToString('o')
            durationSec = $durationSeconds
            hostName    = $env:COMPUTERNAME
        }
        options       = $script:Run.Options
        environment   = $Environment
        summary       = [ordered]@{
            artifactsRun     = $script:Run.Counters.ArtifactsRun
            artifactsOk      = $script:Run.Counters.ArtifactsOk
            artifactsFailed  = $script:Run.Counters.ArtifactsFail
            filesCollected   = $script:Run.Counters.Collected
            filesSkipped     = $script:Run.Counters.Skipped
            filesFailed      = $script:Run.Counters.Failed
            bytesCollected   = $script:Run.BytesCopied
            bytesCollectedHuman = (Format-PomaceByteSize -Bytes $script:Run.BytesCopied)
            hashAlgorithm    = $script:Run.HashAlgorithm
        }
        integrity     = [ordered]@{
            perFileManifest = 'manifest/files.csv'
            hashAlgorithm   = $script:Run.HashAlgorithm
            notes           = 'Each file row carries its own digest. Hash the archive itself after acquisition.'
        }
        artifacts     = @($script:Run.ArtifactResults)
        warnings      = @($script:Run.Warnings)
    }

    return (Save-PomaceJsonFile -Path $Path -InputObject $manifest -Depth 12)
}

function Add-PomaceWarning {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Message
    )
    [void]$script:Run.Warnings.Add($Message)
    Write-PomaceLog -Message $Message -Level WARNING
}

function Get-PomaceArtifactResult {
    <#
    .SYNOPSIS
        Returns the per-artifact results of the current (or most recent) run.
    #>
    [CmdletBinding()]
    param()

    if (-not $script:Run) { return @() }
    return @($script:Run.ArtifactResults)
}
