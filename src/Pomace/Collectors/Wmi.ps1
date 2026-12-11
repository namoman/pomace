#Requires -Version 5.1
<#
.SYNOPSIS
    WMI/CIM artifact collector.
.DESCRIPTION
    Writes one file per WQL query in the CIDER '*-WMI.json' shape:
    [ { "Name", "@timestamp", "WQL", "Data": { "wmi_tmp_key": [ <property bag> ] } } ].

    Note: Win32_Product is deliberately not used anywhere in POMACE. Querying it makes
    the Windows Installer re-evaluate every installed package, which is slow and has side
    effects; installed software is read from the Uninstall registry keys instead.
#>

Set-StrictMode -Off

function ConvertFrom-PomaceCimInstance {
    <#
    .SYNOPSIS
        Flattens a CIM instance into an ordered property bag that survives JSON round-trip.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Instance
    )

    $bag = [ordered]@{}
    foreach ($property in $Instance.CimInstanceProperties) {
        $name = [string]$property.Name
        try {
            $value = $property.Value
        } catch {
            $value = $null
        }

        if ($null -eq $value) { $bag[$name] = $null; continue }
        if ($value -is [System.Management.ManagementObject]) { $bag[$name] = 'ManagementObject'; continue }
        if ($value -is [System.Collections.IEnumerable] -and -not ($value -is [string])) {
            $items = New-Object System.Collections.ArrayList
            foreach ($item in $value) {
                if ($null -eq $item) { [void]$items.Add($null) }
                elseif ($item -is [string] -or $item -is [ValueType]) { [void]$items.Add($item) }
                else { [void]$items.Add([string]$item) }
            }
            $bag[$name] = @($items)
            continue
        }
        if ($value -is [string] -or $value -is [ValueType]) { $bag[$name] = $value; continue }
        $bag[$name] = [string]$value
    }
    return $bag
}

function Invoke-PomaceWmiArtifact {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object] $Artifact,
        [Parameter(Mandatory = $true)][hashtable] $Context
    )

    $stopwatch = [System.Diagnostics.Stopwatch]::StartNew()
    $spec = $Artifact.wmi
    $category = [string]$Artifact.category
    $outputDirectory = Join-PomacePath -Base $Context.OutputRoot -Child ([string]$spec.output).Replace('/', '\')
    $outputLiteral = ([string]$spec.output).Replace('\', '/')
    $timestamp = Get-PomaceTimestamp
    $queries = @($spec.queries)

    if ($Context.DryRun) {
        Write-PomaceLog -Message ("  [dry-run] {0} : {1} WQL queries" -f $Artifact.id, $queries.Count) -Level INFO -Fields @{ artifact = $Artifact.id; event = 'dry-run' }
        return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status 'dry-run' -DurationMs $stopwatch.ElapsedMilliseconds)
    }

    $null = New-PomaceDirectory -Path $outputDirectory
    $collected = 0
    $failed = 0
    $bytes = 0L
    $messages = New-Object System.Collections.ArrayList

    foreach ($query in $queries) {
        $name = [string]$query.name
        $wql = [string]$query.wql
        $targetPath = Join-PomacePath -Base $outputDirectory -Child ($name + '-WMI.json')
        try {
            $instances = @()
            try {
                $instances = @(Get-CimInstance -Query $wql -ErrorAction Stop)
            } catch {
                # Some classes are absent or need a provider that is not registered.
                $instances = @()
                [void]$messages.Add(("{0}: {1}" -f $name, $_.Exception.Message))
            }

            $bags = New-Object System.Collections.ArrayList
            foreach ($instance in $instances) { [void]$bags.Add((ConvertFrom-PomaceCimInstance -Instance $instance)) }

            $record = @([ordered]@{
                Name         = $name
                '@timestamp' = $timestamp
                WQL          = $wql
                Data         = [ordered]@{ wmi_tmp_key = @($bags) }
            })
            $null = Save-PomaceJsonFile -Path $targetPath -InputObject $record -Depth 14
            $hash = Get-PomaceFileHash -Path $targetPath -Algorithm $Context.HashAlgorithm
            $bytes += $hash.Bytes
            $collected++
            [void](Add-PomaceFileEntry -ArtifactId $Artifact.id -Status 'collected' -SourcePath $targetPath `
                -RelativePath ($outputLiteral + '/' + $name + '-WMI.json') -LocalPath ($outputLiteral + '/' + $name + '-WMI.json') -Bytes $hash.Bytes -Hash $hash.Hash -Note $wql)
        } catch {
            $failed++
            [void]$messages.Add(("{0}: {1}" -f $name, $_.Exception.Message))
        }
    }

    foreach ($message in ($messages | Select-Object -First 5)) {
        Write-PomaceLog -Message ("  {0}: {1}" -f $Artifact.id, $message) -Level DEBUG
    }

    $stopwatch.Stop()
    $status = if ($failed -eq 0) { 'ok' } elseif ($collected -eq 0) { 'failed' } else { 'partial' }
    $errorText = if ($messages.Count -gt 0) { ($messages | Select-Object -First 3) -join '; ' } else { $null }
    return (Add-PomaceArtifactResult -ArtifactId $Artifact.id -Category $category -Status $status `
        -Collected $collected -Failed $failed -Bytes $bytes -DurationMs $stopwatch.ElapsedMilliseconds -Error $errorText)
}
