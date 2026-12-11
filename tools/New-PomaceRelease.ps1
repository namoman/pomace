<#
.SYNOPSIS
    Builds a distributable release archive.

.DESCRIPTION
    Produces dist/pomace-<version>.zip containing only source, tests, tools and docs.
    Never includes ex/, bin/ binaries, .git, or any acquired session.

    The archive is written entry by entry (Zip64) and gets a .sha256 sidecar.

.EXAMPLE
    .\tools\New-PomaceRelease.ps1 -Version 0.1.0

.EXAMPLE
    .\tools\New-PomaceRelease.ps1 -Version 0.1.1 -SkipTests
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^\d+\.\d+\.\d+$')]
    [string] $Version,

    [string] $OutputDirectory,

    [switch] $SkipTests,

    [switch] $Force
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
if ([string]::IsNullOrWhiteSpace($OutputDirectory)) { $OutputDirectory = Join-Path $repoRoot 'dist' }
$outputPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
if (-not (Test-Path -LiteralPath $outputPath)) { $null = New-Item -ItemType Directory -Path $outputPath -Force }

$entry = Join-Path $repoRoot 'src\pomace.ps1'
$archivePath = Join-Path $outputPath ('pomace-{0}.zip' -f $Version)

if ((Test-Path -LiteralPath $archivePath) -and -not $Force) {
    throw "Archive already exists: $archivePath (use -Force to overwrite)"
}

# --- version consistency ----------------------------------------------------
Write-Host 'Checking version consistency...' -ForegroundColor Cyan
$moduleManifestPath = Join-Path $repoRoot 'src\Pomace\Pomace.psd1'
$commonPath = Join-Path $repoRoot 'src\Pomace\Core\Common.ps1'

$manifestVersion = (Import-PowerShellDataFile -LiteralPath $moduleManifestPath).ModuleVersion
$commonText = Get-Content -LiteralPath $commonPath -Raw
$commonMatch = [regex]::Match($commonText, "PomaceVersion\s*=\s*'([^']+)'")
$commonVersion = if ($commonMatch.Success) { $commonMatch.Groups[1].Value } else { '' }

if ($manifestVersion -ne $Version) { throw "Pomace.psd1 ModuleVersion is $manifestVersion but -Version is $Version" }
if ($commonVersion -ne $Version) { throw "Common.ps1 PomaceVersion is $commonVersion but -Version is $Version" }
Write-Host ('  versions agree: {0}' -f $Version) -ForegroundColor Green

# --- syntax ---------------------------------------------------------------
Write-Host ''
Write-Host 'Syntax check...' -ForegroundColor Cyan
& (Join-Path $PSScriptRoot 'Test-PomaceScriptSyntax.ps1')
if ($LASTEXITCODE -ne 0) { throw 'Syntax check failed' }

# --- catalog --------------------------------------------------------------
Write-Host ''
Write-Host 'Catalog validation...' -ForegroundColor Cyan
& $entry -Action validate
if ($LASTEXITCODE -ne 0) { throw 'Catalog validation failed' }

# --- tests ----------------------------------------------------------------
if (-not $SkipTests) {
    Write-Host ''
    Write-Host 'Test suite...' -ForegroundColor Cyan
    & (Join-Path $repoRoot 'tests\Run-Tests.ps1')
    if ($LASTEXITCODE -ne 0) { throw 'Test suite failed' }
} else {
    Write-Host ''
    Write-Host 'Test suite skipped (-SkipTests).' -ForegroundColor Yellow
}

# --- stage ----------------------------------------------------------------
Write-Host ''
Write-Host 'Collecting files...' -ForegroundColor Cyan

$includePatterns = @(
    'src\**',
    'tests\**',
    'tools\**',
    'manual\*.md',
    'README.md',
    'README.en.md',
    'LICENSE',
    'NOTICE',
    'CHANGELOG.md',
    'CONTRIBUTING.md',
    'SECURITY.md',
    'CODE_OF_CONDUCT.md',
    '.editorconfig',
    '.gitignore',
    'bin\README.md',
    'bin\7z.exe',
    'bin\7z.dll',
    'bin\licenses\7-Zip-License.txt'
)

