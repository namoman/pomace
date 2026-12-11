#Requires -Version 5.1
<#
.SYNOPSIS
    Shared helpers for POMACE: path handling, timestamps, JSON writing, privilege checks.
.DESCRIPTION
    Everything in this file is pure or near-pure so that it can be unit tested without
    administrative rights and without touching the live system.
#>

Set-StrictMode -Off

# .NET Core (PowerShell 7) only ships Unicode encodings by default; legacy console code
# pages such as 949 need the code-pages provider. .NET Framework has it built in, so the
# registration is a guarded no-op there.
try {
    if ('System.Text.CodePagesEncodingProvider' -as [type]) {
        [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance)
    }
} catch { }

$script:PomaceVersion = '0.1.0'
$script:PomaceSchemaVersion = '1.0'
$script:PomaceName = 'POMACE'

# ---------------------------------------------------------------------------
# Paths
# ---------------------------------------------------------------------------

function ConvertTo-PomaceExtendedPath {
    <#
    .SYNOPSIS
        Prefixes a native path with the Win32 extended-length marker when needed.
    .DESCRIPTION
        .NET Framework 4.x (which Windows PowerShell 5.1 uses) still hands paths to
        Win32 without the \\?\ prefix, so anything longer than 260 characters fails.
        Device paths (\\.\C:) must be left untouched.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string] $Path
    )

    if ([string]::IsNullOrEmpty($Path)) { return $Path }
    if ($Path.StartsWith('\\?\')) { return $Path }
    if ($Path.StartsWith('\\.\')) { return $Path }

    # The extended-length form disables OS path normalisation, so '..' segments and
    # relative paths must be resolved before the prefix is added.
    $needsNormalization = $Path.Contains('\..') -or $Path.Contains('/..')
    $isRooted = ($Path -match '^[A-Za-z]:') -or $Path.StartsWith('\\')
    if ($needsNormalization -or -not $isRooted) {
        try {
            $normalized = [System.IO.Path]::GetFullPath($Path)
            if (-not [string]::IsNullOrEmpty($normalized)) { $Path = $normalized }
        } catch { }
    }

    if ($Path.StartsWith('\\')) { return '\\?\UNC\' + $Path.Substring(2) }
    if ($Path -match '^[A-Za-z]:') { return '\\?\' + $Path }
    return '\\?\' + $Path
}

function ConvertFrom-PomaceExtendedPath {
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string] $Path
    )

    if ($Path.StartsWith('\\?\UNC\')) { return '\\' + $Path.Substring(8) }
    if ($Path.StartsWith('\\?\')) { return $Path.Substring(4) }
    return $Path
}

function Join-PomacePath {
    <#
    .SYNOPSIS
        Joins path fragments without the surprises of Join-Path (no drive validation).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string] $Base,
        [Parameter(Mandatory = $true)][AllowEmptyString()][string] $Child
    )

    if ([string]::IsNullOrEmpty($Child)) { return $Base }
    $b = $Base.TrimEnd('\', '/')
    $c = $Child.TrimStart('\', '/')
    if ([string]::IsNullOrEmpty($b)) { return $c }
    return $b + '\' + $c
}

function New-PomaceDirectory {
    <#
    .SYNOPSIS
        Creates a directory (long-path safe) and returns its native path.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string] $Path
    )

    $extended = ConvertTo-PomaceExtendedPath -Path $Path
    if (-not [System.IO.Directory]::Exists($extended)) {
        [void][System.IO.Directory]::CreateDirectory($extended)
    }
    return (ConvertFrom-PomaceExtendedPath -Path $extended)
}

function Test-PomacePathTemplate {
    <#
    .SYNOPSIS
        True when the path fragment contains a wildcard.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param([Parameter(Mandatory = $true)][string] $Segment)

    return ($Segment.IndexOf('*') -ge 0 -or $Segment.IndexOf('?') -ge 0)
}

function ConvertTo-PomaceSafeName {
    <#
    .SYNOPSIS
        Replaces characters that are illegal in file names.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyString()][string] $Name,
        [string] $Replacement = '_'
    )

    if ([string]::IsNullOrEmpty($Name)) { return $Name }
    $invalid = [System.IO.Path]::GetInvalidFileNameChars()
    $sb = New-Object System.Text.StringBuilder
    foreach ($ch in $Name.ToCharArray()) {
        if ($invalid -contains $ch) { [void]$sb.Append($Replacement) } else { [void]$sb.Append($ch) }
    }
    return $sb.ToString()
}

function Test-PomaceRelativeSubpath {
    <#
    .SYNOPSIS
        True when a catalog-supplied path cannot escape the directory it is joined onto.
    .DESCRIPTION
        Artifact definitions are data. A crafted or careless entry such as
        "output": "..\\..\\Windows\\System32" or "paths": ["..\\..\\Users"] would make the
        collector write outside the session folder or read outside a volume root, so every
        such field is rejected up front: no drive letter, no leading separator, no "..".
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param(
        [AllowNull()][string] $Path
    )

    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }

    $normalized = $Path -replace '/', '\'
    if ($normalized.StartsWith('\')) { return $false }
    if ($normalized -match '^[A-Za-z]:') { return $false }
    if ($normalized -match '^[A-Za-z][A-Za-z0-9+.\-]*:') { return $false }

    foreach ($segment in ($normalized -split '\\')) {
        if ($segment -eq '..') { return $false }
        if ($segment -eq '.') { return $false }
    }

    return $true
}

function Read-PomacePassword {
    <#
    .SYNOPSIS
        Obtains an archive password without it ever appearing on a command line.
    .DESCRIPTION
        A password passed as -Password is visible in the process table and lands in
        PSReadLine's ConsoleHost_history.txt - which POMACE itself collects as evidence.
        The environment variable is preferred; interactive prompt is the fallback.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [switch] $Quiet
    )

    if (-not [string]::IsNullOrEmpty($env:POMACE_ARCHIVE_PASSWORD)) {
        return $env:POMACE_ARCHIVE_PASSWORD
    }
    if ($Quiet) { return $null }

    try {
        $secure = Read-Host -AsSecureString -Prompt 'Archive password'
    } catch {
        return $null
    }
    if ($null -eq $secure -or $secure.Length -eq 0) { return $null }

    $bstr = [System.IntPtr]::Zero
    try {
        $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($secure)
        return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
        if ($bstr -ne [System.IntPtr]::Zero) {
            [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
        }
    }
}

# ---------------------------------------------------------------------------
# Time
# ---------------------------------------------------------------------------

function Get-PomaceTimestamp {
    <#
    .SYNOPSIS
        CIDER-compatible ISO-8601 local timestamp, second precision.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [datetime] $DateTime = (Get-Date)
    )
    return $DateTime.ToString('yyyy-MM-ddTHH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-PomaceLogTimestamp {
    <#
    .SYNOPSIS
        CIDER-compatible log timestamp with microsecond precision.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [datetime] $DateTime = (Get-Date)
    )
    $micro = ($DateTime.Ticks % 10000000) / 10
    return $DateTime.ToString('yyyy-MM-dd HH:mm:ss', [System.Globalization.CultureInfo]::InvariantCulture) +
        '.' + ([int]$micro).ToString('D6', [System.Globalization.CultureInfo]::InvariantCulture)
}

function Get-PomaceSessionName {
    <#
    .SYNOPSIS
        Builds the USER_<yymmdd>_<hhmmss> session folder name used by CIDER.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [string] $HostName = $env:COMPUTERNAME,
        [datetime] $DateTime = (Get-Date)
    )

    $safeHost = if ([string]::IsNullOrWhiteSpace($HostName)) { 'UNKNOWN' } else { $HostName.Trim() }
    $safeHost = $safeHost -replace '[^A-Za-z0-9\-_]', '_'
    return ('{0}_{1}' -f $safeHost, $DateTime.ToString('yyMMdd_HHmmss', [System.Globalization.CultureInfo]::InvariantCulture))
}

# ---------------------------------------------------------------------------
# JSON
# ---------------------------------------------------------------------------

function ConvertTo-PomaceJsonString {
    <#
    .SYNOPSIS
        Serialises an object to indented JSON using raw UTF-8 (no ASCII escaping).
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][AllowNull()][object] $InputObject,
        [int] $Depth = 32
    )

    return ($InputObject | ConvertTo-Json -Depth $Depth)
}

