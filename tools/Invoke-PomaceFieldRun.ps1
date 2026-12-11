<#
.SYNOPSIS
    Standard field run: live response first, then full collection, then verification.

.DESCRIPTION
    Implements the procedure in manual/OPERATIONS.md section 2 as one command, so an operator
    under time pressure cannot accidentally do the disk phase before securing volatile
    state.

    Two sessions are produced by default:
      1. <HOST>_<YYMMDD>_<HHMMSS>        volatile profile  (minutes)
      2. <HOST>_<YYMMDD>_<HHMMSS>        full profile      (tens of minutes)

.EXAMPLE
    .\tools\Invoke-PomaceFieldRun.ps1 -Output E:\ir -ToolsPath .\bin

.EXAMPLE
    .\tools\Invoke-PomaceFieldRun.ps1 -Output E:\ir -SkipVolatile -Compress
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [string] $Output,

    [string] $ToolsPath,

    [switch] $UseVss,

    [switch] $Compress,

    [switch] $SkipVolatile,

    [switch] $SkipFull,

    [string[]] $Exclude = @(),

    [long] $MaxTotalBytes = 0,

    [string] $HashAlgorithm = 'SHA256'
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
$entry = Join-Path $repoRoot 'src\pomace.ps1'
if (-not (Test-Path -LiteralPath $entry)) { throw "pomace.ps1 not found at $entry" }

$outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output)
if (-not (Test-Path -LiteralPath $outputPath)) { $null = New-Item -ItemType Directory -Path $outputPath -Force }

$toolArgs = @()
if ($ToolsPath) { $toolArgs += @('-ToolsPath', $ToolsPath) }
if ($Exclude.Count -gt 0) { $toolArgs += @('-Exclude', ($Exclude -join ',')) }
if ($MaxTotalBytes -gt 0) { $toolArgs += @('-MaxTotalBytes', [string]$MaxTotalBytes) }
if ($HashAlgorithm -ne 'SHA256') { $toolArgs += @('-HashAlgorithm', $HashAlgorithm) }

function Invoke-Phase {
    param([string] $Label, [string[]] $Arguments)

    Write-Host ''
    Write-Host ('=' * 70) -ForegroundColor Cyan
    Write-Host ('  {0}' -f $Label) -ForegroundColor Cyan
    Write-Host ('=' * 70) -ForegroundColor Cyan

    $started = Get-Date
    & $entry @Arguments
    $code = $LASTEXITCODE
    $elapsed = (Get-Date) - $started

    Write-Host ('  -> exit {0} after {1:N1}s' -f $code, $elapsed.TotalSeconds) -ForegroundColor $(if ($code -eq 0) { 'Green' } else { 'Yellow' })
    return $code
}

Write-Host ''
Write-Host 'POMACE field run' -ForegroundColor White
Write-Host ('  output      : {0}' -f $outputPath)
Write-Host ('  tools       : {0}' -f $(if ($ToolsPath) { $ToolsPath } else { '(none)' }))
Write-Host ('  vss         : {0}' -f [bool]$UseVss)
Write-Host ('  compress    : {0}' -f [bool]$Compress)

# Step 0 — catalog integrity. Never start collecting from a broken catalog.
Write-Host ''
Write-Host 'Step 0 — catalog validation' -ForegroundColor White
& $entry -Action validate
if ($LASTEXITCODE -ne 0) { throw 'Catalog validation failed; refusing to collect.' }

$elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole(
    [Security.Principal.WindowsBuiltInRole]::Administrator)
Write-Host ('  elevated    : {0}' -f $elevated) -ForegroundColor $(if ($elevated) { 'Green' } else { 'Yellow' })
if (-not $elevated) {
    Write-Host '  WARNING: not elevated. RAW NTFS, VSS and several hives will fail.' -ForegroundColor Yellow
}

$volatileSession = $null
$fullSession = $null
$failures = New-Object System.Collections.ArrayList

# Step 1 — volatile first. This is the unrecoverable data.
if (-not $SkipVolatile) {
    $arguments = @('-Action', 'collect', '-Profile', 'volatile', '-Output', $outputPath) + $toolArgs
    $code = Invoke-Phase -Label 'Step 1 — volatile collection' -Arguments $arguments
    if ($code -ne 0) { [void]$failures.Add('volatile collection') }
}

# Step 2 — full collection.
if (-not $SkipFull) {
    $arguments = @('-Action', 'collect', '-Profile', 'full', '-Output', $outputPath) + $toolArgs
    if ($UseVss) { $arguments += '-UseVss' }
    if ($Compress) { $arguments += '-Compress' }
    $code = Invoke-Phase -Label 'Step 2 — full collection' -Arguments $arguments
    if ($code -ne 0) { [void]$failures.Add('full collection') }
}

# Step 3 — verify everything produced in this run.
Write-Host ''
Write-Host ('=' * 70) -ForegroundColor Cyan
Write-Host '  Step 3 — verification' -ForegroundColor Cyan
Write-Host ('=' * 70) -ForegroundColor Cyan

$sessions = @(Get-ChildItem -LiteralPath $outputPath -Directory -ErrorAction SilentlyContinue |
    Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'manifest\collection.json') } |
    Sort-Object CreationTime)

if ($sessions.Count -eq 0) {
    Write-Host '  No session folders found to verify.' -ForegroundColor Yellow
} else {
    foreach ($session in $sessions) {
        Write-Host ''
        Write-Host ('  {0}' -f $session.Name) -ForegroundColor White
        & $entry -Action verify -Input $session.FullName
        if ($LASTEXITCODE -ne 0) { [void]$failures.Add(('verify ' + $session.Name)) }
    }
}

Write-Host ''
Write-Host ('=' * 70) -ForegroundColor Cyan
if ($failures.Count -eq 0) {
    Write-Host '  FIELD RUN OK' -ForegroundColor Green
} else {
    Write-Host ('  FIELD RUN COMPLETED WITH {0} ISSUE(S)' -f $failures.Count) -ForegroundColor Yellow
    foreach ($failure in $failures) { Write-Host ('   - {0}' -f $failure) -ForegroundColor Yellow }
    Write-Host '  Review manifest/collection.json warnings before hand-over.' -ForegroundColor Yellow
}
Write-Host ''
Write-Host '  Hand-over checklist (manual/OPERATIONS.md section 6):' -ForegroundColor Gray
Write-Host '   [ ] session name and start/finish time recorded' -ForegroundColor Gray
Write-Host '   [ ] artifactsFailed and warnings[] reviewed' -ForegroundColor Gray
Write-Host '   [ ] verify verdict OK' -ForegroundColor Gray
Write-Host '   [ ] archive .sha256 recorded with the transfer media' -ForegroundColor Gray
Write-Host '   [ ] tool version and catalogVersion noted' -ForegroundColor Gray
Write-Host ''

if ($failures.Count -gt 0) { exit 1 }
exit 0
