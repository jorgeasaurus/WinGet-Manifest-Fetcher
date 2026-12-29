function ConvertTo-WingetHashtableValue {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Value,

        [switch]$Recurse
    )

    if ($null -eq $Value) {
        return $null
    }

    if ($Value -is [PSCustomObject]) {
        $table = @{}
        foreach ($property in $Value.PSObject.Properties) {
            if ($Recurse) {
                $table[$property.Name] = ConvertTo-WingetHashtableValue -Value $property.Value -Recurse
            } else {
                $table[$property.Name] = $property.Value
            }
        }
        return $table
    }

    if ($Recurse -and $Value -is [System.Collections.IList]) {
        $list = @()
        foreach ($item in $Value) {
            $list += ,(ConvertTo-WingetHashtableValue -Value $item -Recurse)
        }
        return ,$list
    }

    return $Value
}

function Restore-WingetCachedHashtable {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Data,

        [AllowNull()]
        [object]$HashtablePaths
    )

    if ($null -eq $Data) {
        return $null
    }

    if ($null -ne $HashtablePaths) {
        $paths = @($HashtablePaths | Where-Object { -not [string]::IsNullOrEmpty($_) } | Sort-Object { ($_ -split '/').Count } -Descending)
        foreach ($pointer in $paths) {
            if ($pointer -eq '$') {
                $Data = ConvertTo-WingetHashtableValue -Value $Data
                continue
            }

            if (-not $pointer.StartsWith('$/')) {
                continue
            }

            $segments = @($pointer.Substring(2) -split '/' | ForEach-Object { $_.Replace('~1', '/').Replace('~0', '~') })
            $parent = $null
            $parentKey = $null
            $current = $Data
            for ($i = 0; $i -lt ($segments.Count - 1); $i++) {
                $segment = $segments[$i]
                if ($null -eq $current) {
                    break
                }
                if ($current -is [System.Collections.IList]) {
                    $index = [int]$segment
                    if ($index -ge 0 -and $index -lt $current.Count) {
                        $parent = $current
                        $parentKey = $index
                        $current = $current[$index]
                    } else {
                        $current = $null
                    }
                } elseif ($current -is [System.Collections.IDictionary]) {
                    if ($current.Contains($segment)) {
                        $parent = $current
                        $parentKey = $segment
                        $current = $current[$segment]
                    } elseif ($segment -ne '0') {
                        $current = $null
                    }
                } elseif ($current -is [PSCustomObject]) {
                    $prop = $current.PSObject.Properties[$segment]
                    if ($prop) {
                        $parent = $current
                        $parentKey = $segment
                        $current = $prop.Value
                    } elseif ($segment -ne '0') {
                        $current = $null
                    }
                } else {
                    $current = $null
                }
            }

            if ($null -eq $current) {
                continue
            }

            $leaf = $segments[-1]
            if ($current -is [System.Collections.IList]) {
                $index = [int]$leaf
                if ($index -ge 0 -and $index -lt $current.Count) {
                    $current[$index] = ConvertTo-WingetHashtableValue -Value $current[$index]
                }
            } elseif ($current -is [System.Collections.IDictionary]) {
                if ($current.Contains($leaf)) {
                    $current[$leaf] = ConvertTo-WingetHashtableValue -Value $current[$leaf]
                } elseif ($leaf -eq '0') {
                    $converted = @(ConvertTo-WingetHashtableValue -Value $current)
                    if ($null -eq $parent) {
                        $Data = $converted
                    } elseif ($parent -is [System.Collections.IList] -or $parent -is [System.Collections.IDictionary]) {
                        $parent[$parentKey] = $converted
                    } elseif ($parent -is [PSCustomObject]) {
                        $parent.PSObject.Properties[$parentKey].Value = $converted
                    }
                }
            } elseif ($current -is [PSCustomObject]) {
                $prop = $current.PSObject.Properties[$leaf]
                if ($prop) {
                    $prop.Value = ConvertTo-WingetHashtableValue -Value $prop.Value
                } elseif ($leaf -eq '0') {
                    $converted = @(ConvertTo-WingetHashtableValue -Value $current)
                    if ($null -eq $parent) {
                        $Data = $converted
                    } elseif ($parent -is [System.Collections.IList] -or $parent -is [System.Collections.IDictionary]) {
                        $parent[$parentKey] = $converted
                    } elseif ($parent -is [PSCustomObject]) {
                        $parent.PSObject.Properties[$parentKey].Value = $converted
                    }
                }
            }
        }
        if ($Data -is [System.Collections.IList]) {
            return ,$Data
        }
        return $Data
    }

    # Backwards-compatible fallback for cache entries written without HashtablePaths metadata
    if ($Data -is [PSCustomObject] -and $Data.PSObject.Properties['Installers'] -and $Data.Installers) {
        foreach ($installer in @($Data.Installers)) {
            if ($installer -is [PSCustomObject]) {
                foreach ($field in @('InstallerSwitches', 'Dependencies')) {
                    $prop = $installer.PSObject.Properties[$field]
                    if ($prop -and $prop.Value -is [PSCustomObject]) {
                        $prop.Value = ConvertTo-WingetHashtableValue -Value $prop.Value -Recurse
                    }
                }
            }
        }
    }

    if ($Data -is [System.Collections.IList]) {
        return ,$Data
    }
    return $Data
}

function Get-CacheItem {
    <#
    .SYNOPSIS
        Retrieves an item from the cache if it exists and hasn't expired.
    
    .PARAMETER Key
        The cache key to retrieve.
    
    .PARAMETER ExpirationMinutes
        Override the default expiration time in minutes.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Key,
        
        [Parameter()]
        [int]$ExpirationMinutes = $script:CacheExpirationMinutes
    )
    
    if (-not $script:CacheEnabled) {
        return
    }
    
    $cacheFile = Join-Path -Path $script:CacheDirectory -ChildPath "$Key.json"
    
    if (-not (Test-Path -LiteralPath $cacheFile)) {
        Write-Verbose "Cache miss: $Key (file not found)"
        return
    }
    
    try {
        $cacheData = Get-Content -LiteralPath $cacheFile -Raw | ConvertFrom-Json
        
        # Check cache version
        if ($cacheData.Version -ne $script:CacheVersion) {
            Write-Verbose "Cache miss: $Key (version mismatch)"
            Remove-Item -LiteralPath $cacheFile -Force -ErrorAction SilentlyContinue
            return
        }
        
        # Check expiration
        $cacheAge = (Get-Date) - [DateTime]$cacheData.Timestamp
        if ($cacheAge.TotalMinutes -gt $ExpirationMinutes) {
            Write-Verbose "Cache miss: $Key (expired, age: $($cacheAge.TotalMinutes) minutes)"
            Remove-Item -LiteralPath $cacheFile -Force -ErrorAction SilentlyContinue
            return
        }
        
        Write-Verbose "Cache hit: $Key (age: $([int]$cacheAge.TotalMinutes) minutes)"
        $hashtablePathsProp = $cacheData.PSObject.Properties['HashtablePaths']
        $hashtablePaths = $null
        if ($hashtablePathsProp) {
            $hashtablePaths = $hashtablePathsProp.Value
        }
        $restoredData = Restore-WingetCachedHashtable -Data $cacheData.Data -HashtablePaths $hashtablePaths
        return $restoredData
    } catch {
        Write-Verbose "Cache error reading $Key`: $_"
        Remove-Item -LiteralPath $cacheFile -Force -ErrorAction SilentlyContinue
        return
    }
}