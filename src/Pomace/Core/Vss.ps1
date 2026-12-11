#Requires -Version 5.1
<#
.SYNOPSIS
    Volume Shadow Copy support.
.DESCRIPTION
    VSS is the safe way to capture files that are exclusively locked (WMI repository,
    BITS database, some AV logs) and to get a consistent point-in-time view. Creating a
    shadow copy requires elevation and the Volume Shadow Copy service to be running;
    both conditions are checked before anything is attempted.
#>

Set-StrictMode -Off

function Test-PomaceVssAvailable {
    <#
    .SYNOPSIS
        True when a shadow copy can plausibly be created.
    #>
    [CmdletBinding()]
    [OutputType([bool])]
    param()

    if (-not (Test-PomaceElevated)) { return $false }
    try {
        $service = Get-Service -Name 'VSS' -ErrorAction Stop
        if ($service.Status -ne 'Running') { return $false }
    } catch {
        return $false
    }
    try {
        $null = Get-CimInstance -ClassName Win32_ShadowCopy -ErrorAction Stop
        return $true
    } catch {
        return $false
    }
}

function New-PomaceShadowCopy {
    <#
    .SYNOPSIS
        Creates one client-accessible shadow copy per volume.
    .OUTPUTS
        Array of objects: Volume, ShadowId, DeviceObject, Root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string[]] $Volumes
    )

    $created = New-Object System.Collections.ArrayList

    foreach ($volume in $Volumes) {
        $volumeRoot = if ($volume.EndsWith('\')) { $volume } else { $volume + '\' }
        try {
            $response = Invoke-CimMethod -ClassName Win32_ShadowCopy -MethodName Create -Arguments @{
                Volume  = $volumeRoot
                Context = 'ClientAccessible'
            } -ErrorAction Stop

            if ($null -eq $response -or $response.ReturnValue -ne 0) {
                Write-PomaceLog -Message ("Shadow copy creation failed for {0} (return value {1})" -f $volumeRoot, $response.ReturnValue) -Level WARNING
                continue
            }

            $shadowId = $response.ShadowID
            $shadow = Get-CimInstance -ClassName Win32_ShadowCopy -Filter ("ID='{0}'" -f $shadowId) -ErrorAction Stop
            $deviceObject = [string]$shadow.DeviceObject
            $root = '\\?\GLOBALROOT' + $deviceObject + '\'

            $entry = [pscustomobject]@{
                Volume       = $volume.TrimEnd('\')
                ShadowId     = $shadowId
                DeviceObject = $deviceObject
                Root         = $root
            }
            [void]$created.Add($entry)
            if ($script:Run) { $script:Run.VssRoots[$volume.TrimEnd('\')] = $root }
            Write-PomaceLog -Message ("Created shadow copy for {0} -> {1}" -f $volumeRoot, $deviceObject) -Level INFO
        } catch {
            Write-PomaceLog -Message ("Shadow copy for {0} failed: {1}" -f $volumeRoot, $_.Exception.Message) -Level WARNING
        }
    }

    return @($created)
}

function Remove-PomaceShadowCopy {
    <#
    .SYNOPSIS
        Deletes shadow copies created by this run. Never touches pre-existing snapshots.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyCollection()][object[]] $ShadowCopies = @()
    )

    foreach ($copy in $ShadowCopies) {
        try {
            $instance = Get-CimInstance -ClassName Win32_ShadowCopy -Filter ("ID='{0}'" -f $copy.ShadowId) -ErrorAction Stop
            $response = Invoke-CimMethod -InputObject $instance -MethodName Delete -ErrorAction Stop
            if ($response.ReturnValue -eq 0) {
                Write-PomaceLog -Message ("Removed shadow copy {0}" -f $copy.DeviceObject) -Level INFO
            } else {
                Write-PomaceLog -Message ("Removing shadow copy {0} returned {1}" -f $copy.DeviceObject, $response.ReturnValue) -Level WARNING
            }
        } catch {
            Write-PomaceLog -Message ("Could not remove shadow copy {0}: {1}" -f $copy.ShadowId, $_.Exception.Message) -Level WARNING
        }
    }
}

function ConvertTo-PomaceVssPath {
    <#
    .SYNOPSIS
        Rewrites C:\Windows\... to the shadow copy root for drive C:.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory = $true)][string] $Path,
        [hashtable] $VssRoots
    )

    if (-not $VssRoots -or $VssRoots.Count -eq 0) { return $Path }
    if ($Path -notmatch '^([A-Za-z]):(.*)$') { return $Path }

    $drive = $Matches[1].ToUpperInvariant() + ':'
    if (-not $VssRoots.ContainsKey($drive)) { return $Path }
    $root = $VssRoots[$drive].TrimEnd('\')
    return $root + $Matches[2]
}
