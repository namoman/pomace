#Requires -Version 5.1
<#
.SYNOPSIS
    Registry artifact collector.
.DESCRIPTION
    Reads autostart and inventory keys straight from the live registry and writes them in
    the CIDER '*-registry.json' shape: [ { "Name", "Keys": [ { "Path", "Value": [ ... ] } ] } ].
    Reading the live hive is safe and fast; the raw hive files are still collected as a
    file artifact so an examiner can parse them offline.
#>

Set-StrictMode -Off

function Get-PomaceRegistryHiveRoot {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string] $Hive)

    switch ($Hive.ToUpperInvariant()) {
        'HKLM' { return [Microsoft.Win32.Registry]::LocalMachine }
        'HKCU' { return [Microsoft.Win32.Registry]::CurrentUser }
        'HKU'  { return [Microsoft.Win32.Registry]::Users }
        'HKCR' { return [Microsoft.Win32.Registry]::ClassesRoot }
        'HKCC' { return [Microsoft.Win32.Registry]::CurrentConfig }
        default { throw "Unsupported registry hive '$Hive'" }
    }
}

function Get-PomaceRegistryTypeCode {
    [CmdletBinding()]
    [OutputType([int])]
    param([Parameter(Mandatory = $true)][object] $Kind)

    switch ([string]$Kind) {
        'String'       { return 1 }
        'ExpandString' { return 2 }
        'Binary'       { return 3 }
        'DWord'        { return 4 }
        'MultiString'  { return 7 }
        'QWord'        { return 11 }
        'None'         { return 0 }
        default        { return -1 }
    }
}

function ConvertTo-PomaceRegistryValue {
    [CmdletBinding()]
    param([AllowNull()][object] $Value)

    if ($null -eq $Value) { return $null }
    if ($Value -is [byte[]]) { return [System.Convert]::ToBase64String($Value) }
    if ($Value -is [array]) { return @($Value | ForEach-Object { [string]$_ }) }
    return $Value
}

function Read-PomaceRegistryKeyValues {
    <#
    .SYNOPSIS
        Reads the values of one key into CIDER's { key, @timestamp, value, type } records.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $HiveRoot,
        [Parameter(Mandatory = $true)][string] $Path,
        [string] $Timestamp = (Get-PomaceTimestamp)
    )

    $key = $null
    try {
        $key = $HiveRoot.OpenSubKey($Path, $false)
    } catch {
        return @()
    }
    if ($null -eq $key) { return @() }

    $values = New-Object System.Collections.ArrayList
    try {
        foreach ($name in $key.GetValueNames()) {
            $kind = 'Unknown'
            try { $kind = [string]$key.GetValueKind($name) } catch { }
            [void]$values.Add([ordered]@{
                key          = $name
                '@timestamp' = $Timestamp
                value        = (ConvertTo-PomaceRegistryValue $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames))
                type         = (Get-PomaceRegistryTypeCode -Kind $kind)
            })
        }
    } finally {
        $key.Dispose()
    }
    return @($values)
}

