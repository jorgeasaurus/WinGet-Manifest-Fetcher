#Requires -Modules @{ ModuleName = 'Pester'; ModuleVersion = '5.0.0' }

# These tests parse real YAML text. Only the GitHub boundary is mocked.

BeforeAll {
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelper.ps1')
}

Describe 'Version ordering' {
    It 'orders <Name> from newest to oldest' -ForEach @(
        @{ Name = 'numeric parts'; Expected = @('1.10.0', '1.9.0', '1.2.0') }
        @{ Name = 'v prefixes'; Expected = @('2.0', 'v1.5', '1.0') }
        @{ Name = 'letter suffixes'; Expected = @('1.1.2x', '1.1.1', '1.1.1x', '1.1.1w') }
        @{ Name = 'commit suffixes'; Expected = @('1.2.70.1.gaa', '1.2.69.9.gff') }
        @{ Name = 'numbers beyond 64 bits'; Expected = @('100000000000000000000.1', '99999999999999999999.9') }
        @{ Name = 'different lengths'; Expected = @('1.0.1', '1.0', '1.0-hotfix') }
        @{ Name = 'prereleases after stable'; Expected = @('1.0', '0.9', '2.0-rc1', '2.0-beta') }
        @{ Name = 'nested packages last'; Expected = @('1.0', 'Insiders', 'CLI') }
        @{ Name = 'LTS labels as stable'; Expected = @('20.1-LTS', '18.0') }
    ) {
        $entries = @($Expected | Sort-Object | ForEach-Object { [PSCustomObject]@{ name = $_; type = 'dir' } })

        $actual = InModuleScope WinGetManifestFetcher -Parameters @{ Entries = $entries } {
            param($Entries)
            (Get-WingetSortedVersionEntry -Entry $Entries).name
        }

        $actual | Should -Be $Expected
    }

    It 'ignores files and the validation directory' {
        InModuleScope WinGetManifestFetcher {
            $entries = @(
                [PSCustomObject]@{ name = '.validation'; type = 'dir' }
                [PSCustomObject]@{ name = '9.0'; type = 'file' }
                [PSCustomObject]@{ name = '1.0'; type = 'dir' }
            )
            (Get-WingetSortedVersionEntry -Entry $entries).name | Should -Be '1.0'
        }
    }
}

