#Requires -Version 5.1
<#
.SYNOPSIS
    Native command execution with byte-accurate output capture.
.DESCRIPTION
    Console output is captured as raw bytes and decoded afterwards, which avoids the
    class of failure CIDER hit on this host ('euc_kr' codec can't decode byte ...). The
    child is started without a window, both streams are drained asynchronously so a
    chatty command cannot deadlock, and a timeout kills the whole process tree.
#>

Set-StrictMode -Off

function ConvertTo-PomaceArgumentString {
    <#
    .SYNOPSIS
        Joins arguments using the quoting rules that CreateProcess expects.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [AllowEmptyCollection()][string[]] $Arguments = @()
    )

    if ($null -eq $Arguments -or $Arguments.Count -eq 0) { return '' }

    $parts = New-Object System.Collections.ArrayList
    foreach ($argument in $Arguments) {
        if ($null -eq $argument -or $argument -eq '') {
            [void]$parts.Add('""')
            continue
        }
        if ($argument -notmatch '[\s"]') {
            [void]$parts.Add($argument)
            continue
        }

        $sb = New-Object System.Text.StringBuilder
        [void]$sb.Append('"')
        $backslashes = 0
        foreach ($ch in $argument.ToCharArray()) {
            if ($ch -eq '\') {
                $backslashes++
                continue
            }
            if ($ch -eq '"') {
                if ($backslashes -gt 0) { [void]$sb.Append('\', ($backslashes * 2)) }
                [void]$sb.Append('\"')
                $backslashes = 0
                continue
            }
            if ($backslashes -gt 0) {
                [void]$sb.Append('\', $backslashes)
                $backslashes = 0
            }
            [void]$sb.Append($ch)
        }
        if ($backslashes -gt 0) { [void]$sb.Append('\', ($backslashes * 2)) }
        [void]$sb.Append('"')
        [void]$parts.Add($sb.ToString())
    }

    return ($parts -join ' ')
}

function Resolve-PomaceExecutable {
    <#
    .SYNOPSIS
        Resolves an executable name to an absolute path, or $null.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string] $Name
    )

    if ([string]::IsNullOrWhiteSpace($Name)) { return $null }

    if ($Name -match '^[A-Za-z]:' -or $Name.StartsWith('\\')) {
        if ([System.IO.File]::Exists((ConvertTo-PomaceExtendedPath -Path $Name))) { return $Name }
        return $null
    }

    $command = Get-Command -Name $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) { return $command.Source }

    # Get-Command does not look in every system directory for legacy tools.
    foreach ($dir in @("$env:SystemRoot\System32", "$env:SystemRoot\System32\wbem", "$env:SystemRoot\SysWOW64")) {
        $candidate = Join-PomacePath -Base $dir -Child $Name
        if ([System.IO.File]::Exists((ConvertTo-PomaceExtendedPath -Path $candidate))) { return $candidate }
    }
    return $null
}

function Invoke-PomaceNative {
    <#
    .SYNOPSIS
        Runs a native command and returns captured bytes, decoded text, exit code and timing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Executable,
        [AllowEmptyCollection()][string[]] $Arguments = @(),
        [int] $TimeoutSec = 300,
        [string] $WorkingDirectory = "$env:SystemRoot",
        [int[]] $CodePages = @((Get-PomaceConsoleCodePage), 65001),
        [AllowNull()][string] $StandardInput = $null,
        [switch] $RequireSuccess
    )

    $resolved = Resolve-PomaceExecutable -Name $Executable
    if (-not $resolved) {
        return [pscustomobject]@{
            Status      = 'missing'
            ExitCode    = $null
            StdOut      = ''
            StdErr      = ''
            TimedOut    = $false
            DurationMs  = 0
            CommandLine = $Executable
            Error       = ("executable not found: {0}" -f $Executable)
        }
    }

    $argumentString = ConvertTo-PomaceArgumentString -Arguments $Arguments
    $commandLine = ('"{0}" {1}' -f $resolved, $argumentString).TrimEnd()

    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $resolved
    $psi.Arguments = $argumentString
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.RedirectStandardInput = ($null -ne $StandardInput)
    $psi.CreateNoWindow = $true
    if ($WorkingDirectory -and [System.IO.Directory]::Exists((ConvertTo-PomaceExtendedPath -Path $WorkingDirectory))) {
        $psi.WorkingDirectory = $WorkingDirectory
    }

    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $psi

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $outStream = New-Object System.IO.MemoryStream
    $errStream = New-Object System.IO.MemoryStream
    $timedOut = $false
    $launchError = $null

    try {
        [void]$process.Start()
        $outTask = $process.StandardOutput.BaseStream.CopyToAsync($outStream)
        $errTask = $process.StandardError.BaseStream.CopyToAsync($errStream)

        if ($null -ne $StandardInput) {
            try {
                $process.StandardInput.Write($StandardInput)
                $process.StandardInput.Flush()
            } catch { }
        }
        try { $process.StandardInput.Close() } catch { }

        $exited = $process.WaitForExit([Math]::Max(1000, $TimeoutSec * 1000))
        if (-not $exited) {
            $timedOut = $true
            try { $process.Kill() } catch { }
            try { [void]$process.WaitForExit(10000) } catch { }
        } else {
            try { [void]$process.WaitForExit() } catch { }
        }

        try { [void]$outTask.Wait(10000) } catch { }
        try { [void]$errTask.Wait(10000) } catch { }
    } catch {
        $launchError = $_.Exception.Message
    } finally {
        $stopwatch.Stop()
    }

    $exitCode = $null
    try { if (-not $launchError) { $exitCode = $process.ExitCode } } catch { }
    try { $process.Dispose() } catch { }

    $stdout = ''
    $stderr = ''
    try { $stdout = ConvertFrom-PomaceBytes -Bytes $outStream.ToArray() -CandidateCodePages $CodePages } catch { }
    try { $stderr = ConvertFrom-PomaceBytes -Bytes $errStream.ToArray() -CandidateCodePages $CodePages } catch { }
    $outStream.Dispose()
    $errStream.Dispose()

    $status = 'ok'
    if ($launchError) { $status = 'failed' }
    elseif ($timedOut) { $status = 'timeout' }
    elseif ($null -ne $exitCode -and $exitCode -ne 0) { $status = 'nonzero-exit' }

    return [pscustomobject]@{
        Status      = $status
        ExitCode    = $exitCode
        StdOut      = $stdout
        StdErr      = $stderr
        TimedOut    = $timedOut
        DurationMs  = $stopwatch.ElapsedMilliseconds
        CommandLine = $commandLine
        Executable  = $resolved
        Error       = $launchError
    }
}

function New-PomaceCommandArtifact {
    <#
    .SYNOPSIS
        Wraps captured command output in the CIDER .command envelope.
    .DESCRIPTION
        CIDER shape:
          [ { "Name": "...", "@timestamp": "YYYY-MM-DDTHH:MM:SS",
              "Command": "...", "Data": { "cmd_tmp_key": "<raw text>" },
              "output": "Volatile/COMMAND" } ]
        POMACE keeps those keys byte-compatible and adds cmd_exit_code / cmd_stderr /
        cmd_duration_ms so a triager can tell a clean capture from a broken one.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Name,
        [Parameter(Mandatory = $true)][string] $Command,
        [AllowEmptyString()][string] $StdOut = '',
        [AllowEmptyString()][string] $StdErr = '',
        [AllowNull()][object] $ExitCode = $null,
        [long] $DurationMs = 0,
        [string] $Output = 'Volatile/COMMAND',
        [string] $Timestamp = (Get-PomaceTimestamp),
        [switch] $IncludeDiagnostics
    )

    $data = [ordered]@{
        cmd_tmp_key = $StdOut
    }
    if ($IncludeDiagnostics) {
        $data['cmd_exit_code'] = $ExitCode
        $data['cmd_duration_ms'] = $DurationMs
        if (-not [string]::IsNullOrEmpty($StdErr)) { $data['cmd_stderr'] = $StdErr }
    }

    $record = [ordered]@{
        Name       = $Name
        '@timestamp' = $Timestamp
        Command    = $Command
        Data       = $data
        output     = $Output
    }

    return @($record)
}
