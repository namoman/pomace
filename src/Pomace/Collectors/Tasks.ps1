#Requires -Version 5.1
<#
.SYNOPSIS
    Scheduled task collector.
.DESCRIPTION
    Runs schtasks once, then splits the verbose LIST output into one artifact per task,
    reproducing CIDER's Volatile/TASKS/task_*.command layout. Because LIST output is
    localised, the untouched raw capture is also kept as _schtasks_raw.command so nothing
    is lost if the block parser meets an unexpected locale.
#>

Set-StrictMode -Off

function ConvertTo-PomaceTaskRecord {
    <#
    .SYNOPSIS
        Turns one collected field set into a task record, or $null when it is not a task.
    .DESCRIPTION
        The task path is the longest value that starts with a separator; the 'folder' line
        is also a path but is always a strict prefix of the task path, so this holds across
        the localised variants seen so far.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][System.Collections.Specialized.OrderedDictionary] $Fields
    )

    if ($Fields.Count -eq 0) { return $null }

    # A real verbose task block carries a dozen or more fields. A block holding only the
    # folder and host name is the tail of the previous task's output, not a task; treating
    # it as one would invent a task named after a folder.
    if ($Fields.Count -lt 3) { return $null }

    $candidate = $null
    foreach ($key in $Fields.Keys) {
        $value = [string]$Fields[$key]
        if ([string]::IsNullOrWhiteSpace($value)) { continue }
        if (-not $value.StartsWith('\')) { continue }
        if ($null -eq $candidate -or $value.Length -gt $candidate.Length) { $candidate = $value }
    }

    if ([string]::IsNullOrWhiteSpace($candidate)) { return $null }

    $safe = $candidate.TrimStart('\').Replace('\', '_').Replace(' ', '_')
    $safe = ConvertTo-PomaceSafeName -Name $safe

    return [pscustomobject]@{
        TaskPath = $candidate
        Name     = ('task_' + $safe)
        Fields   = $Fields
    }
}

function ConvertFrom-PomaceSchtasksOutput {
    <#
    .SYNOPSIS
        Splits 'schtasks /query /fo LIST /v' output into task blocks.
    .OUTPUTS
        Array of objects: TaskPath, Fields (ordered dictionary), Name.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string] $Text
    )

    $tasks = New-Object System.Collections.ArrayList
    if ([string]::IsNullOrWhiteSpace($Text)) { return @() }

    $current = [ordered]@{}
    $lines = $Text -split "`r?`n"

    foreach ($line in $lines) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            $task = ConvertTo-PomaceTaskRecord -Fields $current
            if ($null -ne $task) { [void]$tasks.Add($task) }
            $current = [ordered]@{}
            continue
        }

        $match = [regex]::Match($line, '^([^:]{1,120}):\s?(.*)$')
        if (-not $match.Success) { continue }
        $key = $match.Groups[1].Value.Trim()
        $value = $match.Groups[2].Value.Trim()
        if ([string]::IsNullOrEmpty($key)) { continue }
        $current[$key] = $value
    }

    $lastTask = ConvertTo-PomaceTaskRecord -Fields $current
    if ($null -ne $lastTask) { [void]$tasks.Add($lastTask) }

    return @($tasks)
}

