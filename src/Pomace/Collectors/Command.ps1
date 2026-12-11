#Requires -Version 5.1
<#
.SYNOPSIS
    Command artifact collector: runs a tool and stores the result as a .command artifact.
.DESCRIPTION
    Output is written as a JSON array holding exactly one record, matching CIDER:
    [ { "Name", "@timestamp", "Command", "Data": { "cmd_tmp_key" }, "output" } ].
#>

Set-StrictMode -Off

function Invoke-PomaceCommandArtifact {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Artifact,
        [Parameter(Mandatory = $true)][hashtable] $Context
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $spec = $Artifact.command
    $category = [string]$Artifact.category
    $outputDirectory = Join-PomacePath -Base $Context.OutputRoot -Child ([string]$spec.output).Replace('/', '\')
    $artifactName = [string]$spec.artifactName
    $targetPath = Join-PomacePath -Base $outputDirectory -Child ($artifactName + '.command')

    $arguments = @()
    foreach ($argument in (ConvertTo-PomaceStringArray $spec.args)) {
        if ($argument -eq '{{OUTPUT_FILE}}') {
            $arguments += (Join-PomacePath -Base $outputDirectory -Child ($artifactName + '.csv'))
        } else {
            $arguments += $argument
        }
    }
    $timeout = if ($null -ne $spec.timeoutSec) { [int]$spec.timeoutSec } else { 300 }

    $commandLine = (@($spec.exe) + $arguments) -join ' '

    if ($Context.DryRun) {
        Write-PomaceLog -Message ("  [dry-run] {0} : {1}" -f $Artifact.id, $commandLine) -Level INFO -Fields @{ artifact = $Artifact.id; event = 'dry-run' }
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'dry-run' -DurationMs $stopwatch.ElapsedMilliseconds)
    }

    Write-PomaceLog -Message ("Execute Command: {0}" -f $commandLine) -Level INFO -Fields @{ artifact = $Artifact.id; event = 'command' }

    $result = Invoke-PomaceNative -Executable $spec.exe -Arguments $arguments -TimeoutSec $timeout

    $status = 'ok'
    $errorText = $null

    switch ($result.Status) {
        'missing' {
            $status = 'skipped'
            $errorText = $result.Error
            Add-PomaceWarning -Message ("{0}: {1}" -f $Artifact.id, $result.Error)
        }
        'timeout' {
            $status = 'partial'
            $errorText = ('timed out after {0}s' -f $timeout)
            Add-PomaceWarning -Message ("{0}: {1}" -f $Artifact.id, $errorText)
        }
        'failed' {
            $status = 'failed'
            $errorText = $result.Error
        }
        'nonzero-exit' {
            $status = 'partial'
            $errorText = ('exit code {0}: {1}' -f $result.ExitCode, $result.StdErr.Trim())
            Add-PomaceWarning -Message ("{0}: nonzero exit {1}" -f $Artifact.id, $result.ExitCode)
        }
    }

    if ($status -ne 'skipped') {
        try {
            $null = New-PomaceDirectory -Path $outputDirectory
            $record = New-PomaceCommandArtifact -Name $artifactName -Command $commandLine -StdOut $result.StdOut `
                -StdErr $result.StdErr -ExitCode $result.ExitCode -DurationMs $result.DurationMs `
                -Output ([string]$spec.output).Replace('\', '/') -IncludeDiagnostics
            $null = Save-PomaceJsonFile -Path $targetPath -InputObject $record -Depth 8

            $hash = Get-PomaceFileHash -Path $targetPath -Algorithm $Context.HashAlgorithm
            $relativeTarget = ([string]$spec.output).Replace('\', '/') + '/' + $artifactName + '.command'
            [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'collected' -SourcePath $targetPath `
                -RelativePath $relativeTarget -LocalPath $relativeTarget `
                -Bytes $hash.Bytes -Hash $hash.Hash -Note 'generated')
        } catch {
            $status = 'failed'
            $errorText = $_.Exception.Message
        }
    }

    $stopwatch.Stop()
    $collected = if ($status -ne 'skipped') { 1 } else { 0 }
    return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status $status `
        -Collected $collected -DurationMs $stopwatch.ElapsedMilliseconds -Error $errorText)
}
