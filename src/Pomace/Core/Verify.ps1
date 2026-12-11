#Requires -Version 5.1
<#
.SYNOPSIS
    Collection verification and inventory.
.DESCRIPTION
    Answers the two questions an examiner actually asks of an acquired folder:
    "is everything that is listed really here, and is it unchanged?" and "what did we
    get?". Verification works on POMACE sessions and, degraded, on CIDER collections
    that only have cider_log.json.
#>

Set-StrictMode -Off

function Get-PomaceCollectionInventory {
    <#
    .SYNOPSIS
        Summarises a session directory by top-level category.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Path
    )

    $root = ConvertFrom-PomaceExtendedPath -Path (ConvertTo-PomaceExtendedPath -Path $Path)
    if (-not [System.IO.Directory]::Exists((ConvertTo-PomaceExtendedPath -Path $root))) {
        throw "Directory not found: $Path"
    }

    $categories = New-Object System.Collections.ArrayList

    foreach ($area in @('NonVolatile', 'Volatile')) {
        $areaPath = Join-PomacePath -Base $root -Child $area
        if (-not [System.IO.Directory]::Exists((ConvertTo-PomaceExtendedPath -Path $areaPath))) { continue }

        foreach ($first in (Get-PomaceChildEntries -Path $areaPath)) {
            $firstName = [System.IO.Path]::GetFileName($first)
            $isDirectory = [System.IO.Directory]::Exists($first)
            if (-not $isDirectory) { continue }

            if ($area -eq 'NonVolatile') {
                # NonVolatile\<DRIVE>\<CATEGORY>
                foreach ($second in (Get-PomaceChildEntries -Path $first)) {
                    if (-not [System.IO.Directory]::Exists($second)) { continue }
                    $files = @(Get-PomaceFilesUnder -Path $second)
                    $size = 0L
                    foreach ($f in $files) { try { $size += (New-Object System.IO.FileInfo((ConvertTo-PomaceExtendedPath -Path $f))).Length } catch { } }
                    [void]$categories.Add([pscustomobject]@{
                        Area     = $area
                        Volume   = $firstName
                        Category = [System.IO.Path]::GetFileName($second)
                        Files    = $files.Count
                        Bytes    = $size
                    })
                }
            } else {
                $files = @(Get-PomaceFilesUnder -Path $first)
                $size = 0L
                foreach ($f in $files) { try { $size += (New-Object System.IO.FileInfo((ConvertTo-PomaceExtendedPath -Path $f))).Length } catch { } }
                [void]$categories.Add([pscustomobject]@{
                    Area     = $area
                    Volume   = ''
                    Category = $firstName
                    Files    = $files.Count
                    Bytes    = $size
                })
            }
        }
    }

    return @($categories | Sort-Object -Property @{ Expression = 'Area' }, @{ Expression = 'Volume' }, @{ Expression = 'Category' })
}