function Invoke-PomaceRegistryArtifact {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Artifact,
        [Parameter(Mandatory = $true)][hashtable] $Context
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $spec = $Artifact.registry
    $category = [string]$Artifact.category
    $outputDirectory = Join-PomacePath -Base $Context.OutputRoot -Child ([string]$spec.output).Replace('/', '\')
    $outputLiteral = ([string]$spec.output).Replace('\', '/')
    $timestamp = Get-PomaceTimestamp

    if ($Context.DryRun) {
        Write-PomaceLog -Message ("  [dry-run] {0} : {1} keys" -f $Artifact.id, @($spec.keys).Count) -Level INFO -Fields @{ artifact = $Artifact.id; event = 'dry-run' }
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'dry-run' -DurationMs $stopwatch.ElapsedMilliseconds)
    }

    $collected = 0
    $bytes = 0L
    $failed = 0

    # --- machine-wide keys -------------------------------------------------
    try {
        $null = New-PomaceDirectory -Path $outputDirectory
        $keys = New-Object System.Collections.ArrayList

        foreach ($spec__ in @($spec.keys)) {
            $hiveRoot = Get-PomaceRegistryHiveRoot -Hive ([string]$spec__.hive)
            $hiveLong = switch ($spec__.hive.ToUpperInvariant()) {
                'HKLM' { 'HKEY_LOCAL_MACHINE' }
                'HKCU' { 'HKEY_CURRENT_USER' }
                'HKU'  { 'HKEY_USERS' }
                'HKCR' { 'HKEY_CLASSES_ROOT' }
                default { [string]$spec__.hive }
            }

            $enumerateSubKeys = $false
            if ($null -ne $spec__.enumerateSubKeys) { $enumerateSubKeys = [bool]$spec__.enumerateSubKeys }

            if ($enumerateSubKeys) {
                # Container keys such as ...\Uninstall hold one subkey per entry, so the
                # values of the parent key itself are meaningless.
                $subKeyNames = @()
                $parent = $null
                try {
                    $parent = $hiveRoot.OpenSubKey([string]$spec__.path, $false)
                    if ($parent) { $subKeyNames = @($parent.GetSubKeyNames()) }
                } catch {
                    $subKeyNames = @()
                } finally {
                    if ($parent) { $parent.Dispose() }
                }

                foreach ($subKeyName in ($subKeyNames | Sort-Object)) {
                    $childPath = ([string]$spec__.path) + '\' + $subKeyName
                    $values = @(Read-PomaceRegistryKeyValues -HiveRoot $hiveRoot -Path $childPath -Timestamp $timestamp)
                    if ($values.Count -eq 0) { continue }
                    [void]$keys.Add([ordered]@{
                        Path  = ($hiveLong + '\' + $childPath)
                        Value = @($values)
                    })
                }
                continue
            }

            $values = @(Read-PomaceRegistryKeyValues -HiveRoot $hiveRoot -Path ([string]$spec__.path) -Timestamp $timestamp)
            [void]$keys.Add([ordered]@{
                Path  = ($hiveLong + '\' + [string]$spec__.path)
                Value = @($values)
            })
        }

        $fileName = if ($spec.fileName) { [string]$spec.fileName } else { ([string]$Artifact.name) + '-registry.json' }
        $targetPath = Join-PomacePath -Base $outputDirectory -Child $fileName
        $record = @([ordered]@{
            Name = [string]$Artifact.name
            Keys = @($keys)
        })
        $null = Save-PomaceJsonFile -Path $targetPath -InputObject $record -Depth 12
        $hash = Get-PomaceFileHash -Path $targetPath -Algorithm $Context.HashAlgorithm
        $bytes += $hash.Bytes
        $collected++
        [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'collected' -SourcePath $targetPath `
            -RelativePath ($outputLiteral + '/' + $fileName) -LocalPath ($outputLiteral + '/' + $fileName) -Bytes $hash.Bytes -Hash $hash.Hash -Note 'generated')
    } catch {
        $failed++
        Write-PomaceLog -Message ("  {0}: machine keys failed: {1}" -f $Artifact.id, $_.Exception.Message) -Level WARNING
    }

    # --- per-user keys -----------------------------------------------------
    if ($spec.allUsers) {
        try {
            $usersMeta = $spec.allUsers
            $userOutput = if ($usersMeta.output) { [string]$usersMeta.output } else { [string]$spec.output }
            $userDirectory = Join-PomacePath -Base $Context.OutputRoot -Child $userOutput.Replace('/', '\')
            $null = New-PomaceDirectory -Path $userDirectory
            $userFile = if ($usersMeta.fileName) { [string]$usersMeta.fileName } else { ([string]$Artifact.name) + ' (Users)-registry.json' }
            $userTarget = Join-PomacePath -Base $userDirectory -Child $userFile

            $userKeys = New-Object System.Collections.ArrayList
            $sids = @()
            try { $sids = @([Microsoft.Win32.Registry]::Users.GetSubKeyNames()) } catch { $sids = @() }

            foreach ($sid in $sids) {
                if ($sid -match '_Classes$') { continue }
                foreach ($spec__ in @($spec.keys)) {
                    if ([string]$spec__.hive.ToUpperInvariant() -ne 'HKCU') { continue }
                    $relative = ('{0}\{1}' -f $sid, [string]$spec__.path)
                    $values = @(Read-PomaceRegistryKeyValues -HiveRoot ([Microsoft.Win32.Registry]::Users) -Path $relative -Timestamp $timestamp)
                    if ($values.Count -eq 0) { continue }
                    [void]$userKeys.Add([ordered]@{
                        Path  = ('HKEY_USERS\' + $relative)
                        Value = @($values)
                    })
                }
            }

            $record = @([ordered]@{
                Name = ([string]$Artifact.name + ' (Users)')
                Keys = @($userKeys)
            })
            $null = Save-PomaceJsonFile -Path $userTarget -InputObject $record -Depth 12
            $hash = Get-PomaceFileHash -Path $userTarget -Algorithm $Context.HashAlgorithm
            $bytes += $hash.Bytes
            $collected++
            [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'collected' -SourcePath $userTarget `
                -RelativePath ($userOutput.Replace('\', '/') + '/' + $userFile) -LocalPath ($userOutput.Replace('\', '/') + '/' + $userFile) -Bytes $hash.Bytes -Hash $hash.Hash -Note 'generated')
        } catch {
            $failed++
            Write-PomaceLog -Message ("  {0}: per-user keys failed: {1}" -f $Artifact.id, $_.Exception.Message) -Level WARNING
        }
    }

    $stopwatch.Stop()
    $status = if ($failed -eq 0) { 'ok' } elseif ($collected -eq 0) { 'failed' } else { 'partial' }
    return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status $status `
        -Collected $collected -Failed $failed -Bytes $bytes -DurationMs $stopwatch.ElapsedMilliseconds)
}
