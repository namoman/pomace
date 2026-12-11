#Requires -Version 5.1
<#
.SYNOPSIS
    Per-process module inventory.
.DESCRIPTION
    Reproduces CIDER's WinProcWithModules_<name>_<pid>.command artifacts, which come from
    its PROC_LIST / PROC_DLL_LIST modules. Module enumeration needs PROCESS_QUERY_LIMITED_
    INFORMATION and, for 32-bit targets from a 64-bit host, a matching bitness helper;
    where that is impossible the process is still recorded with an empty module list and
    an explicit reason, so the gap is auditable.

    Handle enumeration (CIDER's PROC_HANDLE_LIST) is not implemented; use handle.exe or
    System Informer until it is. There is no managed API for the handle table, but P/Invoke
    on NtQuerySystemInformation reaches it, so this is missing work rather than a platform
    limitation.
#>

Set-StrictMode -Off

function Get-PomaceProcessInventory {
    <#
    .SYNOPSIS
        Returns one record per running process, including owner and loaded modules.
    #>
    [CmdletBinding()]
    param(
        [int] $MaxProcesses = 1000,
        [int] $MaxModulesPerProcess = 4096
    )

    $records = New-Object System.Collections.ArrayList
    $processed = 0

    $owners = @{}
    try {
        foreach ($owner in @(Get-CimInstance -ClassName Win32_Process -Property ProcessId, ExecutablePath, CommandLine, CreationDate -ErrorAction Stop)) {
            if ($null -ne $owner.ProcessId) { $owners[[int]$owner.ProcessId] = $owner }
        }
    } catch { }

    foreach ($process in (Get-Process -ErrorAction SilentlyContinue | Sort-Object Id)) {
        $processed++
        if ($processed -gt $MaxProcesses) { break }

        $modules = New-Object System.Collections.ArrayList
        $moduleError = $null
        try {
            $collection = $process.Modules
            $count = 0
            foreach ($module in $collection) {
                if ($count -ge $MaxModulesPerProcess) { break }
                [void]$modules.Add([pscustomobject]@{
                    Name     = [string]$module.ModuleName
                    Path     = [string]$module.FileName
                    BaseAddress = ('0x{0:X}' -f $module.BaseAddress.ToInt64())
                    Size     = [long]$module.ModuleMemorySize
                })
                $count++
            }
        } catch {
            $moduleError = $_.Exception.Message
        }

        $owner = $owners[$process.Id]
        $path = $null
        try { $path = $process.Path } catch { }
        if (-not $path -and $owner) { $path = [string]$owner.ExecutablePath }

        $startTime = $null
        try { $startTime = $process.StartTime.ToString('o') } catch { $startTime = $null }

        $commandLine = $null
        if ($owner) { $commandLine = [string]$owner.CommandLine }

        [void]$records.Add([pscustomobject]@{
            Id          = $process.Id
            Name        = $process.ProcessName
            Path        = $path
            CommandLine = $commandLine
            StartTime   = $startTime
            Modules     = @($modules)
            ModuleError = $moduleError
        })
    }

    return @($records)
}

function Invoke-PomaceProcessArtifact {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Artifact,
        [Parameter(Mandatory = $true)][hashtable] $Context
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $spec = $Artifact.process
    $category = [string]$Artifact.category
    $outputRelative = if ($spec.output) { [string]$spec.output } else { 'Volatile/COMMAND' }
    $outputDirectory = Join-PomacePath -Base $Context.OutputRoot -Child $outputRelative.Replace('/', '\')
    $outputLiteral = $outputRelative.Replace('\', '/')
    $prefix = if ($spec.fileNamePrefix) { [string]$spec.fileNamePrefix } else { 'WinProcWithModules_' }
    $timestamp = Get-PomaceTimestamp

    if ($Context.DryRun) {
        Write-PomaceLog -Message ("  [dry-run] {0} : per-process module inventory" -f $Artifact.id) -Level INFO -Fields @{ artifact = $Artifact.id; event = 'dry-run' }
        $stopwatch.Stop()
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'dry-run' -DurationMs $stopwatch.ElapsedMilliseconds)
    }

    $null = New-PomaceDirectory -Path $outputDirectory
    $inventory = @(Get-PomaceProcessInventory)
    $collected = 0
    $failed = 0
    $bytes = 0L

    foreach ($process in $inventory) {
        $safeName = ConvertTo-PomaceSafeName -Name $process.Name
        $fileName = ('{0}{1}_{2}.command' -f $prefix, $safeName, $process.Id)
        $targetPath = Join-PomacePath -Base $outputDirectory -Child $fileName

        try {
            $lines = New-Object System.Collections.ArrayList
            foreach ($module in $process.Modules) {
                [void]$lines.Add(('{0} {1} {2}' -f $module.BaseAddress, $module.Size, $module.Path))
            }
            if ($process.ModuleError) { [void]$lines.Add(('# module enumeration failed: ' + $process.ModuleError)) }

            $record = @([ordered]@{
                Name         = ($prefix + $safeName + '_' + $process.Id)
                '@timestamp' = $timestamp
                Command      = 'PROC_DLL_LIST (POMACE)'
                Data         = [ordered]@{
                    cmd_tmp_key = ($lines -join "`r`n")
                    process     = [ordered]@{
                        pid         = $process.Id
                        name        = $process.Name
                        path        = $process.Path
                        commandLine = $process.CommandLine
                        startTime   = $process.StartTime
                        moduleCount = @($process.Modules).Count
                        moduleError = $process.ModuleError
                    }
                }
                output       = $outputLiteral
            })
            $null = Save-PomaceJsonFile -Path $targetPath -InputObject $record -Depth 8
            $hash = Get-PomaceFileHash -Path $targetPath -Algorithm $Context.HashAlgorithm
            $bytes += $hash.Bytes
            $collected++
            [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'collected' -SourcePath $targetPath `
                -RelativePath ($outputLiteral + '/' + $fileName) -LocalPath ($outputLiteral + '/' + $fileName) -Bytes $hash.Bytes -Hash $hash.Hash -Note ('pid ' + $process.Id))
        } catch {
            $failed++
        }
    }

    $stopwatch.Stop()
    $status = if ($failed -eq 0) { 'ok' } elseif ($collected -eq 0) { 'failed' } else { 'partial' }
    Write-PomaceLog -Message ("Captured module inventory for {0} process(es)" -f $collected) -Level INFO -Fields @{ artifact = $Artifact.id; count = $collected }
    return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status $status `
        -Collected $collected -Failed $failed -Bytes $bytes -DurationMs $stopwatch.ElapsedMilliseconds)
}