Describe 'Manifest hydration' {
    BeforeEach {
        $script:files = @{
            'Test.App.installer.yaml' = @'
PackageIdentifier: Test.App
PackageVersion: 1.10
InstallerType: wix
ProductCode: '{ROOT}'
InstallerSwitches:
  Silent: /quiet
  Log: /log
Installers:
- Architecture: x64
  InstallerUrl: https://example.test/x64.msi
  InstallerSha256: AA
  InstallerSwitches:
    Silent: /qn
- Architecture: x86
  InstallerUrl: https://example.test/x86.msi
  InstallerSha256: BB
  ProductCode: '{X86}'
'@
            'Test.App.yaml' = "PackageIdentifier: Test.App`nDefaultLocale: de-DE"
            'Test.App.locale.de-DE.yaml' = "PackageName: Anwendung`nPublisher: Beispiel"
            'Test.App.locale.cs-CZ.yaml' = 'PackageName: Aplikace'
        }
        $script:failedUri = $null
        $script:versions = @('1.10', '1.9')
        $script:failedVersion = $null
        Mock Get-CacheItem { $null } -ModuleName WinGetManifestFetcher
        Mock Set-CacheItem -ModuleName WinGetManifestFetcher
        Mock Get-WingetPackageVersionEntry {
            $script:versions | ForEach-Object { [PSCustomObject]@{ name = $_; type = 'dir' } }
        } -ModuleName WinGetManifestFetcher
        Mock Get-GitHubContent {
            if ($Path -like "*/$script:failedVersion") {
                throw [System.Net.WebException]::new('API rate limit exceeded')
            }
            [PSCustomObject]@{
                Entries = @($script:files.Keys | Sort-Object | ForEach-Object { [PSCustomObject]@{ name = $_; download_url = $_ } })
            }
        } -ModuleName WinGetManifestFetcher
        Mock Invoke-RestMethod {
            if ("$Uri" -eq $script:failedUri) { throw 'temporary failure' }
            $script:files["$Uri"]
        } -ModuleName WinGetManifestFetcher
    }

    It 'keeps an unquoted version as its exact text' {
        $result = Get-LatestWingetVersion Test.App

        $result.PackageVersion | Should -BeOfType [string]
        $result.PackageVersion | Should -BeExactly '1.10'
    }

    It 'reads metadata from the default locale when en-US is absent' {
        $result = Get-LatestWingetVersion Test.App

        $result.PackageName | Should -Be 'Anwendung'
        $result.Publisher | Should -Be 'Beispiel'
    }

    It 'merges sparse en-US overrides on top of DefaultLocale metadata' {
        $script:files['Test.App.locale.de-DE.yaml'] = @"
PackageName: Anwendung
Publisher: Beispiel
License: MIT
ShortDescription: Deutsche Beschreibung
Tags:
- utility
"@
        $script:files['Test.App.locale.en-US.yaml'] = @"
PackageName: Application
ShortDescription: English description
"@

        $result = Get-LatestWingetVersion Test.App

        $result.PackageName | Should -Be 'Application'
        $result.ShortDescription | Should -Be 'English description'
        $result.Publisher | Should -Be 'Beispiel'
        $result.License | Should -Be 'MIT'
        $result.Tags | Should -Be @('utility')
    }

    It 'parses singleton manifests when no installer.yaml exists' {
        $script:files = @{
            'Test.App.yaml' = @'
PackageIdentifier: Test.App
PackageVersion: 1.10
PackageName: Singleton App
Publisher: Singleton Publisher
License: MIT
ShortDescription: Single file manifest
InstallerType: exe
InstallerSwitches:
  Silent: /S
Installers:
- Architecture: x64
  InstallerUrl: https://example.test/singleton-x64.exe
  InstallerSha256: AABBCC
ManifestType: singleton
ManifestVersion: 1.6.0
'@
        }

        $result = Get-LatestWingetVersion Test.App

        $result.PackageIdentifier | Should -Be 'Test.App'
        $result.PackageVersion | Should -BeExactly '1.10'
        $result.PackageName | Should -Be 'Singleton App'
        $result.Publisher | Should -Be 'Singleton Publisher'
        $result.License | Should -Be 'MIT'
        $result.ShortDescription | Should -Be 'Single file manifest'
        $result.Installers | Should -HaveCount 1
        $result.Installers[0].InstallerType | Should -Be 'exe'
        $result.Installers[0].InstallerUrl | Should -Be 'https://example.test/singleton-x64.exe'
        $result.Installers[0].InstallerSwitches['Silent'] | Should -Be '/S'
        Should -Invoke Invoke-RestMethod -Times 1 -Exactly -ModuleName WinGetManifestFetcher
    }

    It 'falls back to an older version when the newest version only has a non-singleton version manifest' {
        Mock Get-GitHubContent {
            param($Path)
            if ($Path -like '*/1.10') {
                return [PSCustomObject]@{
                    Entries = @(
                        [PSCustomObject]@{ name = 'Test.App.yaml'; download_url = 'v1.10/Test.App.yaml' }
                    )
                }
            }
            [PSCustomObject]@{
                Entries = @(
                    [PSCustomObject]@{ name = 'Test.App.installer.yaml'; download_url = 'v1.9/Test.App.installer.yaml' }
                )
            }
        } -ModuleName WinGetManifestFetcher
        $script:files['v1.10/Test.App.yaml'] = "PackageIdentifier: Test.App`nPackageVersion: 1.10`nDefaultLocale: en-US`nManifestType: version"
        $script:files['v1.9/Test.App.installer.yaml'] = @'
PackageIdentifier: Test.App
PackageVersion: 1.9
Installers:
- Architecture: x64
  InstallerUrl: https://example.test/v1.9.exe
  InstallerSha256: DD
'@

        $result = Get-LatestWingetVersion Test.App

        $result.PackageVersion | Should -BeExactly '1.9'
        $result.Installers | Should -HaveCount 1
        $result.Installers[0].InstallerUrl | Should -Be 'https://example.test/v1.9.exe'
    }

    It 'inherits ProductCode and merges switches from the manifest root' {
        $result = Get-LatestWingetVersion Test.App

        $result.Installers.ProductCode | Should -Be @('{ROOT}', '{X86}')
        $result.Installers[0].InstallerSwitches.Silent | Should -Be '/qn'
        $result.Installers[0].InstallerSwitches.Log | Should -Be '/log'
        $result.Installers[1].InstallerSwitches.Silent | Should -Be '/quiet'
    }

    It 'fails after one request instead of returning an older version' {
        $script:versions = 1..50 | ForEach-Object { "$_.0" }
        $script:failedVersion = '50.0'

        { Get-LatestWingetVersion Test.App -WarningAction SilentlyContinue } | Should -Throw '*rate limit*'

        Should -Invoke Get-GitHubContent -Times 1 -Exactly -ModuleName WinGetManifestFetcher
        Should -Invoke Set-CacheItem -Times 0 -Exactly -ModuleName WinGetManifestFetcher
    }

    It 'does not return another search match after a <Stage> failure' -ForEach @(
        @{ Stage = 'package lookup' }
        @{ Stage = 'version directory' }
        @{ Stage = 'manifest download' }
    ) {
        Mock Resolve-WingetPackage {
            foreach ($name in 'First', 'Second') {
                [PSCustomObject]@{ Publisher = 'Test'; Package = $name; PackageId = "Test.$name"; Path = "manifests/t/Test/$name" }
            }
        } -ModuleName WinGetManifestFetcher
        switch ($Stage) {
            'package lookup' {
                Mock Get-WingetPackageVersionEntry { throw 'temporary failure' } -ModuleName WinGetManifestFetcher -ParameterFilter { $Path -like '*/First' }
            }
            'version directory' {
                Mock Get-GitHubContent { throw 'temporary failure' } -ModuleName WinGetManifestFetcher -ParameterFilter { $Path -like '*/First/*' }
            }
            'manifest download' { $script:failedUri = 'Test.App.installer.yaml' }
        }

        { Get-LatestWingetVersion 'Some App' } | Should -Throw '*temporary failure*'

        Should -Invoke Get-WingetPackageVersionEntry -Times 0 -Exactly -ModuleName WinGetManifestFetcher -ParameterFilter { $Path -like '*/Second' }
        Should -Invoke Set-CacheItem -Times 0 -Exactly -ModuleName WinGetManifestFetcher
    }

    It 'warns and does not cache when <File> cannot be read' -ForEach @(
        @{ File = 'Test.App.yaml' }
        @{ File = 'Test.App.locale.de-DE.yaml' }
    ) {
        $script:files.Remove('Test.App.locale.cs-CZ.yaml')
        $script:failedUri = $File

        $result = Get-LatestWingetVersion Test.App -WarningVariable warnings -WarningAction SilentlyContinue

        $result.Installers | Should -HaveCount 2
        $warnings | Should -BeLike "*incomplete*$File*"
        Should -Invoke Set-CacheItem -Times 0 -Exactly -ModuleName WinGetManifestFetcher
    }
}

