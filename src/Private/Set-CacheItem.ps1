function Get-WingetCacheHashtablePath {
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$Value,

        [string]$Path = '$',

        [int]$Depth = 0
    )

    if ($null -eq $Value -or $Depth -ge 10) {
        return
    }

    if ($Value -is [System.Collections.IDictionary]) {
        $Path
        foreach ($key in $Value.Keys) {
            $escapedKey = ([string]$key).Replace('~', '~0').Replace('/', '~1')
            Get-WingetCacheHashtablePath -Value $Value[$key] -Path "$Path/$escapedKey" -Depth ($Depth + 1)
        }
        return
    }

    if ($Value -is [System.Collections.IList]) {
        for ($i = 0; $i -lt $Value.Count; $i++) {
            Get-WingetCacheHashtablePath -Value $Value[$i] -Path "$Path/$i" -Depth ($Depth + 1)
        }
        return
    }

    if ($Value -is [PSCustomObject]) {
        foreach ($property in $Value.PSObject.Properties) {
            $escapedName = ([string]$property.Name).Replace('~', '~0').Replace('/', '~1')
            Get-WingetCacheHashtablePath -Value $property.Value -Path "$Path/$escapedName" -Depth ($Depth + 1)
        }
    }
}

function Set-CacheItem {
    <#
    .SYNOPSIS
        Stores an item in the cache.
    
    .PARAMETER Key
        The cache key to store.
    
    .PARAMETER Data
        The data to cache.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Key,
        
        [Parameter(Mandatory)]
        [object]$Data
    )
    
    if (-not $script:CacheEnabled) {
        return
    }
    
    $cacheFile = Join-Path -Path $script:CacheDirectory -ChildPath "$Key.json"
    $temporaryFile = Join-Path -Path $script:CacheDirectory -ChildPath ".$Key.$([Guid]::NewGuid().ToString('N')).tmp"
    
    try {
        $hashtablePaths = @(Get-WingetCacheHashtablePath -Value $Data)
        $cacheEntry = @{
            Version        = $script:CacheVersion
            Timestamp      = (Get-Date).ToString('o')
            Data           = $Data
            HashtablePaths = $hashtablePaths
        }

        $json = $cacheEntry | ConvertTo-Json -Depth 10
        $bytes = (New-Object Text.UTF8Encoding($false)).GetBytes($json)
        $stream = New-Object IO.FileStream($temporaryFile, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
        try {
            $stream.Write($bytes, 0, $bytes.Length)
            $stream.Flush($true)
        } finally {
            $stream.Dispose()
        }

        Complete-WingetAtomicFileWrite -TemporaryPath $temporaryFile -DestinationPath $cacheFile -ReplaceExisting
        $temporaryFile = $null
        Write-Verbose "Cached: $Key"
    } catch {
        Write-Verbose "Cache error writing $Key`: $_"
    } finally {
        if ($temporaryFile) {
            Remove-Item -LiteralPath $temporaryFile -Force -ErrorAction SilentlyContinue
        }
    }
}
