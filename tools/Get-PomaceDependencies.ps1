<#
.SYNOPSIS
    Checks for the optional external tools, and optionally downloads the open-source one.

.DESCRIPTION
    POMACE never redistributes third-party binaries. This helper tells you what is missing,
    where to get it, and what its license allows. Only HollowsHunter is downloaded
    automatically, because it is BSD-2-Clause and redistribution-safe; Sysinternals
    autorunsc requires accepting a license on the operator's behalf and is never fetched.

.EXAMPLE
    .\tools\Get-PomaceDependencies.ps1

.EXAMPLE
    .\tools\Get-PomaceDependencies.ps1 -Download
#>
[CmdletBinding()]
param(
    [string] $Path,
    [switch] $Download,
    [switch] $Force
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($Path)) { $Path = Join-Path $repoRoot 'bin' }
$binPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
if (-not (Test-Path -LiteralPath $binPath)) { $null = New-Item -ItemType Directory -Path $binPath -Force }

$sevenZipCandidates = @(
    (Join-Path $env:ProgramFiles '7-Zip\7z.exe'),
    (Join-Path ${env:ProgramFiles(x86)} '7-Zip\7z.exe')
)

$tools = @(
    [pscustomobject]@{
        Name        = 'hollows_hunter64.exe'
        Purpose     = 'memory injection scan (tool.hollows-hunter)'
        License     = 'BSD-2-Clause (redistribution-safe)'
        Source      = 'https://github.com/hasherezade/hollows_hunter/releases'
        AutoDownload = $true
        Found       = Test-Path -LiteralPath (Join-Path $binPath 'hollows_hunter64.exe')
    },
    [pscustomobject]@{
        Name        = 'autorunsc64.exe'
        Purpose     = 'autostart CSV export (tool.autoruns)'
        License     = 'Proprietary freeware - do NOT redistribute'
        Source      = 'https://learn.microsoft.com/sysinternals/downloads/autoruns'
        AutoDownload = $false
        Found       = Test-Path -LiteralPath (Join-Path $binPath 'autorunsc64.exe')
    }
)

$sevenZipFound = $false
foreach ($candidate in $sevenZipCandidates) {
    if ($candidate -and (Test-Path -LiteralPath $candidate)) { $sevenZipFound = $true; break }
}
if (-not $sevenZipFound) { $sevenZipFound = $null -ne (Get-Command '7z.exe' -ErrorAction SilentlyContinue) }

Write-Host ''
Write-Host ('POMACE dependency check  ({0})' -f $binPath) -ForegroundColor Cyan
Write-Host ('-' * 78)

foreach ($tool in $tools) {
    $status = if ($tool.Found) { 'present' } else { 'MISSING' }
    $color = if ($tool.Found) { 'Green' } else { 'Yellow' }
    Write-Host ('  {0,-24} {1,-9} {2}' -f $tool.Name, $status, $tool.Purpose) -ForegroundColor $color
    if (-not $tool.Found) {
        Write-Host ('    license : {0}' -f $tool.License) -ForegroundColor DarkGray
        Write-Host ('    source  : {0}' -f $tool.Source) -ForegroundColor DarkGray
    }
}

$sevenZipStatus = if ($sevenZipFound) { 'present' } else { 'optional' }
Write-Host ('  {0,-24} {1,-9} {2}' -f '7z.exe', $sevenZipStatus, 'AES-256 archive encryption (-Encrypt)') -ForegroundColor $(if ($sevenZipFound) { 'Green' } else { 'DarkGray' })
if (-not $sevenZipFound) {
    Write-Host '    source  : https://www.7-zip.org/' -ForegroundColor DarkGray
}

Write-Host ''
Write-Host 'Notes:' -ForegroundColor White
Write-Host '  * Missing tools never abort a run; the artifact is recorded as skipped with a reason.' -ForegroundColor Gray
Write-Host '  * Sysinternals autorunsc is free but not open source. Do not commit it to a repo.' -ForegroundColor Gray
Write-Host '  * After placing a binary, record its SHA-256 in your case notes:' -ForegroundColor Gray
Write-Host '      Get-FileHash .\bin\hollows_hunter64.exe -Algorithm SHA256' -ForegroundColor DarkGray

if (-not $Download) {
    Write-Host ''
    Write-Host 'Run with -Download to fetch HollowsHunter automatically.' -ForegroundColor Gray
    exit 0
}

# --- HollowsHunter download -------------------------------------------------
$target = Join-Path $binPath 'hollows_hunter64.exe'
if ((Test-Path -LiteralPath $target) -and -not $Force) {
    Write-Host ''
    Write-Host 'HollowsHunter already present; use -Force to replace it.' -ForegroundColor Gray
    exit 0
}

Write-Host ''
Write-Host 'Fetching the latest HollowsHunter release...' -ForegroundColor Cyan
try {
    $api = 'https://api.github.com/repos/hasherezade/hollows_hunter/releases/latest'
    $headers = @{ 'User-Agent' = 'POMACE-dependency-helper' }
    $release = Invoke-RestMethod -Uri $api -Headers $headers -UseBasicParsing -ErrorAction Stop
    $asset = @($release.assets) | Where-Object { $_.name -match 'hollows_hunter.*\.zip$' } | Select-Object -First 1
    if (-not $asset) { throw 'no .zip asset found in the latest release' }

    Write-Host ('  {0}  ({1:N1} MB)' -f $asset.name, ($asset.size / 1MB)) -ForegroundColor Gray
    $tempZip = Join-Path ([System.IO.Path]::GetTempPath()) $asset.name
    $progressPreference = 'SilentlyContinue'
    Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $tempZip -UseBasicParsing -ErrorAction Stop

    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $extractDir = Join-Path ([System.IO.Path]::GetTempPath()) ('hh-' + [guid]::NewGuid().ToString('n').Substring(0, 8))
    [System.IO.Compression.ZipFile]::ExtractToDirectory($tempZip, $extractDir)

    $exe = Get-ChildItem -LiteralPath $extractDir -Recurse -File -Filter 'hollows_hunter64.exe' | Select-Object -First 1
    if (-not $exe) { throw 'hollows_hunter64.exe not found inside the archive' }

    Copy-Item -LiteralPath $exe.FullName -Destination $target -Force
    $hash = (Get-FileHash -LiteralPath $target -Algorithm SHA256).Hash

    Remove-Item -LiteralPath $tempZip -Force -ErrorAction SilentlyContinue
    Remove-Item -LiteralPath $extractDir -Recurse -Force -ErrorAction SilentlyContinue

    Write-Host ('  installed: {0}' -f $target) -ForegroundColor Green
    Write-Host ('  sha256   : {0}' -f $hash) -ForegroundColor Green
    Write-Host '  Record that digest in your case notes.' -ForegroundColor Gray
} catch {
    Write-Host ('  download failed: {0}' -f $_.Exception.Message) -ForegroundColor Red
    Write-Host '  Download it manually from https://github.com/hasherezade/hollows_hunter/releases' -ForegroundColor Yellow
    exit 1
}

exit 0