Describe 'Broad search ranking' {
    It 'tries an exact name match before related packages' {
        $env:GITHUB_TOKEN = if ($env:GITHUB_TOKEN) { $env:GITHUB_TOKEN } else { $removeToken = $true; 'test-token' }
        try {
            Mock Invoke-WingetGitHubRequest {
                [PSCustomObject]@{
                    total_count = 2
                    items = @(
                        [PSCustomObject]@{ path = 'manifests/m/Microsoft/VisualStudioCode/Insiders/1.0/a.yaml' }
                        [PSCustomObject]@{ path = 'manifests/m/Microsoft/VisualStudioCode/1.0/a.yaml' }
                    )
                }
            } -ModuleName WinGetManifestFetcher

            $result = InModuleScope WinGetManifestFetcher { Search-WingetPackage -App 'Visual Studio Code' }

            $result.PackageId | Should -Be @('Microsoft.VisualStudioCode', 'Microsoft.VisualStudioCode.Insiders')
        } finally {
            if ($removeToken) { Remove-Item Env:GITHUB_TOKEN }
        }
    }
}

Describe 'Import without a home directory' {
    It 'disables caching instead of failing' {
        InModuleScope WinGetManifestFetcher {
            $directory = $script:CacheDirectory
            $enabled = $script:CacheEnabled
            try {
                $script:CacheDirectory = $null
                $script:CacheEnabled = $false
                { Set-WingetManifestCacheEnabled -Enabled $true -ErrorAction Stop } | Should -Throw '*user cache directory*'
                $script:CacheEnabled | Should -BeFalse
            } finally {
                $script:CacheDirectory = $directory
                $script:CacheEnabled = $enabled
            }
        }
    }
}