function Invoke-PomaceTasksArtifact {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Artifact,
        [Parameter(Mandatory = $true)][hashtable] $Context
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $spec = $Artifact.tasks
    $category = [string]$Artifact.category
    $outputDirectory = Join-PomacePath -Base $Context.OutputRoot -Child ([string]$spec.output).Replace('/', '\')
    $outputLiteral = ([string]$spec.output).Replace('\', '/')
    $timeout = if ($null -ne $spec.timeoutSec) { [int]$spec.timeoutSec } else { 300 }
    $arguments = ConvertTo-PomaceStringArray $spec.args

    if ($Context.DryRun) {
        Write-PomaceLog -Message ("  [dry-run] {0} : {1} {2}" -f $Artifact.id, $spec.exe, ($arguments -join ' ')) -Level INFO -Fields @{ artifact = $Artifact.id; event = 'dry-run' }
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'dry-run' -DurationMs $stopwatch.ElapsedMilliseconds)
    }

    Write-PomaceLog -Message ("Execute Command: {0} {1}" -f $spec.exe, ($arguments -join ' ')) -Level INFO -Fields @{ artifact = $Artifact.id; event = 'command' }

    $result = Invoke-PomaceNative -Executable $spec.exe -Arguments $arguments -TimeoutSec $timeout
    if ($result.Status -eq 'missing' -or ($result.Status -eq 'failed')) {
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'failed' `
            -DurationMs $stopwatch.ElapsedMilliseconds -Error ($result.Error + ' ' + $result.StdErr).Trim())
    }
    if ([string]::IsNullOrWhiteSpace($result.StdOut)) {
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'failed' `
            -DurationMs $stopwatch.ElapsedMilliseconds -Error 'schtasks produced no output')
    }

    $null = New-PomaceDirectory -Path $outputDirectory
    $timestamp = Get-PomaceTimestamp
    $collected = 0
    $failed = 0
    $bytes = 0L

    # Guaranteed-lossless raw capture first.
    try {
        $rawPath = Join-PomacePath -Base $outputDirectory -Child '_schtasks_raw.command'
        $rawRecord = New-PomaceCommandArtifact -Name 'ScheduledTasksRaw' -Command ($spec.exe + ' ' + ($arguments -join ' ')) `
            -StdOut $result.StdOut -StdErr $result.StdErr -ExitCode $result.ExitCode -DurationMs $result.DurationMs `
            -Output $outputLiteral -IncludeDiagnostics
        $null = Save-PomaceJsonFile -Path $rawPath -InputObject $rawRecord -Depth 8
        $hash = Get-PomaceFileHash -Path $rawPath -Algorithm $Context.HashAlgorithm
        $bytes += $hash.Bytes
        [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'collected' -SourcePath $rawPath `
            -RelativePath ($outputLiteral + '/_schtasks_raw.command') -LocalPath ($outputLiteral + '/_schtasks_raw.command') -Bytes $hash.Bytes -Hash $hash.Hash -Note 'raw-capture')
        $collected++
    } catch {
        $failed++
    }

    $tasks = @()
    try { $tasks = @(ConvertFrom-PomaceSchtasksOutput -Text $result.StdOut) } catch { $tasks = @() }

    if ($tasks.Count -eq 0) {
        Add-PomaceWarning -Message ("{0}: no task blocks could be parsed from the schtasks output; only the raw capture was kept" -f $Artifact.id)
        $stopwatch.Stop()
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'partial' `
            -Collected $collected -Failed $failed -Bytes $bytes -DurationMs $stopwatch.ElapsedMilliseconds `
            -Error 'per-task parsing produced no output')
    }

    foreach ($task in $tasks) {
        $targetPath = Join-PomacePath -Base $outputDirectory -Child ($task.Name + '.command')
        try {
            $record = @([ordered]@{
                Name         = $task.Name
                '@timestamp' = $timestamp
                Command      = ($spec.exe + ' ' + ($arguments -join ' '))
                Data         = $task.Fields
                output       = $outputLiteral
            })
            $null = Save-PomaceJsonFile -Path $targetPath -InputObject $record -Depth 10
            $hash = Get-PomaceFileHash -Path $targetPath -Algorithm $Context.HashAlgorithm
            $bytes += $hash.Bytes
            $collected++
            [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'collected' -SourcePath $targetPath `
                -RelativePath ($outputLiteral + '/' + $task.Name + '.command') -LocalPath ($outputLiteral + '/' + $task.Name + '.command') -Bytes $hash.Bytes -Hash $hash.Hash -Note $task.TaskPath)
        } catch {
            $failed++
            if ($failed -le 10) {
                Write-PomaceLog -Message ("  task {0} failed: {1}" -f $task.Name, $_.Exception.Message) -Level WARNING -Fields @{ artifact = $Artifact.id; path = $task.Name }
            }
        }
    }

    $stopwatch.Stop()
    $status = if ($failed -eq 0) { 'ok' } else { 'partial' }
    Write-PomaceLog -Message ("Parsed {0} scheduled tasks" -f $tasks.Count) -Level INFO -Fields @{ artifact = $Artifact.id; count = $tasks.Count }
    return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status $status `
        -Collected $collected -Failed $failed -Bytes $bytes -DurationMs $stopwatch.ElapsedMilliseconds)
}