function Save-PomaceJsonFile {
    <#
    .SYNOPSIS
        Writes indented JSON as UTF-8 without a BOM.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [Parameter(Mandatory = $true)][AllowNull()][object] $InputObject,
        [int] $Depth = 32
    )

    $json = ConvertTo-PomaceJsonString -InputObject $InputObject -Depth $Depth
    $extended = ConvertTo-PomaceExtendedPath -Path $Path
    $dir = [System.IO.Path]::GetDirectoryName($extended)
    if ($dir -and -not [System.IO.Directory]::Exists($dir)) { [void][System.IO.Directory]::CreateDirectory($dir) }
    [System.IO.File]::WriteAllText($extended, $json, (New-Object System.Text.UTF8Encoding($false)))
    return $Path
}

# ---------------------------------------------------------------------------
# Text decoding
# ---------------------------------------------------------------------------

function Get-PomaceConsoleCodePage {
    <#
    .SYNOPSIS
        OEM code page of the current culture (e.g. 949 for Korean, 437 for en-US).
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param()

    try {
        $cp = [System.Globalization.CultureInfo]::CurrentCulture.TextInfo.OEMCodePage
        if ($cp -gt 0) { return [int]$cp }
    } catch { }
    return 437
}

function ConvertFrom-PomaceBytes {
    <#
    .SYNOPSIS
        Decodes captured command output, trying BOM, OEM and UTF-8 in that order.
    .DESCRIPTION
        CIDER aborted two netsh commands because it decoded euc_kr strictly and hit an
        illegal byte. We instead try several encodings with a strict decoder and fall
        back to a lossy decode so the artifact is still captured.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()][byte[]] $Bytes,
        [int[]] $CandidateCodePages = @((Get-PomaceConsoleCodePage), 65001)
    )

    if ($null -eq $Bytes -or $Bytes.Length -eq 0) { return '' }

    # Byte order marks win outright.
    if ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF) {
        return [System.Text.Encoding]::UTF8.GetString($Bytes, 3, $Bytes.Length - 3)
    }
    if ($Bytes.Length -ge 4 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE -and $Bytes[2] -eq 0 -and $Bytes[3] -eq 0) {
        return [System.Text.Encoding]::UTF32.GetString($Bytes, 4, $Bytes.Length - 4)
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE) {
        return [System.Text.Encoding]::Unicode.GetString($Bytes, 2, $Bytes.Length - 2)
    }
    if ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF) {
        return [System.Text.Encoding]::BigEndianUnicode.GetString($Bytes, 2, $Bytes.Length - 2)
    }

    $strict = New-Object System.Text.UTF8Encoding($false, $true)
    foreach ($cp in $CandidateCodePages) {
        try {
            if ($cp -eq 65001) {
                return $strict.GetString($Bytes)
            }
            $enc = [System.Text.Encoding]::GetEncoding($cp, [System.Text.EncoderFallback]::ExceptionFallback, [System.Text.DecoderFallback]::ExceptionFallback)
            return $enc.GetString($Bytes)
        } catch {
            continue
        }
    }

    # Last resort: never throw, only substitute.
    $lossyCp = if ($CandidateCodePages.Count -gt 0) { $CandidateCodePages[0] } else { 437 }
    return [System.Text.Encoding]::GetEncoding($lossyCp).GetString($Bytes)
}

