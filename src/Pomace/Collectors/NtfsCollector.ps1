#Requires -Version 5.1
<#
.SYNOPSIS
    NTFS metadata collector ($MFT, $LogFile).
.DESCRIPTION
    Requires elevation and raw volume access. When those are missing the artifact fails
    with an explicit reason instead of quietly producing a truncated file, because a
    partial $MFT is worse than a clearly missing one.
#>

Set-StrictMode -Off

function Get-PomaceNtfsArtifactVolumes {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][object] $Artifact)

    $selector = 'all'
    if ($Artifact.ntfs -and $Artifact.ntfs.volume) { $selector = [string]$Artifact.ntfs.volume }

    switch ($selector.ToLowerInvariant()) {
        'all'    { return (Get-PomaceVolumeList) }
        'system' { return @((Get-PomaceSystemVolume)) }
        default {
            if ($selector -match '^[A-Za-z]:?$') { return @($selector.TrimEnd(':').ToUpperInvariant() + ':') }
            throw "Unsupported volume selector '$selector' in artifact $($Artifact.id)"
        }
    }
}

function Invoke-PomaceNtfsArtifact {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Artifact,
        [Parameter(Mandatory = $true)][hashtable] $Context
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $spec = $Artifact.ntfs
    $category = [string]$Artifact.category
    $fileName = if ($spec.fileName) { [string]$spec.fileName } else { 'record' + [string]$spec.record }
    $recordIndex = [int]$spec.record
    $maxBytes = if ($null -ne $spec.maxBytes) { [long]$spec.maxBytes } else { 0L }

    $volumes = @()
    try { $volumes = @(Get-PomaceNtfsArtifactVolumes -Artifact $Artifact) } catch {
        $stopwatch.Stop()
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'failed' `
            -DurationMs $stopwatch.ElapsedMilliseconds -Error $_.Exception.Message)
    }

    if ($Context.DryRun) {
        Write-PomaceLog -Message ("  [dry-run] {0} : record {1} on {2}" -f $Artifact.id, $recordIndex, ($volumes -join ', ')) -Level INFO -Fields @{ artifact = $Artifact.id; event = 'dry-run' }
        $stopwatch.Stop()
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'dry-run' -DurationMs $stopwatch.ElapsedMilliseconds)
    }

    if (-not (Test-PomaceElevated)) {
        $message = 'raw NTFS access requires an elevated (Run as Administrator) context'
        Add-PomaceWarning -Message ("{0}: {1}" -f $Artifact.id, $message)
        $stopwatch.Stop()
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'failed' `
            -DurationMs $stopwatch.ElapsedMilliseconds -Error $message)
    }

    $collected = 0
    $failed = 0
    $bytes = 0L
    $errors = New-Object System.Collections.ArrayList

    foreach ($volume in $volumes) {
        $letter = $volume.TrimEnd(':')
        $destination = Join-PomacePath -Base $Context.OutputRoot -Child ("NonVolatile\{0}\{1}\{2}" -f $letter, $category, $fileName)
        $null = New-PomaceDirectory -Path ([System.IO.Path]::GetDirectoryName((ConvertTo-PomaceExtendedPath -Path $destination)))

        $outcome = Export-PomaceNtfsSystemFile -Volume $volume -RecordIndex $recordIndex -Destination $destination -MaxBytes $maxBytes
        if ($outcome.Status -eq 'collected') {
            $hash = Get-PomaceFileHash -Path $destination -Algorithm $Context.HashAlgorithm
            $bytes += $hash.Bytes
            $collected++
            $localPath = ('NonVolatile/{0}/{1}/{2}' -f $letter, $category, $fileName)
            [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'collected' -SourcePath ('\\.\' + $volume) `
                -RelativePath $localPath -LocalPath $localPath `
                -Bytes $hash.Bytes -Hash $hash.Hash -Note ('raw record {0}, {1} runs' -f $recordIndex, $outcome.RunCount))
            Write-PomaceLog -Message ("Collected {0} on {1} ({2})" -f $fileName, $volume, (Format-PomaceByteSize -Bytes $hash.Bytes)) -Level INFO -Fields @{ artifact = $Artifact.id; bytes = $hash.Bytes }
        } else {
            $failed++
            [void]$errors.Add(('{0}: {1}' -f $volume, $outcome.Error))
            Write-PomaceLog -Message ("  {0} on {1} failed: {2}" -f $fileName, $volume, $outcome.Error) -Level WARNING
        }
    }

    $stopwatch.Stop()
    $status = if ($failed -eq 0) { 'ok' } elseif ($collected -eq 0) { 'failed' } else { 'partial' }
    $errorText = if ($errors.Count -gt 0) { ($errors | Select-Object -First 3) -join '; ' } else { $null }
    return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status $status `
        -Collected $collected -Failed $failed -Bytes $bytes -DurationMs $stopwatch.ElapsedMilliseconds -Error $errorText)
}
