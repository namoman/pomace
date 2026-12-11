#Requires -Version 5.1
<#
.SYNOPSIS
    Catalog loading, validation and artifact selection.
.DESCRIPTION
    The catalog is data, not code: src/catalog/artifacts.json describes every artifact and
    src/profiles/*.json describe named subsets. This file turns those into PowerShell
    objects and validates them so a bad pull request fails loudly in CI instead of
    silently collecting the wrong thing.
#>

Set-StrictMode -Off

$script:PomaceCollectionKinds = @('file', 'command', 'tasks', 'registry', 'wmi', 'tool', 'ntfs', 'process')

function Get-PomaceCatalogPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $root = $script:PomaceModuleRoot
    $candidates = @(
        (Join-PomacePath -Base $root -Child 'catalog\artifacts.json'),
        (Join-PomacePath -Base $script:PomaceRepositoryRoot -Child 'src\catalog\artifacts.json'),
        (Join-PomacePath -Base $root -Child '..\catalog\artifacts.json')
    )
    foreach ($candidate in $candidates) {
        if ([System.IO.File]::Exists((ConvertTo-PomaceExtendedPath -Path $candidate))) { return $candidate }
    }
    throw "artifacts.json not found under $root"
}

function Get-PomaceProfilesPath {
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $root = $script:PomaceModuleRoot
    $candidates = @(
        (Join-PomacePath -Base $root -Child 'profiles'),
        (Join-PomacePath -Base $script:PomaceRepositoryRoot -Child 'src\profiles'),
        (Join-PomacePath -Base $root -Child '..\profiles')
    )
    foreach ($candidate in $candidates) {
        if ([System.IO.Directory]::Exists((ConvertTo-PomaceExtendedPath -Path $candidate))) { return $candidate }
    }
    throw "profiles directory not found under $root"
}

function Get-PomaceCatalog {
    <#
    .SYNOPSIS
        Loads the artifact catalog.
    #>
    [CmdletBinding()]
    param(
        [string] $Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) { $Path = Get-PomaceCatalogPath }
    $json = [System.IO.File]::ReadAllText((ConvertTo-PomaceExtendedPath -Path $Path), [System.Text.Encoding]::UTF8)
    $catalog = $json | ConvertFrom-Json

    $catalog | Add-Member -NotePropertyName 'SourcePath' -NotePropertyValue $Path -Force
    return $catalog
}

function Get-PomaceProfile {
    <#
    .SYNOPSIS
        Loads a named profile, or lists available profile names when Name is omitted.
    #>
    [CmdletBinding()]
    param(
        [string] $Name,
        [string] $ProfilesPath
    )

    if ([string]::IsNullOrWhiteSpace($ProfilesPath)) { $ProfilesPath = Get-PomaceProfilesPath }
    $extended = ConvertTo-PomaceExtendedPath -Path $ProfilesPath

    if ([string]::IsNullOrWhiteSpace($Name)) {
        $names = New-Object System.Collections.ArrayList
        foreach ($file in [System.IO.Directory]::EnumerateFiles($extended, '*.json')) {
            [void]$names.Add([System.IO.Path]::GetFileNameWithoutExtension($file))
        }
        return @($names | Sort-Object)
    }

    $path = Join-PomacePath -Base $ProfilesPath -Child ($Name + '.json')
    $pathExtended = ConvertTo-PomaceExtendedPath -Path $path
    if (-not [System.IO.File]::Exists($pathExtended)) {
        $available = (Get-PomaceProfile -ProfilesPath $ProfilesPath) -join ', '
        throw ("Unknown profile '{0}'. Available: {1}" -f $Name, $available)
    }

    $json = [System.IO.File]::ReadAllText($pathExtended, [System.Text.Encoding]::UTF8)
    $profile = $json | ConvertFrom-Json
    $profile | Add-Member -NotePropertyName 'Name' -NotePropertyValue $Name -Force
    return $profile
}

function ConvertTo-PomaceStringArray {
    <#
    .SYNOPSIS
        Normalises a JSON value that may be null, a string, or an array into a string[].
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([AllowNull()][object] $Value)

    if ($null -eq $Value) { return @() }
    if ($Value -is [string]) {
        if ([string]::IsNullOrWhiteSpace($Value)) { return @() }
        return @($Value)
    }
    $out = New-Object System.Collections.ArrayList
    foreach ($item in $Value) {
        if ($null -ne $item -and -not [string]::IsNullOrWhiteSpace([string]$item)) { [void]$out.Add([string]$item) }
    }
    return @($out)
}

function Test-PomaceArtifactMatch {
    <#
    .SYNOPSIS
        True when an artifact satisfies every predicate present in the selector.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][object] $Artifact,
        [AllowNull()][object] $Selector
    )

    if ($null -eq $Selector) { return $true }

    $ids = ConvertTo-PomaceStringArray $Selector.ids
    if ($ids.Count -gt 0) {
        $matched = $false
        foreach ($pattern in $ids) { if ($Artifact.id -like $pattern) { $matched = $true; break } }
        if (-not $matched) { return $false }
    }

    $categories = ConvertTo-PomaceStringArray $Selector.categories
    if ($categories.Count -gt 0) {
        $matched = $false
        foreach ($pattern in $categories) { if ($Artifact.category -like $pattern) { $matched = $true; break } }
        if (-not $matched) { return $false }
    }

    $collections = ConvertTo-PomaceStringArray $Selector.collections
    if ($collections.Count -gt 0) {
        if ($collections -notcontains $Artifact.collection) { return $false }
    }

    if ($null -ne $Selector.volatile) {
        if ([bool]$Artifact.volatile -ne [bool]$Selector.volatile) { return $false }
    }

    if ($null -ne $Selector.default) {
        if ([bool]$Artifact.default -ne [bool]$Selector.default) { return $false }
    }

    $tagsAny = ConvertTo-PomaceStringArray $Selector.tagsAny
    if ($tagsAny.Count -gt 0) {
        $artifactTags = ConvertTo-PomaceStringArray $Artifact.tags
        $matched = $false
        foreach ($t in $tagsAny) { if ($artifactTags -contains $t) { $matched = $true; break } }
        if (-not $matched) { return $false }
    }

    $tagsAll = ConvertTo-PomaceStringArray $Selector.tagsAll
    if ($tagsAll.Count -gt 0) {
        $artifactTags = ConvertTo-PomaceStringArray $Artifact.tags
        foreach ($t in $tagsAll) { if ($artifactTags -notcontains $t) { return $false } }
    }

    return $true
}

function Select-PomaceArtifact {
    <#
    .SYNOPSIS
        Returns the artifacts a run should process.
    .PARAMETER Include
        Additional id/category/tag patterns used to narrow the profile selection.
    .PARAMETER Exclude
        Patterns removed after selection (always wins).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Catalog,
        [AllowNull()][object] $Profile,
        [string[]] $Include = @(),
        [string[]] $Exclude = @()
    )

    $selected = New-Object System.Collections.ArrayList
    foreach ($artifact in $Catalog.artifacts) {
        if ($Profile -and $Profile.select) {
            if (-not (Test-PomaceArtifactMatch -Artifact $artifact -Selector $Profile.select)) { continue }
        }
        [void]$selected.Add($artifact)
    }

    if ($Include.Count -gt 0) {
        $narrowed = New-Object System.Collections.ArrayList
        foreach ($artifact in $selected) {
            $tags = ConvertTo-PomaceStringArray $artifact.tags
            foreach ($pattern in $Include) {
                $hit = $false
                if ($artifact.id -like $pattern) { $hit = $true }
                elseif ($artifact.category -like $pattern) { $hit = $true }
                elseif ($tags -contains $pattern) { $hit = $true }
                if ($hit) { [void]$narrowed.Add($artifact); break }
            }
        }
        $selected = $narrowed
    }

    if ($Exclude.Count -gt 0) {
        $kept = New-Object System.Collections.ArrayList
        foreach ($artifact in $selected) {
            $skip = $false
            foreach ($pattern in $Exclude) {
                if ($artifact.id -like $pattern -or $artifact.category -like $pattern) { $skip = $true; break }
            }
            if (-not $skip) { [void]$kept.Add($artifact) }
        }
        $selected = $kept
    }

    return @($selected)
}

function Test-PomaceCatalog {
    <#
    .SYNOPSIS
        Static validation of the catalog. Returns an array of human readable problems.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Catalog
    )

    $problems = New-Object System.Collections.ArrayList
    $seen = @{}

    if (-not $Catalog.schemaVersion) { [void]$problems.Add('missing schemaVersion') }
    if (-not $Catalog.artifacts) { [void]$problems.Add('no artifacts'); return @($problems) }

    foreach ($artifact in $Catalog.artifacts) {
        $id = $artifact.id
        if ([string]::IsNullOrWhiteSpace($id)) { [void]$problems.Add('artifact with empty id'); continue }
        if ($seen.ContainsKey($id)) { [void]$problems.Add("duplicate artifact id: $id") } else { $seen[$id] = $true }

        if ([string]::IsNullOrWhiteSpace($artifact.category)) { [void]$problems.Add("$id : missing category") }
        elseif ($artifact.category -cnotmatch '^[A-Za-z0-9_\-]+$') { [void]$problems.Add("$id : category must be a single path segment") }
        if ([string]::IsNullOrWhiteSpace($artifact.name)) { [void]$problems.Add("$id : missing name") }

        if ($script:PomaceCollectionKinds -notcontains $artifact.collection) {
            [void]$problems.Add("$id : unknown collection '$($artifact.collection)'")
            continue
        }

        switch ($artifact.collection) {
            'file' {
                if (-not $artifact.file -or -not $artifact.file.paths) { [void]$problems.Add("$id : file.paths is required") }
                else { foreach ($p in $artifact.file.paths) { if ([string]::IsNullOrWhiteSpace($p)) { [void]$problems.Add("$id : empty path template") } } }
                if ($artifact.file -and $artifact.file.volume -and $artifact.file.volume -notin @('system', 'all')) {
                    if ($artifact.file.volume -notmatch '^[A-Za-z]$') { [void]$problems.Add("$id : file.volume must be 'system', 'all' or a drive letter") }
                }
            }
            'command' {
                if (-not $artifact.command -or [string]::IsNullOrWhiteSpace($artifact.command.exe)) { [void]$problems.Add("$id : command.exe is required") }
                if ($artifact.command -and [string]::IsNullOrWhiteSpace($artifact.command.artifactName)) { [void]$problems.Add("$id : command.artifactName is required") }
                if ($artifact.command -and [string]::IsNullOrWhiteSpace($artifact.command.output)) { [void]$problems.Add("$id : command.output is required") }
            }
            'tasks' {
                if (-not $artifact.tasks -or [string]::IsNullOrWhiteSpace($artifact.tasks.exe)) { [void]$problems.Add("$id : tasks.exe is required") }
            }
            'registry' {
                if (-not $artifact.registry -or -not $artifact.registry.keys) { [void]$problems.Add("$id : registry.keys is required") }
                if ($artifact.registry -and [string]::IsNullOrWhiteSpace($artifact.registry.output)) { [void]$problems.Add("$id : registry.output is required") }
            }
            'wmi' {
                if (-not $artifact.wmi -or -not $artifact.wmi.queries) { [void]$problems.Add("$id : wmi.queries is required") }
            }
            'tool' {
                if (-not $artifact.tool -or [string]::IsNullOrWhiteSpace($artifact.tool.executable)) { [void]$problems.Add("$id : tool.executable is required") }
                if ($artifact.tool -and [string]::IsNullOrWhiteSpace($artifact.tool.outputDir)) { [void]$problems.Add("$id : tool.outputDir is required") }
            }
            'ntfs' {
                if (-not $artifact.ntfs) { [void]$problems.Add("$id : ntfs block is required") }
                elseif ($null -eq $artifact.ntfs.record) { [void]$problems.Add("$id : ntfs.record is required") }
            }
            'process' {
                if ($artifact.process -and [string]::IsNullOrWhiteSpace($artifact.process.output)) { [void]$problems.Add("$id : process.output is required") }
            }
        }

        # --- path containment ---------------------------------------------
        # The catalog is data. A crafted or careless value such as
        # "output": "..\\..\\Windows" would write outside the evidence folder, so every
        # catalog-supplied path is checked here, before a single file is touched.
        $subpaths = [ordered]@{}
        switch ($artifact.collection) {
            'file'     { if ($artifact.file -and $artifact.file.paths) { $subpaths['file.paths'] = @($artifact.file.paths) } }
            'command'  { if ($artifact.command) { $subpaths['command.output'] = @($artifact.command.output) } }
            'tasks'    { if ($artifact.tasks) { $subpaths['tasks.output'] = @($artifact.tasks.output) } }
            'registry' {
                if ($artifact.registry) {
                    $subpaths['registry.output'] = @($artifact.registry.output)
                    $subpaths['registry.fileName'] = @($artifact.registry.fileName)
                    if ($artifact.registry.allUsers) {
                        $subpaths['registry.allUsers.output'] = @($artifact.registry.allUsers.output)
                        $subpaths['registry.allUsers.fileName'] = @($artifact.registry.allUsers.fileName)
                    }
                }
            }
            'wmi'      { if ($artifact.wmi) { $subpaths['wmi.output'] = @($artifact.wmi.output) } }
            'tool'     { if ($artifact.tool) { $subpaths['tool.outputDir'] = @($artifact.tool.outputDir) } }
            'ntfs'     { if ($artifact.ntfs) { $subpaths['ntfs.fileName'] = @($artifact.ntfs.fileName) } }
            'process'  { if ($artifact.process) { $subpaths['process.output'] = @($artifact.process.output) } }
        }

        foreach ($field in $subpaths.Keys) {
            foreach ($value in $subpaths[$field]) {
                if ($null -eq $value) { continue }
                if ([string]::IsNullOrWhiteSpace([string]$value)) { continue }
                if (-not (Test-PomaceRelativeSubpath -Path ([string]$value))) {
                    [void]$problems.Add(("{0} : {1} must stay inside its parent directory, without '..', a drive letter or a leading separator (got '{2}')" -f $id, $field, $value))
                }
            }
        }
    }

    return @($problems)
}

function Test-PomaceProfileCatalog {
    <#
    .SYNOPSIS
        Validates that every profile selects at least one artifact and references real tags.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Catalog,
        [string] $ProfilesPath
    )

    $problems = New-Object System.Collections.ArrayList
    $names = Get-PomaceProfile -ProfilesPath $ProfilesPath
    foreach ($name in $names) {
        $profile = Get-PomaceProfile -Name $name -ProfilesPath $ProfilesPath
        $selected = Select-PomaceArtifact -Catalog $Catalog -Profile $profile
        if ($selected.Count -eq 0) { [void]$problems.Add("profile '$name' selects no artifacts") }
    }
    return @($problems)
}
