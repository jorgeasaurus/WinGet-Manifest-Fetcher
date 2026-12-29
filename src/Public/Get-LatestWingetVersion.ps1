function Get-LatestWingetVersion {
    <#
    .SYNOPSIS
        Retrieves the latest installer information from a WinGet manifest.
    
    .DESCRIPTION
        Searches the microsoft/winget-pkgs repository for the specified application and returns
        detailed installer information from the latest version's manifest files, including all
        metadata from the package manifest, locale information, and installer details.
    
    .PARAMETER App
        The package to look up in the WinGet repository. GitHub does not index this
        repository for search, so display names such as "Visual Studio Code" do not
        work. Can be:
        - Full package identifier (e.g., "Microsoft.VisualStudioCode")
        - Publisher/Package format (e.g., "Microsoft/VisualStudioCode")
    
    .PARAMETER VersionSource
        Optional direct path to the package version directory in the repository.
        Example: "manifests/a/Adobe/Acrobat/Reader/64-bit"
        When provided, skips the search and goes directly to the specified path.
    
    .EXAMPLE
        Get-LatestWingetVersion -App "Greenshot.Greenshot"
        Returns all information for the latest version of Greenshot.
    
    .EXAMPLE
        Get-LatestWingetVersion -App "Microsoft.PowerToys"
        Returns all information for the latest version of Microsoft PowerToys.
    
    .EXAMPLE
        $result = Get-LatestWingetVersion -App "7zip.7zip"
        $result.Installers | Where-Object { $_.Architecture -eq 'x64' -and $_.InstallerType -eq 'msi' }
        Returns the latest version info for 7-Zip and filters for x64 MSI installer.
    
    .EXAMPLE
        Get-LatestWingetVersion -App "Adobe Acrobat" -VersionSource "manifests/a/Adobe/Acrobat/Reader/64-bit"
        Uses the direct path to quickly retrieve Adobe Acrobat Reader information without searching.
    
    .OUTPUTS
        PSCustomObject with the following properties:
        - PackageIdentifier: The WinGet package identifier
        - PackageVersion: The version of the package
        - PackageName: The display name of the package
        - Publisher: The publisher of the package
        - PublisherUrl: URL to the publisher's website
        - PublisherSupportUrl: URL for publisher support
        - PrivacyUrl: URL to privacy policy
        - Author: The author of the package
        - License: The license of the package
        - LicenseUrl: URL to the license text
        - Copyright: Copyright information
        - CopyrightUrl: URL to copyright information
        - ShortDescription: Brief description of the package
        - Description: Full description of the package
        - Moniker: Short alias for the package
        - Tags: Array of tags associated with the package
        - ReleaseNotes: Notes for this release
        - ReleaseNotesUrl: URL to full release notes
        - Installers: Array of installer objects containing:
          - Architecture: Processor architecture (x64, x86, arm64, etc.)
          - InstallerType: Type of installer (exe, msi, msix, etc.)
          - InstallerUrl: Direct download URL
          - InstallerSha256: SHA256 hash of the installer
          - Scope: Installation scope (user, machine)
          - InstallerSwitches: Silent and interactive install parameters
          - UpgradeBehavior: How upgrades are handled
          - Dependencies: Any dependencies required
          - ProductCode: MSI product code (if applicable)
          - FileExtensions: Associated file extensions
          - Protocols: Associated protocols
          - Commands: Associated commands
    #>
    [CmdletBinding()]
    [OutputType([PSCustomObject])]
    param(
        [Parameter(Mandatory, Position = 0)]
        [ValidateNotNullOrEmpty()]
        [Alias('ApplicationName')]
        [string]$App,
        
        [Parameter()]
        [ValidateNotNullOrEmpty()]
        [string]$VersionSource
    )
    
    if ($VersionSource) {
        Write-Verbose "Using provided version source: $VersionSource"
    } else {
        Write-Verbose "Searching for package '$App' in $($script:WinGetRepoOwner)/$($script:WinGetRepoName) repository..."
    }

    $firstError = $null
    $notFoundCause = $null

    $cacheValue = if ($VersionSource) { $VersionSource } else { $App }
    $cachePrefix = if ($VersionSource) { 'package_direct' } else { 'package' }
    $cacheKey = New-WingetCacheKey -Namespace $cachePrefix -Label $cacheValue -Value $cacheValue

    # Check cache first
    $cachedResult = Get-CacheItem -Key $cacheKey
    if ($cachedResult) {
        Write-Verbose "Returning cached result for $App"
        return $cachedResult
    }

    $foundPackages = @(Resolve-WingetPackage -App $App -VersionSource $VersionSource -ErrorAction Stop)

    Write-Verbose "Found $($foundPackages.Count) potential package(s)"

    $candidateQueue = New-Object System.Collections.Queue
    foreach ($candidate in $foundPackages) {
        $candidateQueue.Enqueue($candidate)
    }
    $exactFallbackApp = if (-not $VersionSource -and ($App -match '^([^.]+)\.(.+)$' -or $App -match '^([^/]+)/(.+)$')) {
        $App
    } else {
        $null
    }

    # Process each found package
    while ($candidateQueue.Count -gt 0) {
        $package = $candidateQueue.Dequeue()
        Write-Verbose "Processing package: $($package.PackageId)"

        # Resolve the package leaf before processing it. Only this phase may
        # reinterpret an exact-looking display name as a broad search.
        Write-Verbose "Retrieving version folders..."
        try {
            $versionDirs = @(Get-WingetPackageVersionEntry -Path $package.Path -PackageIdentifier $package.PackageId -ErrorAction Stop)
        } catch {
            if ($exactFallbackApp -and
                ($_.Exception -is [System.Management.Automation.ItemNotFoundException] -or
                    $_.Exception -is [System.IO.InvalidDataException])) {
                $searchApp = $exactFallbackApp
                $exactFallbackApp = $null
                $notFoundCause = $_.Exception
                if ($env:GITHUB_TOKEN) {
                    foreach ($candidate in @(Search-WingetPackage -App $searchApp -ErrorAction Stop)) {
                        $candidateQueue.Enqueue($candidate)
                    }
                }
                continue
            }

            # Try another search match only when this one is not usable. After any
            # other failure, a different package would be a wrong answer.
            if ($_.Exception -isnot [System.Management.Automation.ItemNotFoundException] -and
                $_.Exception -isnot [System.IO.InvalidDataException]) {
                $PSCmdlet.ThrowTerminatingError($_)
            }
            if (-not $firstError) {
                $firstError = $_
            }
            Write-Warning "Error processing package $($package.PackageId): $_"
            Write-Verbose "Full error: $($_.Exception.Message)"
            continue
        }
        $exactFallbackApp = $null

        try {
            if (-not $versionDirs -or $versionDirs.Count -eq 0) {
                Write-Verbose "No version directories found for $($package.PackageId)"
                continue
            }

            # Sort versions and get the latest
            Write-Verbose "Found $($versionDirs.Count) versions. Determining latest version..."
            $sortedVersions = @(Get-WingetSortedVersionEntry -Entry $versionDirs)

            if (-not $sortedVersions -or $sortedVersions.Count -eq 0) {
                Write-Verbose "No valid versions found for $($package.PackageId)"
                continue
            }

            $latestVersion = $sortedVersions[0]
            Write-Verbose "Latest version: $($latestVersion.name)"

            # Starting from the most recent version, find the first with a valid installer or singleton manifest
            $installerManifest = $null
            $defaultManifest = $null
            $localeManifests = @()
            $installerData = $null
            $packageData = @{}
            $isSingletonManifest = $false
            $versionContentError = $null
            for ($i = 0; $i -lt $sortedVersions.Count; $i++) {

                $checkVersion = $sortedVersions[$i]
                Write-Verbose "Checking version: $($checkVersion.name)"

                # Get manifest files for the latest version
                $versionPath = $package.Path + "/" + $checkVersion.name
                Write-Verbose "Fetching installer manifest: $versionPath/$($package.PackageId).installer.yaml"

                try {
                    $manifestContent = Get-GitHubContent -OwnerName $script:WinGetRepoOwner -RepositoryName $script:WinGetRepoName -Path $versionPath -ErrorAction Stop
                    $manifestFiles = @($manifestContent.Entries)
                } catch {
                    # Only a missing directory justifies an older version. After
                    # any other failure, an older version would be a wrong answer.
                    if ($_.Exception -isnot [System.Management.Automation.ItemNotFoundException]) {
                        throw
                    }
                    if (-not $versionContentError) {
                        $versionContentError = $_
                    }
                    Write-Verbose "Could not read version directory $versionPath`: $_"
                    continue
                }

                # Find the manifest files
                $installerManifest = $manifestFiles | Where-Object { $_.name -like '*installer.yaml' } | Select-Object -First 1
                $singletonFileName = "$($package.PackageId).yaml"
                $defaultManifest = $manifestFiles |
                    Where-Object { $_.name -and $_.name.Equals($singletonFileName, [System.StringComparison]::OrdinalIgnoreCase) } |
                    Select-Object -First 1
                if (-not $defaultManifest) {
                    $defaultManifest = $manifestFiles |
                        Where-Object { $_.name -like '*.yaml' -and $_.name -notlike '*installer.yaml' -and $_.name -notlike '*.locale.*.yaml' } |
                        Select-Object -First 1
                }
                $localeManifests = @($manifestFiles | Where-Object { $_.name -like '*.locale.*.yaml' })

                # If installer manifest found, break the loop
                if ($installerManifest) {
                    break
                }

                # Check if the version uses a singleton manifest (<PackageId>.yaml)
                if ($defaultManifest) {
                    Write-Verbose "No separate installer manifest found for version $($checkVersion.name); checking $($defaultManifest.name) as singleton manifest..."
                    $singletonContent = Invoke-RestMethod -Uri $defaultManifest.download_url -ErrorAction Stop
                    $singletonData = ConvertFrom-Yaml -Yaml $singletonContent -ErrorAction Stop
                    if ($singletonData -and (
                            ($singletonData.ManifestType -eq 'singleton') -or
                            $singletonData.Installers -or
                            $singletonData.InstallerUrl
                        )) {
                        $installerManifest = $defaultManifest
                        $installerData = $singletonData
                        $packageData = $singletonData
                        $isSingletonManifest = $true
                        break
                    }
                }

                # No installer manifest found for this version
                if ($i -lt ($sortedVersions.Count - 1)) {
                    Write-Verbose "No installer manifest found for version $($checkVersion.name), checking next version..."
                }
                else {
                    Write-Verbose "No installer manifest found for any version of $($package.PackageId)"
                }
            }

            # Ensure we have an installer manifest
            if (-not $installerManifest) {
                if ($versionContentError) {
                    throw $versionContentError
                }
                Write-Warning "Package '$($package.PackageId)' exists but no version has a valid installer manifest."
                continue
            }

            # Download and parse the manifests
            Write-Verbose "Parsing YAML manifest..."

            # Parse installer manifest (already parsed for singleton manifests)
            if (-not $isSingletonManifest) {
                $installerContent = Invoke-RestMethod -Uri $installerManifest.download_url -ErrorAction Stop
                $installerData = ConvertFrom-Yaml -Yaml $installerContent -ErrorAction Stop
            }

            # Parse default manifest for package metadata
            $metadataComplete = $true
            if (-not $isSingletonManifest) {
                $packageData = @{}
                if ($defaultManifest) {
                    try {
                        $defaultContent = Invoke-RestMethod -Uri $defaultManifest.download_url -ErrorAction Stop
                        $parsedDefault = ConvertFrom-Yaml -Yaml $defaultContent -ErrorAction Stop
                        if ($parsedDefault) {
                            $packageData = $parsedDefault
                        }
                    } catch {
                        $metadataComplete = $false
                        Write-Warning "Metadata for $($package.PackageId) is incomplete. Could not read $($defaultManifest.name): $_"
                    }
                }
            }

            # Parse locale manifests: load DefaultLocale first, then merge any sparse en-US overrides on top
            $localeData = @{}
            $manifestsToLoad = [System.Collections.Generic.List[object]]::new()
            $defaultLocaleManifest = $null
            if ($packageData['DefaultLocale']) {
                $localeSuffix = ".locale.$($packageData['DefaultLocale']).yaml"
                $defaultLocaleManifest = $localeManifests |
                    Where-Object { $_.name.EndsWith($localeSuffix, [System.StringComparison]::OrdinalIgnoreCase) } |
                    Select-Object -First 1
            }
            $enUsLocaleManifest = $localeManifests |
                Where-Object { $_.name -like '*.locale.en-US.yaml' } |
                Select-Object -First 1

            if ($defaultLocaleManifest) {
                $manifestsToLoad.Add($defaultLocaleManifest)
            } elseif ($enUsLocaleManifest) {
                $manifestsToLoad.Add($enUsLocaleManifest)
            } elseif ($localeManifests.Count -gt 0) {
                $manifestsToLoad.Add($localeManifests[0])
            }

            if ($enUsLocaleManifest -and -not ($manifestsToLoad | Where-Object { $_.name.Equals($enUsLocaleManifest.name, [System.StringComparison]::OrdinalIgnoreCase) })) {
                $manifestsToLoad.Add($enUsLocaleManifest)
            }

            foreach ($localeManifest in $manifestsToLoad) {
                try {
                    $localeContent = Invoke-RestMethod -Uri $localeManifest.download_url -ErrorAction Stop
                    $parsedLocale = ConvertFrom-Yaml -Yaml $localeContent -ErrorAction Stop
                    if ($parsedLocale) {
                        foreach ($key in $parsedLocale.Keys) {
                            $value = $parsedLocale[$key]
                            $hasValue = ($null -ne $value) -and
                                ($value -isnot [string] -or -not [string]::IsNullOrEmpty($value)) -and
                                ($value -isnot [System.Collections.ICollection] -or $value.Count -gt 0)
                            if ($hasValue) {
                                $localeData[$key] = $value
                            }
                        }
                    }
                } catch {
                    $metadataComplete = $false
                    Write-Warning "Metadata for $($package.PackageId) is incomplete. Could not read $($localeManifest.name): $_"
                }
            }

            # Build metadata from locale (preferred) or default manifest
            $metadataFields = @(
                'PackageName', 'Publisher', 'PublisherUrl', 'PublisherSupportUrl',
                'PrivacyUrl', 'Author', 'License', 'LicenseUrl',
                'Copyright', 'CopyrightUrl', 'ShortDescription', 'Description',
                'Moniker', 'Tags', 'ReleaseNotes', 'ReleaseNotesUrl'
            )
            $metadataProps = [ordered]@{
                PackageIdentifier = $installerData.PackageIdentifier
                # YAML can read an unquoted version as a number or date. The
                # directory name is always the exact version text.
                PackageVersion    = if ($installerData.PackageVersion -is [string]) { $installerData.PackageVersion } else { $checkVersion.name }
            }
            foreach ($field in $metadataFields) {
                $metadataProps[$field] = if ($localeData[$field]) { $localeData[$field] }
                                         elseif ($packageData[$field]) { $packageData[$field] }
                                         else { $null }
            }
            $metadataProps['Installers'] = @()
            $result = [PSCustomObject]$metadataProps
            if (-not $result.Tags) { $result.Tags = @() }

            # Process installers
            $installers = if ($installerData.Installers) { $installerData.Installers } else { @($installerData) }
            Write-Verbose "Found $($installers.Count) installers in manifest"

            $installerObjects = [System.Collections.Generic.List[object]]::new()
            foreach ($installer in $installers) {
                # WinGet merges switches by name. Installer values take precedence.
                $installerSwitches = $installer.InstallerSwitches
                if ($installerSwitches -and $installerData.InstallerSwitches) {
                    $installerSwitches = @{}
                    foreach ($switchSet in @($installerData.InstallerSwitches, $installer.InstallerSwitches)) {
                        foreach ($switchName in $switchSet.Keys) {
                            $installerSwitches[$switchName] = $switchSet[$switchName]
                        }
                    }
                } elseif (-not $installerSwitches) {
                    $installerSwitches = $installerData.InstallerSwitches
                }

                $installerObj = [PSCustomObject]@{
                    Architecture      = $installer.Architecture
                    InstallerType     = if ($installer.InstallerType) { $installer.InstallerType } else { $installerData.InstallerType }
                    InstallerUrl      = $installer.InstallerUrl
                    InstallerSha256   = $installer.InstallerSha256
                    Scope             = if ($installer.Scope) { $installer.Scope } else { $installerData.Scope }
                    InstallerSwitches = $installerSwitches
                    UpgradeBehavior   = if ($installer.UpgradeBehavior) { $installer.UpgradeBehavior } else { $installerData.UpgradeBehavior }
                    Dependencies      = if ($installer.Dependencies) { $installer.Dependencies } else { $installerData.Dependencies }
                    ProductCode       = if ($installer.ProductCode) { $installer.ProductCode } else { $installerData.ProductCode }
                    FileExtensions    = if ($installer.FileExtensions) { $installer.FileExtensions } else { $installerData.FileExtensions }
                    Protocols         = if ($installer.Protocols) { $installer.Protocols } else { $installerData.Protocols }
                    Commands          = if ($installer.Commands) { $installer.Commands } else { $installerData.Commands }
                    InstallerLocale   = if ($installer.InstallerLocale) { $installer.InstallerLocale } else { $installerData.InstallerLocale }
                }
                $installerObjects.Add($installerObj)
            }

            # Add installers to result
            $result.Installers = $installerObjects

            if ($metadataComplete) {
                Set-CacheItem -Key $cacheKey -Data $result
            }
            return $result

        } catch {
            # Try another search match only when this one is not usable. After any
            # other failure, a different package would be a wrong answer.
            if ($_.Exception -isnot [System.Management.Automation.ItemNotFoundException] -and
                $_.Exception -isnot [System.IO.InvalidDataException]) {
                $PSCmdlet.ThrowTerminatingError($_)
            }
            if (-not $firstError) {
                $firstError = $_
            }
            Write-Warning "Error processing package $($package.PackageId): $_"
            Write-Verbose "Full error: $($_.Exception.Message)"
            continue
        }
    }

    if ($firstError) {
        $PSCmdlet.ThrowTerminatingError($firstError)
    }

    $exception = [System.Management.Automation.ItemNotFoundException]::new("Package not found: $App. Use an exact package identifier such as 'Publisher.Package'. To find the identifier, use 'winget search' or Get-WingetPackagesByPublisher.", $notFoundCause)
    $errorRecord = [System.Management.Automation.ErrorRecord]::new(
        $exception,
        'PackageNotFound',
        [System.Management.Automation.ErrorCategory]::ObjectNotFound,
        $App
    )
    $PSCmdlet.ThrowTerminatingError($errorRecord)
}
