#Requires -Version 5.1
# End-to-end collection against the live host, using only unprivileged artifacts so the
# suite can run on a developer machine. This is the test that proves the engine, the
# manifest, the CIDER-compatible layout and the verifier all agree with each other.

$integrationRoot = New-TestDirectory -Label 'pomace-integration'

try {
    Test-Case 'dry run reports artifacts without writing anything' {
        $output = Join-Path $integrationRoot 'dry'
        $summary = Invoke-PomaceCollection -OutputPath $output -Profile 'full' -Include @('etc-hosts') -DryRun -Quiet
        Assert-True $summary.DryRun 'summary must be flagged as a dry run'
        Assert-True ($summary.ArtifactsRun -ge 1) 'expected at least one artifact to be evaluated'

        $sessionRoot = $summary.SessionRoot
        Assert-True (Test-Path -LiteralPath $sessionRoot) 'the session folder is still created so the log has a home'

        $nonVolatile = Join-Path $sessionRoot 'NonVolatile'
        if (Test-Path -LiteralPath $nonVolatile) {
            $files = @(Get-ChildItem -LiteralPath $nonVolatile -Recurse -File -ErrorAction SilentlyContinue)
            Assert-Equal 0 $files.Count 'a dry run must not copy files'
        }
        Assert-True (Test-Path -LiteralPath (Join-Path $sessionRoot 'manifest\collection.json')) 'dry run must still write a manifest'
    }

    Test-Case 'a real minimal collection produces a verifiable session' {
        $output = Join-Path $integrationRoot 'real'
        $summary = Invoke-PomaceCollection -OutputPath $output -Profile 'full' -Include @('etc-hosts', 'cmd.arp-cache') -Quiet

        Assert-False $summary.DryRun 'not a dry run'
        Assert-True ($summary.FilesCollected -ge 2) ('expected at least two files, got ' + $summary.FilesCollected)
        Assert-True ($summary.ArtifactsFailed -eq 0) ('unexpected artifact failures: ' + $summary.ArtifactsFailed)

        $sessionRoot = $summary.SessionRoot
        Assert-True (Test-Path -LiteralPath (Join-Path $sessionRoot 'manifest\files.csv')) 'manifest/files.csv missing'
        Assert-True (Test-Path -LiteralPath (Join-Path $sessionRoot 'logs\collection.log')) 'logs/collection.log missing'
        Assert-True (Test-Path -LiteralPath (Join-Path $sessionRoot 'cider_log.json')) 'cider_log.json compatibility copy missing'
        Assert-True (Test-Path -LiteralPath (Join-Path $sessionRoot 'manifest\README.txt')) 'manifest/README.txt missing'
    }

    Test-Case 'collected files land in the CIDER layout' {
        $output = Join-Path $integrationRoot 'real'
        $sessions = @(Get-ChildItem -LiteralPath $output -Directory)
        Assert-Equal 1 $sessions.Count
        $sessionRoot = $sessions[0].FullName

        # etc-hosts must be mirrored under NonVolatile\<DRIVE>\ETC\Windows\System32\drivers\etc
        $hosts = @(Get-ChildItem -LiteralPath (Join-Path $sessionRoot 'NonVolatile') -Recurse -File -Filter 'hosts' -ErrorAction SilentlyContinue)
        Assert-True ($hosts.Count -ge 1) 'the hosts file was not mirrored into NonVolatile'

        # arp output must be a .command artifact under Volatile\COMMAND
        $commands = @(Get-ChildItem -LiteralPath (Join-Path $sessionRoot 'Volatile\COMMAND') -File -Filter '*.command' -ErrorAction SilentlyContinue)
        Assert-True ($commands.Count -ge 1) 'no .command artifact was produced'
    }

    Test-Case 'a .command artifact is valid CIDER-shaped JSON' {
        $output = Join-Path $integrationRoot 'real'
        $sessionRoot = (Get-ChildItem -LiteralPath $output -Directory)[0].FullName
        $commandFile = Get-ChildItem -LiteralPath (Join-Path $sessionRoot 'Volatile\COMMAND') -File -Filter '*.command' | Select-Object -First 1
        Assert-NotNull $commandFile 'expected at least one .command file'

        $json = [System.IO.File]::ReadAllText($commandFile.FullName, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        $records = @($json)
        Assert-Equal 1 $records.Count
        Assert-NotNull $records[0].Name
        Assert-NotNull $records[0].Command
        Assert-NotNull $records[0].output
        Assert-True ($null -ne $records[0].Data.cmd_tmp_key) 'Data.cmd_tmp_key must exist even when empty'
        Assert-True ($records[0].'@timestamp' -match '^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}$') 'timestamp format drifted'
    }

    Test-Case 'the verifier accepts a freshly collected session' {
        $output = Join-Path $integrationRoot 'real'
        $sessionRoot = (Get-ChildItem -LiteralPath $output -Directory)[0].FullName

        $result = Test-PomaceCollection -Path $sessionRoot
        Assert-True $result.HasManifest 'manifest was not detected'
        Assert-True ($result.Collected -ge 2) 'expected at least two collected rows'
        Assert-Equal 0 $result.Missing
        Assert-Equal 0 $result.SizeMismatch
        Assert-Equal 0 $result.HashMismatch
        Assert-Equal 0 $result.Orphans
        Assert-True ($result.LogSummary.Lines -gt 0) 'the log should not be empty'
    }

    Test-Case 'the verifier detects a tampered file' {
        $output = Join-Path $integrationRoot 'real'
        $sessionRoot = (Get-ChildItem -LiteralPath $output -Directory)[0].FullName

        $candidate = Get-ChildItem -LiteralPath (Join-Path $sessionRoot 'NonVolatile') -Recurse -File | Select-Object -First 1
        Assert-NotNull $candidate 'need a copied file to tamper with'
        [System.IO.File]::AppendAllText($candidate.FullName, "`r`ntampered")

        $result = Test-PomaceCollection -Path $sessionRoot
        Assert-True (($result.SizeMismatch + $result.HashMismatch) -ge 1) 'tampering was not detected'
    }

    Test-Case 'inventory covers every category present on disk' {
        $output = Join-Path $integrationRoot 'real'
        $sessionRoot = (Get-ChildItem -LiteralPath $output -Directory)[0].FullName
        $inventory = @(Get-PomaceCollectionInventory -Path $sessionRoot)
        Assert-True ($inventory.Count -ge 2) 'expected NonVolatile and Volatile entries'
        $total = 0
        foreach ($row in $inventory) { $total += $row.Files }
        Assert-True ($total -ge 2) 'inventory should count the collected files'
    }

    Test-Case 'collecting into an existing session folder is refused' {
        $output = Join-Path $integrationRoot 'duplicate'
        $null = Invoke-PomaceCollection -OutputPath $output -Profile 'full' -Include @('etc-hosts') -SessionName 'FIXED_000000_000000' -Quiet
        Assert-Throws {
            $null = Invoke-PomaceCollection -OutputPath $output -Profile 'full' -Include @('etc-hosts') -SessionName 'FIXED_000000_000000' -Quiet
        } 'a second run must not overwrite an existing session'
    }
} finally {
    Remove-TestDirectory $integrationRoot
}
