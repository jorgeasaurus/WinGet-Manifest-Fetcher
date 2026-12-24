@{
    RootModule = 'WinGetManifestFetcher.psm1'
    ModuleVersion = '1.7.0'
    GUID = 'a7d2e4f8-9b3c-4d5e-8f1a-2c3b4a5d6e7f'
    Author = 'WinGet Manifest Fetcher Contributors'
    CompanyName = 'Jorgeasaurus'
    Copyright = '(c) 2026 WinGet Manifest Fetcher Contributors. All rights reserved.'
    Description = 'Retrieves installer information from the microsoft/winget-pkgs repository without requiring the WinGet client.'
    PowerShellVersion = '5.1'

    RequiredModules = @(
        @{ ModuleName = 'powershell-yaml'; ModuleVersion = '0.4.0' }
    )

    FunctionsToExport = @(
        'Get-LatestWingetVersion'
        'Get-WingetPackagesByPublisher'
        'Save-WingetInstaller'
        'Clear-WingetManifestCache'
        'Get-WingetManifestCacheInfo'
        'Set-WingetManifestCacheEnabled'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @()

    PrivateData = @{
        PSData = @{
            Tags = @(
                'WinGet'
                'PackageManager'
                'Manifest'
                'GitHub'
                'Installer'
                'Windows'
                'PSEdition_Desktop'
                'PSEdition_Core'
            )
            LicenseUri = 'https://github.com/jorgeasaurus/WinGet-Manifest-Fetcher/blob/main/LICENSE'
            ProjectUri = 'https://github.com/jorgeasaurus/WinGet-Manifest-Fetcher'
            ReleaseNotes = @'
## Version 1.7.0
- Report network and rate-limit errors instead of returning an older version
- Order versions with the WinGet client's rules, including v prefixes and suffixes
- Stop skipping stable versions that contain letters such as x
- Return the newest prerelease when a package has no stable version
- Read metadata when the default locale is not en-US
- Inherit ProductCode and merge InstallerSwitches from the manifest root
- Explain how to find an identifier when a display name is not found
- Fall back to a direct download when BITS fails, and correct saved file names
- Import without a home directory
'@
        }
    }
}
