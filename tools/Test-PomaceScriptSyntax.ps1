<#
.SYNOPSIS
    Syntax-checks every PowerShell file in the repository.

.DESCRIPTION
    A cheap gate that catches unbalanced braces and typos before anything runs. Used by CI
    and useful locally before a commit.

.EXAMPLE
    .\tools\Test-PomaceScriptSyntax.ps1
#>
[CmdletBinding()]
param(
    [string[]] $Path
)

$ErrorActionPreference = 'Stop'

$repoRoot = Split-Path -Parent $PSScriptRoot
if (-not $Path -or $Path.Count -eq 0) { $Path = @($repoRoot) }

$files = New-Object System.Collections.ArrayList
$scriptExtensions = @('.ps1', '.psm1', '.psd1')

foreach ($root in $Path) {
    $resolved = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($root)
    if (Test-Path -LiteralPath $resolved -PathType Leaf) {
        $single = Get-Item -LiteralPath $resolved
        if ($single.Extension -in $scriptExtensions) { [void]$files.Add($single) }
        continue
    }

    # -Include on Get-ChildItem is unreliable when combined with -LiteralPath, so the
    # extension filter is applied explicitly. Without it this tool happily "parses"
    # .json, .md and even .docx files and reports hundreds of bogus errors.
    foreach ($candidate in (Get-ChildItem -LiteralPath $resolved -Recurse -File -ErrorAction SilentlyContinue)) {
        if ($candidate.Extension -notin $scriptExtensions) { continue }
        if ($candidate.FullName -match '\\ex\\|\\bin\\|\\.git\\|\\dist\\|\\node_modules\\') { continue }
        [void]$files.Add($candidate)
    }
}

if ($files.Count -eq 0) { Write-Host 'No PowerShell files found.' -ForegroundColor Yellow; exit 0 }

$failureCount = 0
foreach ($file in $files) {
    $tokens = $null
    $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($file.FullName, [ref]$tokens, [ref]$errors)
    if ($errors -and $errors.Count -gt 0) {
        $failureCount++
        Write-Host ('FAIL  {0}' -f $file.FullName) -ForegroundColor Red
        foreach ($parseError in $errors) {
            Write-Host ('      line {0}: {1}' -f $parseError.Extent.StartLineNumber, $parseError.Message) -ForegroundColor Red
        }
    }
}

Write-Host ''
if ($failureCount -gt 0) {
    Write-Host ('{0} of {1} file(s) failed to parse.' -f $failureCount, $files.Count) -ForegroundColor Red
    exit 1
}

Write-Host ('All {0} PowerShell file(s) parsed cleanly.' -f $files.Count) -ForegroundColor Green
exit 0
