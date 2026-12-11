#Requires -Version 5.1
<#
.SYNOPSIS
    POMACE test runner.
.DESCRIPTION
    A dependency-free harness so the suite runs on a stock Windows PowerShell 5.1 host
    with no Pester installation, which matters because acquisition machines are usually
    locked down. Every test prints one line; the process exit code is non-zero if any
    assertion failed.

.EXAMPLE
    powershell -ExecutionPolicy Bypass -File .\tests\Run-Tests.ps1

.EXAMPLE
    .\tests\Run-Tests.ps1 -File Ntfs -SkipIntegration

.EXAMPLE
    .\tests\Run-Tests.ps1 -Filter '*runlist*'
#>
[CmdletBinding()]
param(
    [string] $Filter = '*',
    [string] $File = '*',
    [switch] $SkipIntegration,
    [switch] $ShowStack
)

$ErrorActionPreference = 'Stop'

$script:Passed = 0
$script:Failed = 0
$script:Skipped = 0
$script:Failures = New-Object System.Collections.ArrayList
$script:CurrentTest = $null

function Write-TestHeader {
    param([string] $Text)
    Write-Host ''
    Write-Host $Text -ForegroundColor Cyan
    Write-Host ('-' * $Text.Length) -ForegroundColor DarkCyan
}

function Test-Case {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Name,
        [Parameter(Mandatory = $true)][scriptblock] $Body
    )

    if ($Name -notlike $script:Filter) { $script:Skipped++; return }

    $script:CurrentTest = $Name
    try {
        $result = & $Body
        if ($result -is [string] -and $result -eq 'skip') {
            $script:Skipped++
            Write-Host ('  SKIP  {0}' -f $Name) -ForegroundColor DarkYellow
            return
        }
        $script:Passed++
        Write-Host ('  PASS  {0}' -f $Name) -ForegroundColor Green
    } catch {
        $script:Failed++
        $message = $_.Exception.Message
        [void]$script:Failures.Add([pscustomobject]@{ Name = $Name; Message = $message; Stack = $_.ScriptStackTrace })
        Write-Host ('  FAIL  {0}' -f $Name) -ForegroundColor Red
        Write-Host ('        {0}' -f $message) -ForegroundColor Red
        if ($script:ShowStack) { Write-Host $_.ScriptStackTrace -ForegroundColor DarkRed }
    } finally {
        $script:CurrentTest = $null
    }
}

function Assert-True {
    param([Parameter(Mandatory = $true)][bool] $Condition, [string] $Message = 'expected condition to be true')
    if (-not $Condition) { throw $Message }
}

function Assert-False {
    param([Parameter(Mandatory = $true)][bool] $Condition, [string] $Message = 'expected condition to be false')
    if ($Condition) { throw $Message }
}

function Assert-Equal {
    param([AllowNull()]$Expected, [AllowNull()]$Actual, [string] $Message = '')
    if ($Expected -ne $Actual) {
        $prefix = if ($Message) { "$Message : " } else { '' }
        throw ('{0}expected [{1}] but got [{2}]' -f $prefix, $Expected, $Actual)
    }
}

function Assert-Null {
    param([AllowNull()]$Value, [string] $Message = 'expected null')
    if ($null -ne $Value) { throw ('{0} (got [{1}])' -f $Message, $Value) }
}

function Assert-NotNull {
    param([AllowNull()]$Value, [string] $Message = 'expected a value')
    if ($null -eq $Value) { throw $Message }
}

function Assert-Throws {
    param([Parameter(Mandatory = $true)][scriptblock] $Body, [string] $Message = 'expected the script block to throw')
    $threw = $false
    try { & $Body } catch { $threw = $true }
    if (-not $threw) { throw $Message }
}

function New-TestDirectory {
    param([string] $Label = 'pomace-test')
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ('{0}-{1}' -f $Label, [guid]::NewGuid().ToString('n').Substring(0, 8))
    $null = New-Item -ItemType Directory -Path $path -Force
    return $path
}

function Remove-TestDirectory {
    param([string] $Path)
    if (-not $Path) { return }
    try { Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction SilentlyContinue } catch { }
}

# ---------------------------------------------------------------------------
# Module under test
# ---------------------------------------------------------------------------

$repoRoot = Split-Path -Parent $PSScriptRoot
$manifest = Join-Path $repoRoot 'src\Pomace\Pomace.psd1'
if (-not (Test-Path -LiteralPath $manifest)) { throw "Module manifest not found: $manifest" }

Write-TestHeader ('POMACE test suite  (module: {0})' -f $manifest)
Import-Module $manifest -Force

function Test-TestFileSelected {
    <#
    .SYNOPSIS
        True when a -File pattern selects this test file.
    .DESCRIPTION
        The file 'Ntfs.Tests.ps1' has BaseName 'Ntfs.Tests', so '-File Ntfs' must match the
        name, the base name, or the base name with the '.Tests' suffix stripped.
    #>
    param(
        [Parameter(Mandatory = $true)][System.IO.FileInfo] $Candidate,
        [Parameter(Mandatory = $true)][string] $Pattern
    )

    if ($Candidate.Name -like $Pattern) { return $true }
    if ($Candidate.BaseName -like $Pattern) { return $true }
    if ($Candidate.BaseName -like ($Pattern + '.*')) { return $true }
    return $false
}

$script:ShowStack = [bool]$ShowStack

$testFiles = New-Object System.Collections.ArrayList
foreach ($testFile in (Get-ChildItem -Path (Join-Path $PSScriptRoot 'Unit') -Filter '*.Tests.ps1' -ErrorAction SilentlyContinue | Sort-Object Name)) {
    if (Test-TestFileSelected -Candidate $testFile -Pattern $File) { [void]$testFiles.Add($testFile) }
}
if (-not $SkipIntegration) {
    foreach ($testFile in (Get-ChildItem -Path (Join-Path $PSScriptRoot 'Integration') -Filter '*.Tests.ps1' -ErrorAction SilentlyContinue | Sort-Object Name)) {
        if (Test-TestFileSelected -Candidate $testFile -Pattern $File) { [void]$testFiles.Add($testFile) }
    }
}

if ($testFiles.Count -eq 0) { throw 'No test files found' }

$started = Get-Date
foreach ($testPath in $testFiles) {
    Write-TestHeader $testPath.BaseName
    . $testPath.FullName
}
$elapsed = (Get-Date) - $started

Write-Host ''
Write-Host ('=' * 60) -ForegroundColor Cyan
Write-Host ('  Passed {0}   Failed {1}   Skipped {2}   {3:N1}s' -f $script:Passed, $script:Failed, $script:Skipped, $elapsed.TotalSeconds) -ForegroundColor $(if ($script:Failed -gt 0) { 'Red' } else { 'Green' })

if ($script:Failed -gt 0) {
    Write-Host ''
    Write-Host '  Failures:' -ForegroundColor Red
    foreach ($failure in $script:Failures) {
        Write-Host ('   - {0}: {1}' -f $failure.Name, $failure.Message) -ForegroundColor Red
    }
    exit 1
}

Write-Host '  All tests passed.' -ForegroundColor Green
exit 0
