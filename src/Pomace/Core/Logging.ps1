#Requires -Version 5.1
<#
.SYNOPSIS
    JSONL logging with CIDER-compatible shape.
.DESCRIPTION
    Each record is one line of JSON: {"@timestamp":"...","type":"[INFO]","msg":"..."}.
    POMACE adds optional structured fields (event, artifact, path, bytes, error) which a
    CIDER-only consumer can ignore. Writes are flushed per record so that a crashed or
    interrupted run still leaves a usable log behind.
#>

Set-StrictMode -Off

$script:LogLevels = @{ DEBUG = 10; INFO = 20; WARNING = 30; ERROR = 40 }

function Initialize-PomaceLog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [string] $Level = 'INFO'
    )

    $dir = New-PomaceDirectory -Path ([System.IO.Path]::GetDirectoryName($Path))
    $null = $dir
    $extended = ConvertTo-PomaceExtendedPath -Path $Path
    if ([System.IO.File]::Exists($extended)) { [System.IO.File]::Delete($extended) }
    [System.IO.File]::WriteAllText($extended, '', (New-Object System.Text.UTF8Encoding($false)))

    $script:Run.LogPath = $Path
    $script:Run.LogLevel = $Level
    return $Path
}

function Write-PomaceLog {
    <#
    .SYNOPSIS
        Appends one JSONL record to the run log and echoes a human line to the console.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Message,
        [ValidateSet('DEBUG', 'INFO', 'WARNING', 'ERROR')]
        [string] $Level = 'INFO',
        [hashtable] $Fields = @{}
    )

    $levelName = $Level.ToUpperInvariant()
    $threshold = 20
    if ($script:Run -and $script:Run.LogLevel -and $script:LogLevels.ContainsKey($script:Run.LogLevel)) {
        $threshold = $script:LogLevels[$script:Run.LogLevel]
    }
    if ($script:LogLevels[$levelName] -lt $threshold) { return }

    $record = [ordered]@{
        '@timestamp' = (Get-PomaceLogTimestamp)
        'type'       = "[$levelName]"
        'msg'        = $Message
    }
    if ($Fields) {
        foreach ($key in $Fields.Keys) {
            if ([string]::IsNullOrEmpty([string]$key)) { continue }
            if ($key -in @('@timestamp', 'type', 'msg')) { continue }
            $record[$key] = $Fields[$key]
        }
    }

    $line = ($record | ConvertTo-Json -Depth 6 -Compress)
    if ($script:Run -and $script:Run.LogPath) {
        try {
            $extended = ConvertTo-PomaceExtendedPath -Path $script:Run.LogPath
            [System.IO.File]::AppendAllText($extended, $line + [Environment]::NewLine, (New-Object System.Text.UTF8Encoding($false)))
        } catch {
            Write-Host ("  ! could not write log: {0}" -f $_.Exception.Message) -ForegroundColor DarkYellow
        }
    }

    $prefix = switch ($levelName) {
        'ERROR'   { '[x]' }
        'WARNING' { '[!]' }
        'DEBUG'   { '[.]' }
        default   { '[+]' }
    }
    $color = switch ($levelName) {
        'ERROR'   { 'Red' }
        'WARNING' { 'Yellow' }
        'DEBUG'   { 'DarkGray' }
        default   { 'Gray' }
    }
    if ($script:Run -and $script:Run.Quiet -and $levelName -ne 'ERROR') { return }
    Write-Host ("{0} {1}" -f $prefix, $Message) -ForegroundColor $color
}
