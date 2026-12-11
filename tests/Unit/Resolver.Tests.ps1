#Requires -Version 5.1
# Path template expansion and include filtering.

$root = New-TestDirectory -Label 'pomace-resolver'

try {
    # A small tree:
    #   Users\alice\AppData\Roaming\Microsoft\Windows\Recent\a.lnk
    #   Users\bob\AppData\Roaming\Microsoft\Windows\Recent\b.lnk
    #   Users\Default\NTUSER.DAT
    #   Windows\Prefetch\X.pf
    $recent = 'Users\alice\AppData\Roaming\Microsoft\Windows\Recent'
    $recentBob = 'Users\bob\AppData\Roaming\Microsoft\Windows\Recent'
    foreach ($dir in @($recent, $recentBob, 'Users\Default', 'Windows\Prefetch')) {
        $null = New-Item -ItemType Directory -Path (Join-Path $root $dir) -Force
    }
    foreach ($file in @(
        (Join-Path $recent 'a.lnk'),
        (Join-Path $recentBob 'b.lnk'),
        'Users\Default\NTUSER.DAT',
        'Windows\Prefetch\X.pf',
        'Windows\Prefetch\Y.pf'
    )) {
        $null = New-Item -ItemType File -Path (Join-Path $root $file) -Force
    }

    Test-Case 'resolves a fully literal path' {
        $matches = @(Resolve-PomacePathTemplate -Root $root -Template 'Users\Default\NTUSER.DAT')
        Assert-Equal 1 $matches.Count
        Assert-Equal 'Users\Default\NTUSER.DAT' $matches[0].Relative
        Assert-False $matches[0].IsDirectory
    }

    Test-Case 'returns nothing for a missing literal path' {
        $matches = @(Resolve-PomacePathTemplate -Root $root -Template 'Users\Nobody\NTUSER.DAT')
        Assert-Equal 0 $matches.Count
    }

    Test-Case 'expands a single wildcard segment' {
        $matches = @(Resolve-PomacePathTemplate -Root $root -Template 'Windows\Prefetch\*')
        Assert-Equal 2 $matches.Count
        $names = @($matches | ForEach-Object { [System.IO.Path]::GetFileName($_.FullName) } | Sort-Object)
        Assert-Equal 'X.pf' $names[0]
        Assert-Equal 'Y.pf' $names[1]
    }

    Test-Case 'expands a wildcard in the middle of a template' {
        $matches = @(Resolve-PomacePathTemplate -Root $root -Template 'Users\*\AppData\Roaming\Microsoft\Windows\Recent\*.lnk')
        Assert-Equal 2 $matches.Count
        $relatives = @($matches | ForEach-Object { $_.Relative } | Sort-Object)
        Assert-True ($relatives[0] -like 'Users\alice\*') 'alice profile missing'
        Assert-True ($relatives[1] -like 'Users\bob\*') 'bob profile missing'
    }

    Test-Case 'wildcard matching is case insensitive' {
        $matches = @(Resolve-PomacePathTemplate -Root $root -Template 'windows\prefetch\x.PF')
        Assert-Equal 1 $matches.Count
    }

    Test-Case 'returns directories so the caller can decide to recurse' {
        $matches = @(Resolve-PomacePathTemplate -Root $root -Template 'Users\*')
        Assert-Equal 3 $matches.Count
        foreach ($match in $matches) { Assert-True $match.IsDirectory 'expected directories at Users\*' }
    }

    Test-Case 'Get-PomaceFilesUnder walks a subtree' {
        $files = @(Get-PomaceFilesUnder -Path (Join-Path $root 'Users'))
        Assert-Equal 3 $files.Count
    }

    Test-Case 'include filter matches a bare file name' {
        $include = @('NTUSER.DAT')
        Assert-True (Test-PomaceIncludeFilter -RelativePath 'Users\Default\NTUSER.DAT' -Include $include) 'should match by file name'
        Assert-False (Test-PomaceIncludeFilter -RelativePath 'Users\Default\NTUSER.DAT.LOG1' -Include $include) 'should not match a different file'
    }

    Test-Case 'include filter matches a path suffix' {
        $include = @('Network\Cookies')
        Assert-True (Test-PomaceIncludeFilter -RelativePath 'Default\Network\Cookies' -Include $include) 'suffix match failed'
        Assert-False (Test-PomaceIncludeFilter -RelativePath 'Default\Cookies' -Include $include) 'should not match without the folder'
    }

    Test-Case 'include filter is a no-op when empty' {
        Assert-True (Test-PomaceIncludeFilter -RelativePath 'anything\at\all.bin' -Include @()) 'empty include must accept everything'
    }

    Test-Case 'reparse points are reported' {
        # Junctions require no privilege to create on modern Windows; skip when unavailable.
        $target = Join-Path $root 'Windows\Prefetch'
        $link = Join-Path $root 'link-to-prefetch'
        $created = $false
        try {
            $null = New-Item -ItemType Junction -Path $link -Target $target -ErrorAction Stop
            $created = $true
        } catch {
            return 'skip'
        }
        try {
            Assert-True (Test-PomaceReparsePoint -Path $link) 'junction should be detected as a reparse point'
            $files = @(Get-PomaceFilesUnder -Path $root -SkipReparsePoints)
            $throughLink = @($files | Where-Object { $_ -like '*link-to-prefetch*' })
            Assert-Equal 0 $throughLink.Count 'recursion must not follow the junction'
        } finally {
            # Remove-Item on a directory junction asks for confirmation in a non-interactive
            # host, so delete the reparse point directly instead.
            if ($created) {
                try { [System.IO.Directory]::Delete($link) } catch { }
            }
        }
    }
} finally {
    Remove-TestDirectory $root
}