function Test-PomaceCollection {
    <#
    .SYNOPSIS
        Verifies a session directory against its manifest.
    .PARAMETER SkipHash
        Only check presence and size (fast, useful for very large sessions).
    .OUTPUTS
        Object with Root, HasManifest, Rows, Collected, Missing, SizeMismatch,
        HashMismatch, Orphans, Problems, LogSummary.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [switch] $SkipHash,
        [int] $MaxReported = 50
    )

    $root = ConvertFrom-PomaceExtendedPath -Path (ConvertTo-PomaceExtendedPath -Path $Path)
    if (-not [System.IO.Directory]::Exists((ConvertTo-PomaceExtendedPath -Path $root))) {
        throw "Directory not found: $Path"
    }

    $csvPath = Join-PomacePath -Base $root -Child 'manifest\files.csv'
    $manifestPath = Join-PomacePath -Base $root -Child 'manifest\collection.json'
    $logPath = Join-PomacePath -Base $root -Child 'cider_log.json'
    if (-not [System.IO.File]::Exists((ConvertTo-PomaceExtendedPath -Path $logPath))) {
        $logPath = Join-PomacePath -Base $root -Child 'logs\collection.log'
    }

    $result = [pscustomobject]@{
        Root         = $root
        HasManifest  = $false
        Rows         = 0
        Collected    = 0
        Missing      = 0
        SizeMismatch = 0
        HashMismatch = 0
        Unhashed     = 0
        SkippedRows  = 0
        FailedRows   = 0
        Orphans      = 0
        Problems     = New-Object System.Collections.ArrayList
        LogSummary   = $null
        Manifest     = $null
    }

    if ([System.IO.File]::Exists((ConvertTo-PomaceExtendedPath -Path $manifestPath))) {
        try {
            $json = [System.IO.File]::ReadAllText((ConvertTo-PomaceExtendedPath -Path $manifestPath), [System.Text.Encoding]::UTF8)
            $result.Manifest = $json | ConvertFrom-Json
        } catch {
            [void]$result.Problems.Add(('manifest/collection.json is not valid JSON: {0}' -f $_.Exception.Message))
        }
    }

    if ([System.IO.File]::Exists((ConvertTo-PomaceExtendedPath -Path $csvPath))) {
        $result.HasManifest = $true
        $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)
        $result.Rows = $rows.Count
        $listed = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)

        foreach ($row in $rows) {
            $status = [string]$row.status
            if ($status -eq 'skipped') { $result.SkippedRows++; continue }
            if ($status -eq 'failed') { $result.FailedRows++; continue }
            if ($status -ne 'collected') { continue }
            $result.Collected++

            $local = if ($row.local_path) { [string]$row.local_path } else { [string]$row.relative_path }
            if ([string]::IsNullOrWhiteSpace($local)) {
                [void]$result.Problems.Add(('row without a local path (source: {0})' -f $row.source_path))
                continue
            }
            $local = $local.Replace('/', '\')
            if (-not (Test-PomaceRelativeSubpath -Path $local)) {
                [void]$result.Problems.Add(('manifest row points outside the session folder: {0}' -f $local))
                continue
            }
            $full = Join-PomacePath -Base $root -Child $local
            [void]$listed.Add($local)

            $extended = ConvertTo-PomaceExtendedPath -Path $full
            if (-not [System.IO.File]::Exists($extended)) {
                $result.Missing++
                if ($result.Problems.Count -lt $MaxReported) { [void]$result.Problems.Add(('missing: {0}' -f $local)) }
                continue
            }

            $actualSize = (New-Object System.IO.FileInfo($extended)).Length
            $expectedSize = 0L
            if (-not [long]::TryParse([string]$row.bytes, [ref]$expectedSize)) { $expectedSize = -1 }
            if ($expectedSize -ge 0 -and $actualSize -ne $expectedSize) {
                $result.SizeMismatch++
                if ($result.Problems.Count -lt $MaxReported) {
                    [void]$result.Problems.Add(('size mismatch: {0} (expected {1}, actual {2})' -f $local, $expectedSize, $actualSize))
                }
                continue
            }

            if ($SkipHash) { continue }
            if ([string]::IsNullOrWhiteSpace([string]$row.hash)) { $result.Unhashed++; continue }

            try {
                $actual = Get-PomaceFileHash -Path $full -Algorithm ([string]$row.hash_algorithm)
                if ($actual.Hash -ne ([string]$row.hash).ToLowerInvariant()) {
                    $result.HashMismatch++
                    if ($result.Problems.Count -lt $MaxReported) {
                        [void]$result.Problems.Add(('hash mismatch: {0}' -f $local))
                    }
                }
            } catch {
                $result.HashMismatch++
                if ($result.Problems.Count -lt $MaxReported) {
                    [void]$result.Problems.Add(('hash error: {0} ({1})' -f $local, $_.Exception.Message))
                }
            }
        }

        # Orphans: files on disk that the manifest does not mention.
        foreach ($area in @('NonVolatile', 'Volatile')) {
            $areaPath = Join-PomacePath -Base $root -Child $area
            if (-not [System.IO.Directory]::Exists((ConvertTo-PomaceExtendedPath -Path $areaPath))) { continue }
            foreach ($file in (Get-PomaceFilesUnder -Path $areaPath)) {
                $relative = $file.Substring($root.TrimEnd('\').Length).TrimStart('\')
                if (-not $listed.Contains($relative)) {
                    $result.Orphans++
                    if ($result.Problems.Count -lt $MaxReported) { [void]$result.Problems.Add(('not in manifest: {0}' -f $relative)) }
                }
            }
        }
    } else {
        [void]$result.Problems.Add('manifest/files.csv not found: this is not a POMACE session (or the manifest was removed)')
    }

    if ([System.IO.File]::Exists((ConvertTo-PomaceExtendedPath -Path $logPath))) {
        $summary = [pscustomobject]@{ Path = $logPath; Lines = 0; Errors = 0; Warnings = 0; Malformed = 0; LastMessage = '' }
        try {
            $reader = New-Object System.IO.StreamReader((ConvertTo-PomaceExtendedPath -Path $logPath), [System.Text.Encoding]::UTF8)
            try {
                while ($null -ne ($line = $reader.ReadLine())) {
                    if ([string]::IsNullOrWhiteSpace($line)) { continue }
                    $summary.Lines++
                    try {
                        $entry = $line | ConvertFrom-Json
                        if ([string]$entry.type -like '*ERROR*') { $summary.Errors++ }
                        elseif ([string]$entry.type -like '*WARNING*') { $summary.Warnings++ }
                        if ($entry.msg) { $summary.LastMessage = [string]$entry.msg }
                    } catch {
                        $summary.Malformed++
                    }
                }
            } finally {
                $reader.Dispose()
            }
        } catch {
            [void]$result.Problems.Add(('log unreadable: {0}' -f $_.Exception.Message))
        }
        $result.LogSummary = $summary
    }

    return $result
}
