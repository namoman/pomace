#Requires -Version 5.1
# Security-relevant behaviour: the catalog is data and must not be able to steer the
# collector outside its own output folder, and secrets must not travel on the command line.

Test-Case 'catalog validation rejects a traversal in an output folder' {
    $catalog = Get-PomaceCatalog
    $artifact = $catalog.artifacts | Where-Object { $_.id -eq 'prefetch' } | Select-Object -First 1
    Assert-NotNull $artifact 'fixture artifact prefetch is missing'

    $clone = $artifact.PSObject.Copy()
    $clone.file = $artifact.file.PSObject.Copy()
    $clone.file.paths = @('..\..\Windows\System32\config\SYSTEM')

    $problems = @(Test-PomaceCatalog -Catalog @{ schemaVersion = '1.0'; artifacts = @($clone) })
    Assert-True ($problems.Count -gt 0) 'a traversing path template must be rejected'
    Assert-True (($problems -join ' ') -match 'prefetch') 'the problem must name the artifact'
}

Test-Case 'catalog validation rejects a traversal in a command output folder' {
    $catalog = Get-PomaceCatalog
    $artifact = $catalog.artifacts | Where-Object { $_.id -eq 'cmd.systeminfo' } | Select-Object -First 1
    Assert-NotNull $artifact 'fixture artifact cmd.systeminfo is missing'

    $clone = $artifact.PSObject.Copy()
    $clone.command = $artifact.command.PSObject.Copy()
    $clone.command.output = '..\..\..\Windows'

    $problems = @(Test-PomaceCatalog -Catalog @{ schemaVersion = '1.0'; artifacts = @($clone) })
    Assert-True ($problems.Count -gt 0) 'a traversing command output must be rejected'
}

Test-Case 'catalog validation rejects an absolute output path' {
    $catalog = Get-PomaceCatalog
    $artifact = $catalog.artifacts | Where-Object { $_.id -eq 'prefetch' } | Select-Object -First 1

    $clone = $artifact.PSObject.Copy()
    $clone.file = $artifact.file.PSObject.Copy()
    $clone.file.paths = @('C:\Windows\System32\config\SYSTEM')

    $problems = @(Test-PomaceCatalog -Catalog @{ schemaVersion = '1.0'; artifacts = @($clone) })
    Assert-True ($problems.Count -gt 0) 'an absolute path template must be rejected'
}

Test-Case 'the shipped catalog contains no traversing path' {
    $problems = @(Test-PomaceCatalog -Catalog (Get-PomaceCatalog))
    Assert-Equal 0 $problems.Count ($problems -join '; ')
}

Test-Case 'password helper prefers the environment variable over a prompt' {
    # A -Password argument shows up in the process table and in PSReadLine history, which
    # this collector itself captures as evidence.
    $module = Get-Module Pomace
    $previous = $env:POMACE_ARCHIVE_PASSWORD
    try {
        $env:POMACE_ARCHIVE_PASSWORD = 'env-secret-probe'
        $value = & $module { Read-PomacePassword -Quiet }
        Assert-Equal 'env-secret-probe' $value
    } finally {
        if ($null -eq $previous) { Remove-Item Env:\POMACE_ARCHIVE_PASSWORD -ErrorAction SilentlyContinue }
        else { $env:POMACE_ARCHIVE_PASSWORD = $previous }
    }
}

Test-Case 'password helper returns null instead of prompting when quiet' {
    $module = Get-Module Pomace
    $previous = $env:POMACE_ARCHIVE_PASSWORD
    try {
        Remove-Item Env:\POMACE_ARCHIVE_PASSWORD -ErrorAction SilentlyContinue
        $value = & $module { Read-PomacePassword -Quiet }
        Assert-Null $value
    } finally {
        if ($null -ne $previous) { $env:POMACE_ARCHIVE_PASSWORD = $previous }
    }
}
