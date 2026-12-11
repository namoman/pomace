<#
.SYNOPSIS
    POMACE command line entry point.
.DESCRIPTION
    Thin wrapper around the Pomace module so operators can run a single .ps1 file from a
    USB stick or a share without installing anything.

.EXAMPLE
    .\pomace.ps1 -Action collect -Profile triage -Output D:\ir

.EXAMPLE
    .\pomace.ps1 -Action collect -DryRun -Profile full

.EXAMPLE
    .\pomace.ps1 -Action verify -Input .\WORKSTATION01_260101_120000

.EXAMPLE
    .\pomace.ps1 -Action inspect -Input .\WORKSTATION01_260101_120000
#>
[CmdletBinding()]
param(
    [ValidateSet('collect', 'verify', 'inspect', 'list-profiles', 'list-artifacts', 'validate', 'version')]
    [string] $Action = 'collect',

    [Alias('Output', 'o')]
    [string] $OutputPath = (Get-Location).Path,

    [Alias('Input', 'Path')]
    [string] $InputPath,

    [string] $Profile = 'full',

    [string[]] $Include = @(),

    [string[]] $Exclude = @(),

    [ValidateSet('SHA256', 'SHA1', 'MD5')]
    [string] $HashAlgorithm = 'SHA256',

    [switch] $DryRun,

    [switch] $UseVss,

    [switch] $KeepVss,

    [switch] $Compress,

    [switch] $Encrypt,

    [string] $Password,

    [string] $ToolsPath,

    [long] $MaxTotalBytes = 0,

    [string] $SessionName,

    [switch] $Quiet,

    [switch] $SkipHash
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$moduleManifest = Join-Path $PSScriptRoot 'Pomace\Pomace.psd1'
if (-not (Test-Path -LiteralPath $moduleManifest)) {
    throw "Pomace module not found at $moduleManifest"
}
Import-Module $moduleManifest -Force

# Resolve user supplied paths against the caller's PowerShell location, not the
# process working directory (they differ when the operator has used cd).
function Resolve-UserPath([string] $Path) {
    if ([string]::IsNullOrWhiteSpace($Path)) { return $Path }
    try {
        return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    } catch {
        return $Path
    }
}

$OutputPath = Resolve-UserPath $OutputPath
if (-not [string]::IsNullOrWhiteSpace($InputPath)) { $InputPath = Resolve-UserPath $InputPath }
if (-not [string]::IsNullOrWhiteSpace($ToolsPath)) { $ToolsPath = Resolve-UserPath $ToolsPath }

function Format-Size([long] $bytes) {
    if ($bytes -ge 1GB) { return ('{0:N2} GB' -f ($bytes / 1GB)) }
    if ($bytes -ge 1MB) { return ('{0:N1} MB' -f ($bytes / 1MB)) }
    if ($bytes -ge 1KB) { return ('{0:N0} KB' -f ($bytes / 1KB)) }
    return ('{0} B' -f $bytes)
}

switch ($Action) {
    'version' {
        Write-Host ('POMACE {0}' -f (Get-PomaceFileVersionInfo).pomaceVersion)
        exit 0
    }

    'list-profiles' {
        foreach ($name in Get-PomaceProfile) {
            $profileObject = Get-PomaceProfile -Name $name
            $count = @(Select-PomaceArtifact -Catalog (Get-PomaceCatalog) -Profile $profileObject).Count
            Write-Host ('{0,-12} {1,3} artifacts  {2}' -f $name, $count, $profileObject.description)
        }
        exit 0
    }

    'list-artifacts' {
        $catalog = Get-PomaceCatalog
        foreach ($artifact in $catalog.artifacts) {
            $volatile = if ($artifact.volatile) { 'volatile' } else { 'disk    ' }
            $default = if ($artifact.default) { 'default' } else { '       ' }
            Write-Host ('{0,-32} {1,-9} {2,-12} {3,-8} {4}' -f $artifact.id, $artifact.category, $artifact.collection, $volatile, $default)
        }
        Write-Host ''
        Write-Host ('{0} artifacts (catalog {1})' -f $catalog.artifacts.Count, $catalog.catalogVersion)
        exit 0
    }

    'validate' {
        $catalog = Get-PomaceCatalog
        $problems = @(Test-PomaceCatalog -Catalog $catalog)
        $problems += @(Test-PomaceProfileCatalog -Catalog $catalog)
        if ($problems.Count -gt 0) {
            Write-Host 'Catalog validation FAILED:' -ForegroundColor Red
            foreach ($problem in $problems) { Write-Host ('  - {0}' -f $problem) -ForegroundColor Red }
            exit 1
        }
        Write-Host ('Catalog OK: {0} artifacts, profiles OK' -f $catalog.artifacts.Count) -ForegroundColor Green
        exit 0
    }

    'verify' {
        if ([string]::IsNullOrWhiteSpace($InputPath)) { throw '-Input is required for -Action verify' }
        $result = Test-PomaceCollection -Path $InputPath -SkipHash:$SkipHash

        Write-Host ''
        Write-Host ('  Session : {0}' -f $result.Root)
        Write-Host ('  Manifest: {0}' -f $(if ($result.HasManifest) { 'files.csv' } else { 'MISSING' }))
        if ($result.Manifest -and $result.Manifest.session) {
            Write-Host ('  Host    : {0}   started {1}' -f $result.Manifest.session.hostName, $result.Manifest.session.startedAt)
            Write-Host ('  Tool    : {0} {1}' -f $result.Manifest.tool.name, $result.Manifest.tool.version)
        }
        if ($result.LogSummary) {
            Write-Host ('  Log     : {0} lines, {1} error(s), {2} warning(s)' -f $result.LogSummary.Lines, $result.LogSummary.Errors, $result.LogSummary.Warnings)
        }
        Write-Host ''
        Write-Host ('  Rows          : {0}' -f $result.Rows)
        Write-Host ('  Collected     : {0}' -f $result.Collected)
        Write-Host ('  Missing       : {0}' -f $result.Missing)
        Write-Host ('  Size mismatch : {0}' -f $result.SizeMismatch)
        Write-Host ('  Hash mismatch : {0}' -f $result.HashMismatch)
        Write-Host ('  Unhashed rows : {0}' -f $result.Unhashed)
        Write-Host ('  Orphans       : {0}' -f $result.Orphans)
        Write-Host ''

        if ($result.Problems.Count -gt 0) {
            Write-Host '  Problems:' -ForegroundColor Yellow
            foreach ($problem in $result.Problems) { Write-Host ('   - {0}' -f $problem) -ForegroundColor Yellow }
            Write-Host ''
        }

        $failed = ($result.Missing + $result.SizeMismatch + $result.HashMismatch) -gt 0
        if ($failed) {
            Write-Host '  VERDICT: FAILED' -ForegroundColor Red
            exit 1
        }
        if (-not $result.HasManifest) {
            Write-Host '  VERDICT: NO MANIFEST' -ForegroundColor Yellow
            exit 2
        }
        Write-Host '  VERDICT: OK' -ForegroundColor Green
        exit 0
    }

    'inspect' {
        if ([string]::IsNullOrWhiteSpace($InputPath)) { throw '-Input is required for -Action inspect' }
        $inventory = @(Get-PomaceCollectionInventory -Path $InputPath)
        if ($inventory.Count -eq 0) {
            Write-Host 'No categories found. Is this a collection folder?' -ForegroundColor Yellow
            exit 2
        }

        $totalFiles = 0
        $totalBytes = 0L
        foreach ($area in ($inventory | Group-Object Area)) {
            Write-Host ''
            Write-Host ('  [{0}]' -f $area.Name) -ForegroundColor Cyan
            foreach ($row in $area.Group) {
                $label = if ($row.Volume) { '{0}\{1}' -f $row.Volume, $row.Category } else { $row.Category }
                Write-Host ('    {0,-42} {1,8} files  {2,12}' -f $label, $row.Files, (Format-Size $row.Bytes))
                $totalFiles += $row.Files
                $totalBytes += $row.Bytes
            }
        }
        Write-Host ''
        Write-Host ('  TOTAL: {0} files, {1} objects ({2})' -f $totalFiles, $inventory.Count, (Format-Size $totalBytes)) -ForegroundColor Green
        exit 0
    }

    default {
        $summary = Invoke-PomaceCollection -OutputPath $OutputPath -Profile $Profile -Include $Include -Exclude $Exclude `
            -HashAlgorithm $HashAlgorithm -DryRun:$DryRun -UseVss:$UseVss -KeepVss:$KeepVss -Compress:$Compress `
            -Encrypt:$Encrypt -Password $Password -ToolsPath $ToolsPath -MaxTotalBytes $MaxTotalBytes `
            -SessionName $SessionName -Quiet:$Quiet

        if ($summary.ArtifactsFailed -gt 0) { exit 3 }
        exit 0
    }
}