$files = New-Object System.Collections.ArrayList
foreach ($pattern in $includePatterns) {
    $full = Join-Path $repoRoot $pattern

    # 'dir\**' means the whole subtree.
    if ($pattern.EndsWith('\**')) {
        $parent = Split-Path -Parent $full
        if (Test-Path -LiteralPath $parent) {
            foreach ($file in (Get-ChildItem -LiteralPath $parent -Recurse -File -ErrorAction SilentlyContinue)) {
                [void]$files.Add($file)
            }
        }
        continue
    }

    # 'dir\*.md' must be expanded by the provider: -LiteralPath treats '*.md' as a
    # literal file name and silently matches nothing.
    if ($pattern -match '[\*\?]') {
        foreach ($file in (Get-ChildItem -Path $full -File -ErrorAction SilentlyContinue)) {
            [void]$files.Add($file)
        }
        continue
    }

    if (Test-Path -LiteralPath $full -PathType Leaf) {
        [void]$files.Add((Get-Item -LiteralPath $full))
    }
}

# Never ship binaries or acquired data, except the bundled 7-Zip (LGPL) files.
$allowedBundled = @('\\bin\\README\.md$', '\\bin\\7z\.exe$', '\\bin\\7z\.dll$', '\\bin\\licenses\\7-Zip-License\.txt$')
$forbidden = @('\.exe$', '\.dll$', '\.sys$', '\.zip$', '\.7z$')
$staged = New-Object System.Collections.ArrayList
foreach ($file in $files) {
    $isAllowed = $false
    foreach ($allow in $allowedBundled) { if ($file.FullName -match $allow) { $isAllowed = $true; break } }
    if ($isAllowed) {
        [void]$staged.Add($file)
        continue
    }
    if ($file.FullName -match '\\ex\\|\\bin\\|\\dist\\|\\.git\\|\\node_modules\\') { continue }
    $skip = $false
    foreach ($pattern in $forbidden) { if ($file.Name -match $pattern) { $skip = $true; break } }
    if ($skip) { continue }
    [void]$staged.Add($file)
}

Write-Host ('  {0} file(s)' -f $staged.Count) -ForegroundColor Gray

# --- archive --------------------------------------------------------------
Add-Type -AssemblyName System.IO.Compression | Out-Null
Add-Type -AssemblyName System.IO.Compression.FileSystem | Out-Null

if (Test-Path -LiteralPath $archivePath) { Remove-Item -LiteralPath $archivePath -Force }
$zip = [System.IO.Compression.ZipFile]::Open($archivePath, [System.IO.Compression.ZipArchiveMode]::Create)
try {
    foreach ($file in $staged) {
        $relative = 'pomace-' + $Version + '/' + $file.FullName.Substring($repoRoot.Length).TrimStart('\').Replace('\', '/')
        [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile(
            $zip, $file.FullName, $relative, [System.IO.Compression.CompressionLevel]::Optimal)
    }
} finally {
    $zip.Dispose()
}

$hash = (Get-FileHash -LiteralPath $archivePath -Algorithm SHA256).Hash
$sidecar = $archivePath + '.sha256'
[System.IO.File]::WriteAllText($sidecar, ('{0}  {1}' -f $hash, [System.IO.Path]::GetFileName($archivePath)) + "`r`n", (New-Object System.Text.UTF8Encoding($false)))

$archiveInfo = Get-Item -LiteralPath $archivePath
Write-Host ''
Write-Host ('Release built: {0}' -f $archivePath) -ForegroundColor Green
Write-Host ('  entries : {0}' -f $staged.Count) -ForegroundColor Gray
Write-Host ('  size    : {0:N2} MB' -f ($archiveInfo.Length / 1MB)) -ForegroundColor Gray
Write-Host ('  sha256  : {0}' -f $hash) -ForegroundColor Gray
Write-Host ('  sidecar : {0}' -f $sidecar) -ForegroundColor Gray
Write-Host ''
Write-Host 'Next: tag the commit and attach both files to the GitHub release.' -ForegroundColor Gray
exit 0
