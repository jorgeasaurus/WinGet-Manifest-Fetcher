#Requires -Version 5.1
#Requires -Module Pester

BeforeAll {
    # Load test helper to properly import the module
    . (Join-Path (Split-Path -Parent $PSScriptRoot) 'TestHelper.ps1')
    
    # Store original cache settings and set up test environment
    InModuleScope WinGetManifestFetcher {
        $script:originalCacheEnabled = $script:CacheEnabled
        $script:originalCacheDirectory = $script:CacheDirectory
        $script:originalCacheExpirationMinutes = $script:CacheExpirationMinutes
        
        # Set up test cache directory
        $script:testCacheDirectory = Join-Path -Path $TestDrive -ChildPath "TestCache"
        New-Item -ItemType Directory -Path $script:testCacheDirectory -Force | Out-Null
        
        # Override cache directory for tests
        $script:CacheDirectory = $script:testCacheDirectory
        $script:CacheEnabled = $true
    }

    # Mirror module-scope values into test scope for use outside InModuleScope
    $script:testCacheDirectory = InModuleScope WinGetManifestFetcher { $script:testCacheDirectory }
    $script:CacheVersion = InModuleScope WinGetManifestFetcher { $script:CacheVersion }
    $script:CacheExpirationMinutes = InModuleScope WinGetManifestFetcher { $script:CacheExpirationMinutes }
}

AfterAll {
    # Restore original cache settings
    InModuleScope WinGetManifestFetcher {
        if ($script:originalCacheEnabled -ne $null) {
            $script:CacheEnabled = $script:originalCacheEnabled
        }
        if ($script:originalCacheDirectory) {
            $script:CacheDirectory = $script:originalCacheDirectory
        }
        if ($script:originalCacheExpirationMinutes) {
            $script:CacheExpirationMinutes = $script:originalCacheExpirationMinutes
        }
    }
    
    # Clean up test cache directory
    if ($script:testCacheDirectory -and (Test-Path -Path $script:testCacheDirectory)) {
        Remove-Item -Path $script:testCacheDirectory -Recurse -Force
    }
}

