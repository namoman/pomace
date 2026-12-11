#Requires -Version 5.1
# Catalog integrity: the data file must be self-consistent and every profile must select
# something. These tests are the guard rail for pull requests that touch artifacts.json.

Test-Case 'catalog loads and declares a version' {
    $catalog = Get-PomaceCatalog
    Assert-NotNull $catalog
    Assert-Equal '1.0' $catalog.schemaVersion
    Assert-True ($catalog.catalogVersion -match '^\d+\.\d+\.\d+$') 'catalogVersion must be semver'
    Assert-True ($catalog.artifacts.Count -ge 40) 'expected at least 40 artifacts'
}

Test-Case 'catalog passes static validation' {
    $catalog = Get-PomaceCatalog
    $problems = @(Test-PomaceCatalog -Catalog $catalog)
    if ($problems.Count -gt 0) { throw ($problems -join '; ') }
}

Test-Case 'every artifact has a unique id and a category' {
    $catalog = Get-PomaceCatalog
    $ids = @{}
    foreach ($artifact in $catalog.artifacts) {
        Assert-False ([string]::IsNullOrWhiteSpace($artifact.id)) 'artifact id must not be empty'
        Assert-False $ids.ContainsKey($artifact.id) ('duplicate id ' + $artifact.id)
        $ids[$artifact.id] = $true
        Assert-False ([string]::IsNullOrWhiteSpace($artifact.category)) ('missing category for ' + $artifact.id)
        Assert-False ($artifact.category.Contains('\') -or $artifact.category.Contains('/')) ('category must be one segment: ' + $artifact.id)
    }
}

Test-Case 'every profile selects at least one artifact' {
    $catalog = Get-PomaceCatalog
    $problems = @(Test-PomaceProfileCatalog -Catalog $catalog)
    if ($problems.Count -gt 0) { throw ($problems -join '; ') }
}

Test-Case 'profile selection honours include and exclude' {
    $catalog = Get-PomaceCatalog
    $profile = Get-PomaceProfile -Name 'full'

    $only = @(Select-PomaceArtifact -Catalog $catalog -Profile $profile -Include @('prefetch'))
    Assert-Equal 1 $only.Count
    Assert-Equal 'prefetch' $only[0].id

    $without = @(Select-PomaceArtifact -Catalog $catalog -Profile $profile -Exclude @('NTFS'))
    Assert-True ($without.Count -lt @(Select-PomaceArtifact -Catalog $catalog -Profile $profile).Count) 'exclude must remove something'
    Assert-Equal 0 @($without | Where-Object { $_.category -eq 'NTFS' }).Count
}

Test-Case 'volatile profile contains only volatile artifacts' {
    $catalog = Get-PomaceCatalog
    $selected = @(Select-PomaceArtifact -Catalog $catalog -Profile (Get-PomaceProfile -Name 'volatile'))
    Assert-True ($selected.Count -gt 0) 'volatile profile must not be empty'
    foreach ($artifact in $selected) { Assert-True ([bool]$artifact.volatile) ('non-volatile artifact in volatile profile: ' + $artifact.id) }
}

Test-Case 'CIDER parity artifacts are present' {
    $catalog = Get-PomaceCatalog
    $expected = @(
        'ntfs.mft', 'ntfs.logfile', 'registry.system-hives', 'registry.user-hives', 'winevt.logs',
        'prefetch', 'srum', 'amcache', 'setupapi', 'bits', 'thumbnail-cache', 'lnk', 'mru',
        'jumplist', 'browser.chromium', 'powershell.history', 'notifications', 'timeline',
        'startup-info', 'wer', 'scheduled-task-files', 'wmirepository', 'etc-hosts',
        'antivirus', 'recyclebin', 'cmd.systeminfo', 'cmd.sc-query', 'tasks.schtasks',
        'autoruns.services', 'autoruns.runkeys', 'firewall.policy', 'wmi.inventory',
        'tool.hollows-hunter'
    )
    $ids = @($catalog.artifacts | ForEach-Object { $_.id })
    foreach ($id in $expected) { Assert-True ($ids -contains $id) ('missing artifact: ' + $id) }
}

Test-Case 'artifacts that CIDER also collects are marked inCider' {
    $catalog = Get-PomaceCatalog
    $ciderOwned = @($catalog.artifacts | Where-Object { $_.cider -and $_.cider.inCider })
    Assert-True ($ciderOwned.Count -ge 30) 'expected most artifacts to declare CIDER parity'
    foreach ($artifact in $ciderOwned) {
        Assert-True ($artifact.cider.parity -in @('exact', 'renamed', 'extension')) ('unexpected parity value on ' + $artifact.id)
    }
}

Test-Case 'Win32_Product is never queried' {
    # Querying Win32_Product makes Windows Installer re-evaluate every installed package,
    # which is slow and has side effects. Check the executable definitions, not the prose:
    # the catalog is allowed to *mention* the class in a description.
    $catalog = Get-PomaceCatalog
    foreach ($artifact in $catalog.artifacts) {
        if ($artifact.wmi -and $artifact.wmi.queries) {
            foreach ($query in $artifact.wmi.queries) {
                Assert-False ([string]$query.wql -match 'Win32_Product') ('WQL must not query Win32_Product: ' + $query.name)
            }
        }
        if ($artifact.command -and $artifact.command.args) {
            $joined = (@($artifact.command.exe) + @($artifact.command.args)) -join ' '
            Assert-False ($joined -match 'Win32_Product') ('command must not use Win32_Product: ' + $artifact.id)
        }
    }
}

Test-Case 'unknown profile raises a helpful error' {
    Assert-Throws { Get-PomaceProfile -Name 'does-not-exist' } 'expected an error for an unknown profile'
}
