function Set-WingetManifestCacheEnabled {
    <#
    .SYNOPSIS
        Enables or disables the WinGet manifest cache.
    
    .PARAMETER Enabled
        Whether to enable or disable the cache.
    
    .EXAMPLE
        Set-WingetManifestCacheEnabled -Enabled $false
        Disables caching.
    
    .EXAMPLE
        Set-WingetManifestCacheEnabled -Enabled $true
        Enables caching.
    #>
    [CmdletBinding()]
    [OutputType([void])]
    param(
        [Parameter(Mandatory)]
        [bool]$Enabled
    )
    
    if ($Enabled -and -not $script:CacheDirectory) {
        Write-Error -Message 'Caching requires a user cache directory, and none is available.' -ErrorId CacheDirectoryUnavailable -Category ObjectNotFound
        return
    }

    $script:CacheEnabled = $Enabled
    
    if ($Enabled) {
        if (-not (Test-Path -LiteralPath $script:CacheDirectory)) {
            try {
                New-Item -ItemType Directory -Path $script:CacheDirectory -Force | Out-Null
                Write-Verbose "Cache enabled at: $script:CacheDirectory"
            } catch {
                Write-Error -Exception $_.Exception -ErrorId CacheDirectoryCreateFailed -Category WriteError -TargetObject $script:CacheDirectory
                $script:CacheEnabled = $false
            }
        } else {
            Write-Verbose "Cache enabled"
        }
    } else {
        Write-Verbose "Cache disabled"
    }
}