Describe "Get-CacheItem" {
    BeforeEach {
        # Clear test cache
        InModuleScope WinGetManifestFetcher {
            if ($script:CacheDirectory -and (Test-Path $script:CacheDirectory)) {
                Get-ChildItem -Path $script:CacheDirectory -Filter "*.json" -ErrorAction SilentlyContinue | Remove-Item -Force
            }
        }
    }
    
    Context "When cache is disabled" {
        It "Should return null when cache is disabled" {
            InModuleScope WinGetManifestFetcher {
                $script:CacheEnabled = $false
                $result = Get-CacheItem -Key "test_key"
                $result | Should -BeNullOrEmpty
                $script:CacheEnabled = $true
            }
        }
    }
    
    Context "When cache item does not exist" {
        It "Should return null for non-existent cache key" {
            InModuleScope WinGetManifestFetcher {
                $result = Get-CacheItem -Key "non_existent_key"
                $result | Should -BeNullOrEmpty
            }
        }
    }
    
    Context "When cache item exists" {
        It "Should return cached data for valid unexpired item" {
            InModuleScope WinGetManifestFetcher {
                # Create test cache item
                $testData = @{ Name = "Test"; Value = 123 }
                $cacheEntry = @{
                    Version = $script:CacheVersion
                    Timestamp = (Get-Date).ToString('o')
                    Data = $testData
                }
                $cacheFile = Join-Path -Path $script:CacheDirectory -ChildPath "test_key.json"
                $cacheEntry | ConvertTo-Json -Depth 10 | Out-File -FilePath $cacheFile -Force
                
                # Retrieve cache item
                $result = Get-CacheItem -Key "test_key"
                $result | Should -Not -BeNullOrEmpty
                $result.Name | Should -Be "Test"
                $result.Value | Should -Be 123
            }
        }
        
        It "Should return null for expired cache item" {
            InModuleScope WinGetManifestFetcher {
                # Create expired cache item
                $testData = @{ Name = "Test"; Value = 123 }
                $cacheEntry = @{
                    Version = $script:CacheVersion
                    Timestamp = (Get-Date).AddMinutes(-120).ToString('o')  # 2 hours old
                    Data = $testData
                }
                $cacheFile = Join-Path -Path $script:CacheDirectory -ChildPath "expired_key.json"
                $cacheEntry | ConvertTo-Json -Depth 10 | Out-File -FilePath $cacheFile -Force
                
                # Retrieve cache item (should be null due to expiration)
                $result = Get-CacheItem -Key "expired_key" -ExpirationMinutes 60
                $result | Should -BeNullOrEmpty
                
                # File should be deleted
                Test-Path -Path $cacheFile | Should -BeFalse
            }
        }
        
        It "Should return null for cache item with wrong version" {
            InModuleScope WinGetManifestFetcher {
                # Create cache item with wrong version
                $testData = @{ Name = "Test"; Value = 123 }
                $cacheEntry = @{
                    Version = "0.1"  # Wrong version
                    Timestamp = (Get-Date).ToString('o')
                    Data = $testData
                }
                $cacheFile = Join-Path -Path $script:CacheDirectory -ChildPath "wrong_version_key.json"
                $cacheEntry | ConvertTo-Json -Depth 10 | Out-File -FilePath $cacheFile -Force
                
                # Retrieve cache item
                $result = Get-CacheItem -Key "wrong_version_key"
                $result | Should -BeNullOrEmpty
                
                # File should be deleted
                Test-Path -LiteralPath $cacheFile | Should -BeFalse
            }
        }

        It "Should preserve Hashtable types for InstallerSwitches and Dependencies across JSON round-trip" {
            InModuleScope WinGetManifestFetcher {
                $package = [PSCustomObject]@{
                    PackageIdentifier = 'Test.Package'
                    PackageVersion    = '1.0.0'
                    Installers        = @(
                        [PSCustomObject]@{
                            Architecture      = 'x64'
                            InstallerSwitches = @{
                                Silent = '/qn'
                                Custom = '/NORESTART'
                            }
                            Dependencies      = @{
                                PackageDependencies = @(
                                    @{
                                        PackageIdentifier = 'Microsoft.VCRedist.2015+.x64'
                                        MinimumVersion    = '14.0.0'
                                    }
                                )
                                WindowsFeatures     = @('VirtualMachinePlatform')
                            }
                        }
                    )
                }

                Set-CacheItem -Key 'hashtable_roundtrip' -Data $package
                $cached = Get-CacheItem -Key 'hashtable_roundtrip'

                $cached | Should -BeOfType [PSCustomObject]
                $cached.Installers[0].InstallerSwitches | Should -BeOfType [Hashtable]
                $cached.Installers[0].InstallerSwitches['Silent'] | Should -Be '/qn'
                $cached.Installers[0].InstallerSwitches.Keys | Should -Contain 'Custom'
                $cached.Installers[0].Dependencies | Should -BeOfType [Hashtable]
                $cached.Installers[0].Dependencies['PackageDependencies'][0] | Should -BeOfType [Hashtable]
                $cached.Installers[0].Dependencies['PackageDependencies'][0]['PackageIdentifier'] | Should -Be 'Microsoft.VCRedist.2015+.x64'
            }
        }

        It "Should restore InstallerSwitches and Dependencies as Hashtables for legacy cache files without HashtablePaths" {
            InModuleScope WinGetManifestFetcher {
                $legacyEntry = @{
                    Version   = $script:CacheVersion
                    Timestamp = (Get-Date).ToString('o')
                    Data      = [PSCustomObject]@{
                        PackageIdentifier = 'Legacy.Package'
                        Installers        = @(
                            [PSCustomObject]@{
                                Architecture      = 'x64'
                                InstallerSwitches = @{ Silent = '/S' }
                                Dependencies      = @{
                                    PackageDependencies = @(@{ PackageIdentifier = 'Dep.One' })
                                }
                            }
                        )
                    }
                }
                $cacheFile = Join-Path -Path $script:CacheDirectory -ChildPath 'legacy_hashtables.json'
                $legacyEntry | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $cacheFile -Encoding UTF8

                $cached = Get-CacheItem -Key 'legacy_hashtables'

                $cached.Installers[0].InstallerSwitches | Should -BeOfType [Hashtable]
                $cached.Installers[0].InstallerSwitches['Silent'] | Should -Be '/S'
                $cached.Installers[0].Dependencies | Should -BeOfType [Hashtable]
                $cached.Installers[0].Dependencies['PackageDependencies'][0] | Should -BeOfType [Hashtable]
                $cached.Installers[0].Dependencies['PackageDependencies'][0]['PackageIdentifier'] | Should -Be 'Dep.One'
            }
        }

        It "Should restore Hashtables when single-element arrays are collapsed by Windows PowerShell 5.1 ConvertTo-Json" {
            InModuleScope WinGetManifestFetcher {
                $collapsedJson = @"
{
  "Version": "$($script:CacheVersion)",
  "Timestamp": "$((Get-Date).ToString('o'))",
  "HashtablePaths": [
    "`$/Installers/0/InstallerSwitches",
    "`$/Installers/0/Dependencies",
    "`$/Installers/0/Dependencies/PackageDependencies/0"
  ],
  "Data": {
    "PackageIdentifier": "Collapsed.Package",
    "Installers": {
      "Architecture": "x64",
      "InstallerSwitches": {
        "Silent": "/S"
      },
      "Dependencies": {
        "PackageDependencies": {
          "PackageIdentifier": "Dep.Collapsed"
        }
      }
    }
  }
}
"@
                $cacheFile = Join-Path -Path $script:CacheDirectory -ChildPath 'collapsed_arrays.json'
                Set-Content -LiteralPath $cacheFile -Value $collapsedJson -Encoding UTF8

                $cached = Get-CacheItem -Key 'collapsed_arrays'

                $cached.Installers.InstallerSwitches | Should -BeOfType [Hashtable]
                $cached.Installers.InstallerSwitches['Silent'] | Should -Be '/S'
                $cached.Installers.Dependencies | Should -BeOfType [Hashtable]
                $cached.Installers.Dependencies['PackageDependencies'][0] | Should -BeOfType [Hashtable]
                $cached.Installers.Dependencies['PackageDependencies'][0]['PackageIdentifier'] | Should -Be 'Dep.Collapsed'
            }
        }

        It "Should work when CacheDirectory contains wildcard bracket characters" {
            InModuleScope WinGetManifestFetcher {
                $previousDir = $script:CacheDirectory
                $wildcardDir = Join-Path -Path $TestDrive -ChildPath 'Cache[Wildcard]'
                $null = New-Item -ItemType Directory -Path $wildcardDir -Force
                try {
                    $script:CacheDirectory = $wildcardDir
                    Set-CacheItem -Key 'bracket_key' -Data ([PSCustomObject]@{ Name = 'Literal'; Switches = @{ Silent = '/S' } })

                    $hit = Get-CacheItem -Key 'bracket_key'
                    $hit | Should -Not -BeNullOrEmpty
                    $hit.Name | Should -Be 'Literal'
                    $hit.Switches | Should -BeOfType [Hashtable]
                    $hit.Switches['Silent'] | Should -Be '/S'

                    $info = Get-WingetManifestCacheInfo
                    $info.ItemCount | Should -Be 1

                    Clear-WingetManifestCache -Force
                    (Get-WingetManifestCacheInfo).ItemCount | Should -Be 0
                } finally {
                    $script:CacheDirectory = $previousDir
                    Remove-Item -LiteralPath $wildcardDir -Recurse -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }
}

Describe "Set-CacheItem" {
    BeforeEach {
        # Clear test cache
        InModuleScope WinGetManifestFetcher {
            Get-ChildItem -Path $script:CacheDirectory -Filter "*.json" -ErrorAction SilentlyContinue | Remove-Item -Force
        }
    }
    
    Context "When cache is disabled" {
        It "Should not create cache file when cache is disabled" {
            InModuleScope WinGetManifestFetcher {
                $script:CacheEnabled = $false
                $testData = @{ Name = "Test"; Value = 123 }
                Set-CacheItem -Key "test_key" -Data $testData
                
                $cacheFile = Join-Path -Path $script:CacheDirectory -ChildPath "test_key.json"
                Test-Path -Path $cacheFile | Should -BeFalse
                
                $script:CacheEnabled = $true
            }
        }
    }
    
    Context "When cache is enabled" {
        It "Should create cache file with correct structure" {
            InModuleScope WinGetManifestFetcher {
                $testData = @{ Name = "Test"; Value = 123 }
                Set-CacheItem -Key "test_key" -Data $testData
                
                $cacheFile = Join-Path -Path $script:CacheDirectory -ChildPath "test_key.json"
                Test-Path -Path $cacheFile | Should -BeTrue
                
                $content = Get-Content -Path $cacheFile -Raw | ConvertFrom-Json
                $content.Version | Should -Be $script:CacheVersion
                $content.Timestamp | Should -Not -BeNullOrEmpty
                $content.Data.Name | Should -Be "Test"
                $content.Data.Value | Should -Be 123
            }
        }
        
        It "Should overwrite existing cache file" {
            InModuleScope WinGetManifestFetcher {
                # Create initial cache item
                $testData1 = @{ Name = "Test1"; Value = 123 }
                Set-CacheItem -Key "test_key" -Data $testData1
                
                # Overwrite with new data
                $testData2 = @{ Name = "Test2"; Value = 456 }
                Set-CacheItem -Key "test_key" -Data $testData2
                
                # Verify new data
                $cacheFile = Join-Path -Path $script:CacheDirectory -ChildPath "test_key.json"
                $content = Get-Content -Path $cacheFile -Raw | ConvertFrom-Json
                $content.Data.Name | Should -Be "Test2"
                $content.Data.Value | Should -Be 456
            }
        }

        It "Should preserve the old entry until an atomic replacement commits" {
            InModuleScope WinGetManifestFetcher {
                Set-CacheItem -Key 'test_key' -Data @{ Name = 'Old'; Value = 1 }
                $cacheFile = Join-Path $script:CacheDirectory 'test_key.json'

                Mock Complete-WingetAtomicFileWrite {
                    param($TemporaryPath, $DestinationPath)
                    $script:observedFinal = (Get-Content -LiteralPath $DestinationPath -Raw | ConvertFrom-Json).Data.Name
                    $script:observedTemporary = (Get-Content -LiteralPath $TemporaryPath -Raw | ConvertFrom-Json).Data.Name
                    throw 'replacement failed'
                }

                Set-CacheItem -Key 'test_key' -Data @{ Name = 'New'; Value = 2 }

                $script:observedFinal | Should -Be 'Old'
                $script:observedTemporary | Should -Be 'New'
                (Get-CacheItem -Key 'test_key').Name | Should -Be 'Old'
                @(Get-ChildItem -LiteralPath $script:CacheDirectory -Filter '*.tmp') | Should -HaveCount 0
            }
        }

        It "Should expose only complete JSON during concurrent replacements" {
            InModuleScope WinGetManifestFetcher {
                Set-CacheItem -Key 'concurrent_key' -Data @{ Writer = 0; Payload = 'seed' }
            }

            $cacheFile = Join-Path $script:testCacheDirectory 'concurrent_key.json'
            $jobs = 1..3 | ForEach-Object {
                Start-Job -ArgumentList $modulePath, $script:testCacheDirectory, $_ -ScriptBlock {
                    param($ModulePath, $CacheDirectory, $Writer)
                    Import-Module $ModulePath -Force
                    $module = Get-Module WinGetManifestFetcher
                    & $module {
                        param($Directory, $WriterId)
                        $script:CacheDirectory = $Directory
                        $script:CacheEnabled = $true
                        Set-CacheItem -Key 'concurrent_key' -Data @{
                            Writer = $WriterId
                            Payload = ('x' * 2000000)
                        }
                    } $CacheDirectory $Writer
                }
            }

            $parseFailures = [System.Collections.Generic.List[string]]::new()
            try {
                while (@($jobs | Where-Object { $_.State -eq 'NotStarted' -or $_.State -eq 'Running' }).Count -gt 0) {
                    try {
                        $entry = Get-Content -LiteralPath $cacheFile -Raw | ConvertFrom-Json
                        if ($null -eq $entry.Data.Writer) {
                            $parseFailures.Add('missing writer')
                        }
                    } catch {
                        $parseFailures.Add($_.Exception.Message)
                    }
                    Start-Sleep -Milliseconds 5
                }
                $jobs | Wait-Job | Receive-Job | Out-Null
            } finally {
                $jobs | Remove-Job -Force -ErrorAction SilentlyContinue
            }

            $parseFailures | Should -HaveCount 0
            (Get-Content -LiteralPath $cacheFile -Raw | ConvertFrom-Json).Data.Writer | Should -BeIn @(1, 2, 3)
            @(Get-ChildItem -LiteralPath $script:testCacheDirectory -Filter '*.tmp') | Should -HaveCount 0
        }
    }
}

Describe "Clear-WingetManifestCache" {
    BeforeEach {
        # Create some test cache files
        InModuleScope WinGetManifestFetcher {
            1..5 | ForEach-Object {
                $testData = @{ Item = $_; Value = "Test$_" }
                Set-CacheItem -Key "test_key_$_" -Data $testData
            }
        }
    }
    
    Context "When cache has items" {
        It "Should clear all cache files with -Force" {
            # Verify files exist
            $files = Get-ChildItem -Path $script:testCacheDirectory -Filter "*.json"
            $files.Count | Should -Be 5
            
            # Clear cache
            Clear-WingetManifestCache -Force
            
            # Verify files are gone
            $files = Get-ChildItem -Path $script:testCacheDirectory -Filter "*.json" -ErrorAction SilentlyContinue
            $files.Count | Should -Be 0
        }

        It "Should preserve cache files with -Force -WhatIf" {
            Clear-WingetManifestCache -Force -WhatIf

            $files = Get-ChildItem -Path $script:testCacheDirectory -Filter "*.json"
            $files.Count | Should -Be 5
        }
    }
    
    Context "When cache is empty" {
        It "Should handle empty cache gracefully" {
            # Clear cache first
            Clear-WingetManifestCache -Force
            
            # Try to clear again
            { Clear-WingetManifestCache -Force } | Should -Not -Throw
        }
    }
}

Describe "Get-WingetManifestCacheInfo" {
    BeforeEach {
        # Clear test cache
        Get-ChildItem -Path $script:testCacheDirectory -Filter "*.json" -ErrorAction SilentlyContinue | Remove-Item -Force
    }
    
    Context "When cache is empty" {
        It "Should return info object with zero counts" {
            $info = Get-WingetManifestCacheInfo
            
            $info.Enabled | Should -Be $true
            $info.Directory | Should -Be $script:testCacheDirectory
            $info.ItemCount | Should -Be 0
            $info.TotalSizeMB | Should -Be 0
            $info.OldestItemAge | Should -BeNullOrEmpty
            $info.NewestItemAge | Should -BeNullOrEmpty
            $info.ExpirationMinutes | Should -Be $script:CacheExpirationMinutes
        }
    }
    
    Context "When cache has items" {
        It "Should return correct cache statistics" {
            # Create cache items with different ages
            InModuleScope WinGetManifestFetcher {
                $testData1 = @{ Name = "Test1"; Value = "Large" * 1000 }
                Set-CacheItem -Key "test_key_1" -Data $testData1
            }
            
            Start-Sleep -Seconds 2
            
            InModuleScope WinGetManifestFetcher {
                $testData2 = @{ Name = "Test2"; Value = "Small" }
                Set-CacheItem -Key "test_key_2" -Data $testData2
            }
            
            $info = Get-WingetManifestCacheInfo
            
            $info.ItemCount | Should -Be 2
            $info.TotalSizeMB | Should -BeGreaterThan 0
            $info.OldestItemAge | Should -Not -BeNullOrEmpty
            $info.NewestItemAge | Should -Not -BeNullOrEmpty
        }
    }
}

Describe "Set-WingetManifestCacheEnabled" {
    It "Should disable cache when set to false" {
        Set-WingetManifestCacheEnabled -Enabled $false
        InModuleScope WinGetManifestFetcher { $script:CacheEnabled } | Should -BeFalse
    }
    
    It "Should enable cache when set to true" {
        Set-WingetManifestCacheEnabled -Enabled $true
        InModuleScope WinGetManifestFetcher { $script:CacheEnabled } | Should -BeTrue
    }
    
    It "Should create cache directory when enabling if it doesn't exist" {
        # Remove cache directory
        if (Test-Path -Path $script:testCacheDirectory) {
            Remove-Item -Path $script:testCacheDirectory -Recurse -Force
        }
        
        # Enable cache
        Set-WingetManifestCacheEnabled -Enabled $true
        
        # Directory should be created
        Test-Path -Path $script:testCacheDirectory | Should -BeTrue
    }
}

Describe "Caching with Get-LatestWingetVersion" {
    BeforeAll {
        Mock -ModuleName WinGetManifestFetcher Get-WingetPackageVersionEntry {
            @(@{ name = '23.01'; type = 'dir' })
        }

        # Mock Get-GitHubContent to avoid actual API calls
        Mock -ModuleName WinGetManifestFetcher Get-GitHubContent {
            param($Path)

            # Return mock data based on the path
            if ($Path -like "*manifests/7/7zip/7zip") {
                return @{
                    type = "dir"
                    entries = @(
                        @{ name = "23.01"; type = "dir" }
                    )
                }
            }
            elseif ($Path -like "*manifests/7/7zip/7zip/23.01") {
                return @{
                    entries = @(
                        @{ name = "7zip.7zip.installer.yaml"; download_url = "mock_url" }
                    )
                }
            }
            else {
                throw "Not found: $Path"
            }
        }
        
        Mock -ModuleName WinGetManifestFetcher Invoke-RestMethod {
            # Return mock YAML content
            return @"
PackageIdentifier: 7zip.7zip
PackageVersion: 23.01
Installers:
- Architecture: x64
  InstallerType: msi
  InstallerUrl: https://www.7-zip.org/a/7z2301-x64.msi
  InstallerSha256: MOCKHASH123
"@
        }
        
        Mock -ModuleName WinGetManifestFetcher ConvertFrom-Yaml {
            return @{
                PackageIdentifier = "7zip.7zip"
                PackageVersion = "23.01"
                Installers = @(
                    @{
                        Architecture = "x64"
                        InstallerType = "msi"
                        InstallerUrl = "https://www.7-zip.org/a/7z2301-x64.msi"
                        InstallerSha256 = "MOCKHASH123"
                    }
                )
            }
        }
    }
    
    BeforeEach {
        # Clear test cache
        Get-ChildItem -Path $script:testCacheDirectory -Filter "*.json" -ErrorAction SilentlyContinue | Remove-Item -Force
    }
    
    It "Should cache results from Get-LatestWingetVersion" {
        # First call should hit the API
        $result1 = Get-LatestWingetVersion -App "7zip.7zip"
        $result1 | Should -Not -BeNullOrEmpty
        
        # Verify cache file was created
        $cacheFiles = @(Get-ChildItem -Path $script:testCacheDirectory -Filter "package_7zip.7zip_*.json")
        $cacheFiles | Should -HaveCount 1
        
        # Second call should use cache (mock should not be called again)
        $result2 = Get-LatestWingetVersion -App "7zip.7zip"
        $result2 | Should -Not -BeNullOrEmpty
        $result2.PackageIdentifier | Should -Be $result1.PackageIdentifier
    }
}
