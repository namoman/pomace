#Requires -Version 5.1
<#
.SYNOPSIS
    File artifact collector: mirrors selected files into NonVolatile\<DRIVE>\<CATEGORY>\.
.DESCRIPTION
    Matches CIDER's on-disk layout. Files are copied with shared read access so live
    hives and event logs can be captured without a shadow copy; if that fails and a
    shadow copy is available, the copy is retried through the snapshot and the manifest
    records which route was used.
#>

Set-StrictMode -Off

function Get-PomaceArtifactVolumes {
    <#
    .SYNOPSIS
        Resolves the volume selector of a file artifact to drive letters like 'C:'.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Artifact
    )

    $selector = 'system'
    if ($Artifact.file -and $Artifact.file.volume) { $selector = [string]$Artifact.file.volume }

    switch ($selector.ToLowerInvariant()) {
        'all'    { return (Get-PomaceVolumeList) }
        'system' { return @((Get-PomaceSystemVolume)) }
        default {
            if ($selector -match '^[A-Za-z]:?$') {
                $letter = $selector.TrimEnd(':').ToUpperInvariant() + ':'
                return @($letter)
            }
            throw "Unsupported volume selector '$selector' in artifact $($Artifact.id)"
        }
    }
}

function Invoke-PomaceFileArtifact {
    <#
    .SYNOPSIS
        Collects one file artifact.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Artifact,
        [Parameter(Mandatory = $true)][hashtable] $Context
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $spec = $Artifact.file
    $recurse = [bool]$spec.recurse
    $maxBytes = if ($null -ne $spec.maxBytes) { [long]$spec.maxBytes } else { 0L }
    $includePatterns = ConvertTo-PomaceStringArray $spec.include
    $category = [string]$Artifact.category

    $counters = @{ Collected = 0; Skipped = 0; Failed = 0 }
    $bytes = 0L
    $seenDestinations = New-Object 'System.Collections.Generic.HashSet[string]' ([System.StringComparer]::OrdinalIgnoreCase)
    $debugCount = 0
    $errorMessages = New-Object System.Collections.ArrayList

    $volumes = @()
    try { $volumes = Get-PomaceArtifactVolumes -Artifact $Artifact } catch {
        $message = $_.Exception.Message
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'failed' -Error $message -DurationMs $stopwatch.ElapsedMilliseconds)
    }

    foreach ($volume in $volumes) {
        $letter = $volume.TrimEnd(':')
        $volumeRoot = $volume + '\'

        foreach ($template in @($spec.paths)) {
            $matches = @()
            try {
                $matches = @(Resolve-PomacePathTemplate -Root $volumeRoot -Template ([string]$template) -SkipReparsePoints)
            } catch {
                [void]$errorMessages.Add(("{0}: {1}" -f $template, $_.Exception.Message))
                continue
            }

            if ($matches.Count -eq 0) {
                Write-PomaceLog -Message ("  {0}: no match for {1}{2}" -f $Artifact.id, $volumeRoot, $template) -Level DEBUG -Fields @{ event = 'no-match'; artifact = $Artifact.id; template = [string]$template }
                continue
            }

            $candidates = New-Object System.Collections.ArrayList
            foreach ($match in $matches) {
                if ($match.IsDirectory) {
                    if (-not $recurse) { continue }
                    foreach ($file in (Get-PomaceFilesUnder -Path $match.FullName -SkipReparsePoints)) {
                        [void]$candidates.Add($file)
                    }
                } else {
                    [void]$candidates.Add($match.FullName)
                }
            }

            foreach ($source in $candidates) {
                $relative = $source.Substring($volumeRoot.Length)
                if (-not (Test-PomaceIncludeFilter -RelativePath $relative -Include $includePatterns)) { continue }

                $destination = Join-PomacePath -Base $Context.OutputRoot -Child ("NonVolatile\{0}\{1}\{2}" -f $letter, $category, $relative)
                $localPath = $destination.Substring($Context.OutputRoot.TrimEnd('\').Length).TrimStart('\').Replace('\', '/')
                if (-not $seenDestinations.Add($destination)) { continue }

                if ($Context.DryRun) {
                    $counters.Collected++
                    $debugCount++
                    if ($debugCount -le 200) {
                        Write-PomaceLog -Message ("  [dry-run] {0}" -f $relative) -Level DEBUG -Fields @{ event = 'dry-run'; artifact = $Artifact.id; path = $relative }
                    }
                    continue
                }

                $outcome = Copy-PomaceFileHashed -SourcePath $source -DestinationPath $destination -Algorithm $Context.HashAlgorithm -MaxBytes $maxBytes -PreserveTimestamps
                $note = ''

                if ($outcome.Status -ne 'collected') {
                    # Retry through a shadow copy when the live handle was refused.
                    $vssSource = $null
                    if ($Context.VssRoots -and $Context.VssRoots.Count -gt 0) {
                        $vssSource = ConvertTo-PomaceVssPath -Path $source -VssRoots $Context.VssRoots
                    }
                    if ($vssSource -and $vssSource -ne $source) {
                        $retry = Copy-PomaceFileHashed -SourcePath $vssSource -DestinationPath $destination -Algorithm $Context.HashAlgorithm -MaxBytes $maxBytes -PreserveTimestamps
                        if ($retry.Status -eq 'collected') {
                            $outcome = $retry
                            $note = 'via-shadow-copy'
                        }
                    }
                }

                switch ($outcome.Status) {
                    'collected' {
                        $counters.Collected++
                        $bytes += $outcome.Bytes
                        [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'collected' -SourcePath $source -RelativePath $relative `
                            -LocalPath $localPath `
                            -Bytes $outcome.Bytes -Hash $outcome.Hash -CreatedUtc $outcome.CreatedUtc -ModifiedUtc $outcome.ModifiedUtc `
                            -AccessedUtc $outcome.AccessedUtc -Attributes $outcome.Attributes -Note $note)
                    }
                    'skipped' {
                        $counters.Skipped++
                        [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'skipped' -SourcePath $source -RelativePath $relative -LocalPath $localPath -Note $outcome.Reason)
                        Write-PomaceLog -Message ("  skipped {0} ({1})" -f $relative, $outcome.Reason) -Level WARNING -Fields @{ artifact = $Artifact.id; path = $relative }
                    }
                    default {
                        $counters.Failed++
                        [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'failed' -SourcePath $source -RelativePath $relative -LocalPath $localPath -Note $outcome.Reason)
                        [void]$errorMessages.Add(("{0}: {1}" -f $relative, $outcome.Reason))
                        if ($errorMessages.Count -le 20) {
                            Write-PomaceLog -Message ("  failed {0} ({1})" -f $relative, $outcome.Reason) -Level WARNING -Fields @{ artifact = $Artifact.id; path = $relative; error = [string]$outcome.Reason }
                        }
                    }
                }
            }
        }
    }

    $stopwatch.Stop()

    if ($Context.DryRun) {
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'dry-run' `
            -Collected $counters.Collected -DurationMs $stopwatch.ElapsedMilliseconds)
    }

    $status = 'ok'
    $errorText = $null
    if ($errorMessages.Count -gt 0) { $errorText = ($errorMessages | Select-Object -First 5) -join '; ' }

    if ($counters.Failed -gt 0 -and $counters.Collected -eq 0) {
        $status = 'failed'
    } elseif ($counters.Failed -gt 0) {
        $status = 'partial'
    } elseif ($counters.Collected -eq 0 -and $counters.Skipped -eq 0) {
        # Nothing matched at all. That is not a failure, but an examiner must be able to
        # tell "this build has no such path" from "we collected it".
        $status = 'skipped'
        if (-not $errorText) { $errorText = 'no matching files' }
    }

    return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status $status `
        -Collected $counters.Collected -Skipped $counters.Skipped -Failed $counters.Failed `
        -Bytes $bytes -DurationMs $stopwatch.ElapsedMilliseconds -Error $errorText)
}
