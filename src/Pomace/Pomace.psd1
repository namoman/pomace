@{
    RootModule        = 'Pomace.psm1'
    ModuleVersion     = '0.1.0'
    GUID              = '3f7c1a52-9b1e-4f0d-8c2a-6d5b7e9a1c34'
    Author            = 'POMACE contributors'
    CompanyName       = 'POMACE'
    Copyright         = '(c) POMACE contributors. Apache-2.0.'
    Description       = 'POMACE is an open-source, CIDER-compatible Windows forensic collection toolkit: a data-driven artifact catalog, a PowerShell 5.1 collector, and verification tooling.'
    PowerShellVersion = '5.1'
    CompatiblePSEditions = @('Desktop', 'Core')

    FunctionsToExport = @(
        'Invoke-PomaceCollection'
        'Test-PomaceCollection'
        'Get-PomaceCollectionInventory'
        'Get-PomaceArtifactResult'
        'Get-PomaceCatalog'
        'Get-PomaceProfile'
        'Get-PomaceCatalogPath'
        'Select-PomaceArtifact'
        'Test-PomaceCatalog'
        'Test-PomaceProfileCatalog'
        'Get-PomaceFileVersionInfo'
        'Get-PomaceSystemVolume'
        'Get-PomaceVolumeList'
        'Get-PomaceSessionName'
        'Test-PomaceElevated'
        'Test-PomaceVssAvailable'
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
        'Read-PomaceNtfsBootInfo'
        'Get-PomaceNtfsRunlist'
        'Get-PomaceNtfsRecordAttribute'
        'Get-PomaceNtfsDataRuns'
        'Get-PomaceNtfsVolumeOffset'
        'Export-PomaceNtfsSystemFile'
        'New-PomaceArchive'
        'New-PomaceEncryptedArchive'
        'Get-PomaceArchiveDigest'
        'Get-PomaceSevenZip'
        'Write-PomaceLog'
    )

    CmdletsToExport   = @()
    VariablesToExport = @()
    AliasesToExport   = @()

    PrivateData = @{
        PSData = @{
            Tags         = @('DFIR', 'forensics', 'incident-response', 'triage', 'collection', 'windows', 'CIDER', 'hollows-hunter')
            LicenseUri   = 'https://www.apache.org/licenses/LICENSE-2.0'
            ProjectUri   = 'https://github.com/namoman/pomace'
            ReleaseNotes = 'Initial public shape: artifact catalog, file/command/registry/WMI/tasks/tool/NTFS/process collectors, manifest and verification.'
        }
    }
}
