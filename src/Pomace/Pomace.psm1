#Requires -Version 5.1
<#
    POMACE root module.

    Load order matters: Common.ps1 defines the version constants and the primitives that
    every other file uses, and Engine.ps1 must be last because it dispatches to every
    collector.
#>

Set-StrictMode -Off

$script:PomaceModuleRoot = $PSScriptRoot
try {
    $script:PomaceRepositoryRoot = (Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '..\..')).Path
} catch {
    $script:PomaceRepositoryRoot = $PSScriptRoot
}

$script:PomaceSourceFiles = @(
    'Core\Common.ps1'
    'Core\Logging.ps1'
    'Core\State.ps1'
    'Core\Hash.ps1'
    'Core\Resolver.ps1'
    'Core\Command.ps1'
    'Core\Catalog.ps1'
    'Core\Ntfs.ps1'
    'Core\Vss.ps1'
    'Core\Archive.ps1'
    'Core\Verify.ps1'
    'Collectors\File.ps1'
    'Collectors\Command.ps1'
    'Collectors\Tasks.ps1'
    'Collectors\Registry.ps1'
    'Collectors\Wmi.ps1'
    'Collectors\Tool.ps1'
    'Collectors\NtfsCollector.ps1'
    'Collectors\Process.ps1'
    'Core\Engine.ps1'
)

foreach ($relative in $script:PomaceSourceFiles) {
    $full = Join-Path $PSScriptRoot $relative
    if (-not (Test-Path -LiteralPath $full)) { throw "POMACE module file missing: $full" }
    . $full
}

$script:PomacePublicFunctions = @(
    # orchestration
    'Invoke-PomaceCollection'
    'Test-PomaceCollection'
    'Get-PomaceCollectionInventory'
    'Get-PomaceArtifactResult'
    # catalog
    'Get-PomaceCatalog'
    'Get-PomaceProfile'
    'Get-PomaceCatalogPath'
    'Select-PomaceArtifact'
    'Test-PomaceCatalog'
    'Test-PomaceProfileCatalog'
    # environment
    'Get-PomaceFileVersionInfo'
    'Get-PomaceSystemVolume'
    'Get-PomaceVolumeList'
    'Get-PomaceSessionName'
    'Test-PomaceElevated'
    'Test-PomaceVssAvailable'
    # primitives (exposed for tests and for reuse in other tooling)
    'ConvertFrom-PomaceBytes'
    'Get-PomaceConsoleCodePage'
    'Get-PomaceFileHash'
    'Copy-PomaceFileHashed'
    'Invoke-PomaceNative'
    'Resolve-PomacePathTemplate'
    'Get-PomaceFilesUnder'
    'Test-PomaceIncludeFilter'
    'ConvertTo-PomaceArgumentString'
    'Find-PomaceTool'
    'ConvertFrom-PomaceSchtasksOutput'
    'Test-PomaceReparsePoint'
    'New-PomaceCommandArtifact'
    'Save-PomaceJsonFile'
    # ntfs
    'Read-PomaceNtfsBootInfo'
    'Get-PomaceNtfsRunlist'
    'Get-PomaceNtfsRecordAttribute'
    'Get-PomaceNtfsDataRuns'
    'Get-PomaceNtfsVolumeOffset'
    'Export-PomaceNtfsSystemFile'
    # packaging
    'New-PomaceArchive'
    'New-PomaceEncryptedArchive'
    'Get-PomaceArchiveDigest'
    'Get-PomaceSevenZip'
    # logging
    'Write-PomaceLog'
)

Export-ModuleMember -Function $script:PomacePublicFunctions
