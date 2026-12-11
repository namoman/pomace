#Requires -Version 5.1
# Storage primitives: hashing, copy with timestamp preservation, archive packaging and
# the manifest CSV.

$root = New-TestDirectory -Label 'pomace-storage'

try {
    Test-Case 'SHA-256 of a known string is correct' {
        $file = Join-Path $root 'abc.txt'
        [System.IO.File]::WriteAllBytes($file, [System.Text.Encoding]::ASCII.GetBytes('abc'))
        $hash = Get-PomaceFileHash -Path $file -Algorithm 'SHA256'
        Assert-Equal 'ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad' $hash.Hash
        Assert-Equal 3 $hash.Bytes
        Assert-Equal 'SHA256' $hash.Algorithm
    }

    Test-Case 'MD5 matches the documented digest of the empty file' {
        $file = Join-Path $root 'empty.bin'
        [System.IO.File]::WriteAllBytes($file, (New-Object byte[] 0))
        $hash = Get-PomaceFileHash -Path $file -Algorithm 'MD5'
        Assert-Equal 'd41d8cd98f00b204e9800998ecf8427e' $hash.Hash
    }

    Test-Case 'copy computes the same digest as a standalone hash' {
        $source = Join-Path $root 'source.bin'
        [System.IO.File]::WriteAllBytes($source, [byte[]](1..250))
        $destination = Join-Path $root 'copy.bin'
        $outcome = Copy-PomaceFileHashed -SourcePath $source -DestinationPath $destination -Algorithm 'SHA256' -PreserveTimestamps
        Assert-Equal 'collected' $outcome.Status
        Assert-Equal 250 $outcome.Bytes
        $standalone = Get-PomaceFileHash -Path $destination -Algorithm 'SHA256'
        Assert-Equal $standalone.Hash $outcome.Hash
    }

    Test-Case 'copy preserves timestamps' {
        $source = Join-Path $root 'ts-source.txt'
        [System.IO.File]::WriteAllText($source, 'x')
        $stamp = [datetime]::new(2020, 1, 2, 3, 4, 5, [System.DateTimeKind]::Utc)
        [System.IO.File]::SetLastWriteTimeUtc($source, $stamp)
        $destination = Join-Path $root 'ts-copy.txt'
        $null = Copy-PomaceFileHashed -SourcePath $source -DestinationPath $destination -PreserveTimestamps
        $actual = [System.IO.File]::GetLastWriteTimeUtc($destination)
        Assert-True ([Math]::Abs(($actual - $stamp).TotalSeconds) -lt 2) ('timestamp drift too large: ' + $actual)
    }

    Test-Case 'copy creates missing parent directories' {
        $source = Join-Path $root 'deep-source.txt'
        [System.IO.File]::WriteAllText($source, 'x')
        $destination = Join-Path $root 'a\b\c\deep.txt'
        $outcome = Copy-PomaceFileHashed -SourcePath $source -DestinationPath $destination
        Assert-Equal 'collected' $outcome.Status
        Assert-True (Test-Path -LiteralPath $destination) 'destination was not created'
    }

    Test-Case 'copy skips a file larger than maxBytes' {
        $source = Join-Path $root 'big.bin'
        [System.IO.File]::WriteAllBytes($source, (New-Object byte[] 4096))
        $destination = Join-Path $root 'big-copy.bin'
        $outcome = Copy-PomaceFileHashed -SourcePath $source -DestinationPath $destination -MaxBytes 1024
        Assert-Equal 'skipped' $outcome.Status
        Assert-False (Test-Path -LiteralPath $destination) 'a skipped file must not be written'
    }

    Test-Case 'copy of a missing source fails without leaving a file' {
        $destination = Join-Path $root 'never.bin'
        $outcome = Copy-PomaceFileHashed -SourcePath (Join-Path $root 'nope.bin') -DestinationPath $destination
        Assert-Equal 'failed' $outcome.Status
        Assert-False (Test-Path -LiteralPath $destination) 'a failed copy must not leave a partial file'
    }

    Test-Case 'copy preserves a file that has a share-write lock' {
        # Simulates a live hive: another handle holds it open with write sharing.
        $source = Join-Path $root 'locked.dat'
        [System.IO.File]::WriteAllText($source, 'hive-bytes')
        $holder = [System.IO.File]::Open($source, 'Open', 'Read', 'ReadWrite')
        try {
            $destination = Join-Path $root 'locked-copy.dat'
            $outcome = Copy-PomaceFileHashed -SourcePath $source -DestinationPath $destination
            Assert-Equal 'collected' $outcome.Status
            Assert-Equal 'hive-bytes' ([System.IO.File]::ReadAllText($destination))
        } finally {
            $holder.Dispose()
        }
    }

    Test-Case 'JSON is written as UTF-8 without a BOM' {
        $path = Join-Path $root 'json\test.json'
        Save-PomaceJsonFile -Path $path -InputObject @{ name = '한글'; count = 3 } | Out-Null
        $bytes = [System.IO.File]::ReadAllBytes($path)
        Assert-False ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) 'a BOM must not be written'
        $roundTrip = [System.IO.File]::ReadAllText($path, [System.Text.Encoding]::UTF8) | ConvertFrom-Json
        Assert-Equal '한글' $roundTrip.name
        Assert-Equal 3 $roundTrip.count
    }

    Test-Case 'archive round-trips a directory tree' {
        $tree = Join-Path $root 'tree'
        $null = New-Item -ItemType Directory -Path (Join-Path $tree 'sub') -Force
        [System.IO.File]::WriteAllText((Join-Path $tree 'a.txt'), 'alpha')
        [System.IO.File]::WriteAllText((Join-Path $tree 'sub\b.txt'), 'beta')

        $archivePath = Join-Path $root 'out.zip'
        $result = New-PomaceArchive -SourceDirectory $tree -ArchivePath $archivePath
        Assert-Equal 2 $result.EntryCount
        Assert-True (Test-Path -LiteralPath $archivePath) 'archive was not created'

        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::OpenRead($archivePath)
        try {
            $names = @($zip.Entries | ForEach-Object { $_.FullName } | Sort-Object)
            Assert-Equal 'a.txt' $names[0]
            Assert-Equal 'sub/b.txt' $names[1]
        } finally {
            $zip.Dispose()
        }
    }

    Test-Case 'archive digest sidecar is written' {
        $tree = Join-Path $root 'tree2'
        $null = New-Item -ItemType Directory -Path $tree -Force
        [System.IO.File]::WriteAllText((Join-Path $tree 'x.txt'), 'x')
        $archivePath = Join-Path $root 'digest.zip'
        $null = New-PomaceArchive -SourceDirectory $tree -ArchivePath $archivePath
        $digest = Get-PomaceArchiveDigest -ArchivePath $archivePath
        Assert-True ($digest.Hash -match '^[0-9a-f]{64}$') 'expected a SHA-256 hex digest'
        Assert-True (Test-Path -LiteralPath $digest.Sidecar) 'sidecar file was not written'
    }

    Test-Case 'session name follows the CIDER <HOST>_<yymmdd>_<hhmmss> shape' {
        $name = Get-PomaceSessionName -HostName 'WORKSTATION01' -DateTime ([datetime]::new(2026, 1, 1, 12, 0, 0))
        Assert-Equal 'WORKSTATION01_260101_120000' $name
    }

    Test-Case 'session name sanitises an unusable host name' {
        $name = Get-PomaceSessionName -HostName 'bad host/name' -DateTime ([datetime]::new(2026, 1, 2, 3, 4, 5))
        Assert-Equal 'bad_host_name_260102_030405' $name
    }

    Test-Case 'manifest CSV quotes values that contain commas and quotes' {
        # Manifest helpers are internal; run them inside the module scope.
        $module = Get-Module Pomace
        $manifestDir = Join-Path $root 'manifest'
        & $module {
            param($directory)
            $null = New-PomaceRunState -OutputRoot $directory -SessionName 'TEST_000000_000000' -HashAlgorithm 'SHA256'
            $null = Initialize-PomaceManifest -ManifestDirectory $directory
            $null = Add-PomaceFileEntry -ArtifactId 'test.artifact' -Status 'collected' -SourcePath 'C:\a,b"c.txt' `
                -RelativePath 'a,b"c.txt' -LocalPath 'NonVolatile/C/ETC/a,b"c.txt' -Bytes 12 -Hash ('a' * 64) -Note 'has,comma and "quote"'
            Close-PomaceManifest
        } $manifestDir

        $csvPath = Join-Path $manifestDir 'files.csv'
        Assert-True (Test-Path -LiteralPath $csvPath) 'files.csv was not created'
        $rows = @(Import-Csv -LiteralPath $csvPath -Encoding UTF8)
        Assert-Equal 1 $rows.Count
        Assert-Equal 'C:\a,b"c.txt' $rows[0].source_path
        Assert-Equal 'NonVolatile/C/ETC/a,b"c.txt' $rows[0].local_path
        Assert-Equal 'has,comma and "quote"' $rows[0].note
        Assert-Equal '12' $rows[0].bytes
    }
} finally {
    Remove-TestDirectory $root
}