# ---------------------------------------------------------------------------
# Environment
# ---------------------------------------------------------------------------

function Test-PomaceElevated {
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    try {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object System.Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Get-PomaceSystemVolume {
    <#
    .SYNOPSIS
        Drive letter (with colon) hosting %SystemRoot%, e.g. "C:".
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param()

    $root = $env:SystemRoot
    if ([string]::IsNullOrWhiteSpace($root)) {
        $root = [System.IO.Path]::GetPathRoot([System.Environment]::SystemDirectory)
    }
    return [System.IO.Path]::GetPathRoot($root).TrimEnd('\')
}

function Get-PomaceVolumeList {
    <#
    .SYNOPSIS
        Fixed NTFS volumes, ascending by drive letter.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param()

    $letters = New-Object System.Collections.ArrayList
    try {
        foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
            try {
                if (-not $d.IsReady) { continue }
                $format = $d.DriveFormat
                if ($format -ne 'NTFS') { continue }
                if ($d.DriveType -ne [System.IO.DriveType]::Fixed) { continue }
                [void]$letters.Add($d.Name.TrimEnd('\'))
            } catch { continue }
        }
    } catch { }

    if ($letters.Count -eq 0) { [void]$letters.Add((Get-PomaceSystemVolume)) }
    return ($letters | Sort-Object)
}

function Get-PomaceFileVersionInfo {
    <#
    .SYNOPSIS
        Version block for the tool itself and its dependencies, recorded in the manifest.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param()

    $os = $null
    try { $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop } catch { }
    $cs = $null
    try { $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop } catch { }

    return @{
        pomaceVersion   = $script:PomaceVersion
        schemaVersion   = $script:PomaceSchemaVersion
        powershell      = $PSVersionTable.PSVersion.ToString()
        psEdition       = $PSVersionTable.PSEdition
        clr             = [string]$PSVersionTable.CLRVersion
        hostName        = $env:COMPUTERNAME
        userName        = [System.Security.Principal.WindowsIdentity]::GetCurrent().Name
        elevated        = (Test-PomaceElevated)
        osCaption       = if ($os) { [string]$os.Caption } else { '' }
        osVersion       = if ($os) { [string]$os.Version } else { [string]$([System.Environment]::OSVersion.Version) }
        osBuild         = if ($os) { [string]$os.BuildNumber } else { '' }
        osArchitecture  = if ($os) { [string]$os.OSArchitecture } else { '' }
        manufacturer    = if ($cs) { [string]$cs.Manufacturer } else { '' }
        model           = if ($cs) { [string]$cs.Model } else { '' }
        systemDrive     = (Get-PomaceSystemVolume)
        culture         = [System.Globalization.CultureInfo]::CurrentCulture.Name
        oemCodePage     = (Get-PomaceConsoleCodePage)
        timeZone        = [System.TimeZoneInfo]::Local.Id
        utcOffset       = [System.TimeZoneInfo]::Local.GetUtcOffset((Get-Date)).ToString()
    }
}
