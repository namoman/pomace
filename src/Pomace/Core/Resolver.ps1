#Requires -Version 5.1
<#
.SYNOPSIS
    Wildcard path template expansion with long-path and reparse-point handling.
.DESCRIPTION
    Artifacts describe what to collect as paths relative to a volume root, e.g.
    'Users\*\AppData\Roaming\Microsoft\Windows\Recent\*.lnk'. This resolver expands such
    templates one segment at a time instead of handing the whole string to the provider,
    which keeps behaviour predictable for very long paths and lets us report exactly
    which part of a template failed to resolve.
#>

Set-StrictMode -Off

function Get-PomaceChildEntries {
    <#
    .SYNOPSIS
        Enumerates the immediate children of a directory, long-path safe and never throwing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Path
    )

    $extended = ConvertTo-PomaceExtendedPath -Path $Path
    if (-not [System.IO.Directory]::Exists($extended)) { return @() }

    try {
        return @([System.IO.Directory]::EnumerateFileSystemEntries($extended))
    } catch {
        return @()
    }
}

function Test-PomaceReparsePoint {
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string] $Path
    )

    try {
        $attributes = [System.IO.File]::GetAttributes((ConvertTo-PomaceExtendedPath -Path $Path))
        return (($attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
    } catch {
        return $false
    }
}

function Resolve-PomacePathTemplate {
    <#
    .SYNOPSIS
        Expands a relative path template against a volume root.
    .OUTPUTS
        Objects with FullName (native absolute path), Relative (path below the root) and
        IsDirectory. Directories are returned too; the caller decides whether to recurse.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Root,
        [Parameter(Mandatory = $true)][string] $Template,
        [switch] $SkipReparsePoints
    )

    $results = New-Object System.Collections.ArrayList

    $normalized = $Template -replace '/', '\'
    $normalized = $normalized.TrimStart('\')
    if ([string]::IsNullOrWhiteSpace($normalized)) { return @() }

    $segments = @($normalized -split '\\' | Where-Object { $_ -ne '' })
    if ($segments.Count -eq 0) { return @() }

    $queue = New-Object System.Collections.Queue
    $queue.Enqueue([pscustomobject]@{ Path = $Root; Relative = ''; Index = 0 })

    $guard = 0
    $maxNodes = 200000

    while ($queue.Count -gt 0) {
        $guard++
        if ($guard -gt $maxNodes) { break }

        $current = $queue.Dequeue()
        $segment = $segments[$current.Index]
        $isLast = ($current.Index -eq ($segments.Count - 1))

        if (Test-PomacePathTemplate -Segment $segment) {
            foreach ($child in (Get-PomaceChildEntries -Path $current.Path)) {
                $name = [System.IO.Path]::GetFileName($child)
                if (-not ($name -like $segment)) { continue }

                $childNative = ConvertFrom-PomaceExtendedPath -Path $child
                $childRelative = if ([string]::IsNullOrEmpty($current.Relative)) { $name } else { $current.Relative + '\' + $name }
                $isDirectory = [System.IO.Directory]::Exists($child)

                if ($SkipReparsePoints -and (Test-PomaceReparsePoint -Path $childNative)) { continue }

                if ($isLast) {
                    [void]$results.Add([pscustomobject]@{
                        FullName    = $childNative
                        Relative    = $childRelative
                        IsDirectory = $isDirectory
                    })
                } elseif ($isDirectory) {
                    $queue.Enqueue([pscustomobject]@{ Path = $childNative; Relative = $childRelative; Index = $current.Index + 1 })
                }
            }
        } else {
            $next = Join-PomacePath -Base $current.Path -Child $segment
            $nextExtended = ConvertTo-PomaceExtendedPath -Path $next
            $nextRelative = if ([string]::IsNullOrEmpty($current.Relative)) { $segment } else { $current.Relative + '\' + $segment }

            $isDirectory = [System.IO.Directory]::Exists($nextExtended)
            $isFile = [System.IO.File]::Exists($nextExtended)
            if (-not $isDirectory -and -not $isFile) { continue }
            if ($SkipReparsePoints -and (Test-PomaceReparsePoint -Path $next)) { continue }

            if ($isLast) {
                [void]$results.Add([pscustomobject]@{
                    FullName    = $next
                    Relative    = $nextRelative
                    IsDirectory = $isDirectory
                })
            } elseif ($isDirectory) {
                $queue.Enqueue([pscustomobject]@{ Path = $next; Relative = $nextRelative; Index = $current.Index + 1 })
            }
        }
    }

    return @($results)
}

function Get-PomaceFilesUnder {
    <#
    .SYNOPSIS
        Recursively lists files below a directory using an explicit stack.
    .PARAMETER MaxFiles
        Safety valve so that a mis-scoped template cannot loop forever (0 = unlimited).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [switch] $SkipReparsePoints,
        [int] $MaxFiles = 0
    )

    $results = New-Object System.Collections.ArrayList
    $stack = New-Object System.Collections.Stack
    $stack.Push($Path)

    $guard = 0
    $maxDirs = 100000

    while ($stack.Count -gt 0) {
        $guard++
        if ($guard -gt $maxDirs) { break }

        $dir = [string]$stack.Pop()
        foreach ($entry in (Get-PomaceChildEntries -Path $dir)) {
            $native = ConvertFrom-PomaceExtendedPath -Path $entry
            $isDirectory = $false
            try { $isDirectory = [System.IO.Directory]::Exists($entry) } catch { $isDirectory = $false }

            if ($isDirectory) {
                if ($SkipReparsePoints -and (Test-PomaceReparsePoint -Path $native)) { continue }
                $stack.Push($native)
            } else {
                [void]$results.Add($native)
                if ($MaxFiles -gt 0 -and $results.Count -ge $MaxFiles) { return @($results) }
            }
        }
    }

    return @($results)
}

function Test-PomaceIncludeFilter {
    <#
    .SYNOPSIS
        Applies an artifact's include list to a candidate file.
    .DESCRIPTION
        A pattern without a separator matches the file name only. A pattern with a
        separator matches either the whole relative path or its tail, so 'Network\Cookies'
        matches 'Default\Network\Cookies'.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [Parameter(Mandatory = $true)][string] $RelativePath,
        [string[]] $Include = @()
    )

    if ($null -eq $Include -or $Include.Count -eq 0) { return $true }

    $fileName = [System.IO.Path]::GetFileName($RelativePath)
    foreach ($pattern in $Include) {
        if ([string]::IsNullOrWhiteSpace($pattern)) { continue }
        $p = $pattern -replace '/', '\'
        if ($p.Contains('\')) {
            if ($RelativePath -like $p) { return $true }
            if ($RelativePath -like ('*\' + $p)) { return $true }
        } else {
            if ($fileName -like $p) { return $true }
        }
    }
    return $false
}
