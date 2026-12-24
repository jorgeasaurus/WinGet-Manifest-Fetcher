function ConvertTo-WingetVersionPart {
    <#
    .SYNOPSIS
        Splits a version string into parts that follow the WinGet client's rules.
    .NOTES
        Each part has a number and optional trailing text. Numbers stay as
        digit strings so that their size is not limited.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Version
    )

    # Ignore a prefix such as "v" when a digit follows before the first dot.
    $baseVersion = $Version.Trim() -replace '^[^0-9.]+(?=[0-9])', ''
    foreach ($segment in $baseVersion.Split('.')) {
        $null = $segment.Trim() -match '^([0-9]*)(.*)$'
        [PSCustomObject]@{
            Number = $Matches[1].TrimStart('0')
            Text   = $Matches[2].ToLowerInvariant()
        }
    }
}

function Compare-WingetVersionPart {
    <#
    .SYNOPSIS
        Compares two parsed versions. Returns a negative, zero, or positive number.
    #>
    [CmdletBinding()]
    [OutputType([int])]
    param(
        [object[]]$Left,
        [object[]]$Right
    )

    $emptyPart = [PSCustomObject]@{ Number = ''; Text = '' }
    for ($i = 0; $i -lt [Math]::Max($Left.Count, $Right.Count); $i++) {
        $leftPart = if ($i -lt $Left.Count) { $Left[$i] } else { $emptyPart }
        $rightPart = if ($i -lt $Right.Count) { $Right[$i] } else { $emptyPart }

        if ($leftPart.Number.Length -ne $rightPart.Number.Length) {
            return $leftPart.Number.Length - $rightPart.Number.Length
        }
        $result = [string]::CompareOrdinal($leftPart.Number, $rightPart.Number)
        if ($result -ne 0) {
            return $result
        }

        # Text marks an earlier release: 1.0-beta is older than 1.0.
        if (-not $leftPart.Text -and $rightPart.Text) { return 1 }
        if ($leftPart.Text -and -not $rightPart.Text) { return -1 }
        $result = [string]::CompareOrdinal($leftPart.Text, $rightPart.Text)
        if ($result -ne 0) {
            return $result
        }
    }

    return 0
}

function Get-WingetSortedVersionEntry {
    <#
    .SYNOPSIS
        Orders version directories from newest to oldest.
    .DESCRIPTION
        Stable versions come first, then prerelease versions, then directories
        that are not versions, such as nested packages.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [AllowEmptyCollection()]
        [object[]]$Entry
    )

    # Match whole words only, so that "1.1.1x" or "archive" is not a prerelease.
    $prereleasePattern = '(?<![a-z])(preview|nightly|beta|alpha|experimental|canary|dev|test|rc|releasecandidate)(?![a-z])'
    $versions = @($Entry | Where-Object { $_.type -eq 'dir' -and $_.name -ne '.validation' })
    $numbered = @($versions | Where-Object { $_.name -match '^[^0-9.]*[0-9]' })
    $unnumbered = @($versions | Where-Object { $_.name -notmatch '^[^0-9.]*[0-9]' })

    $stable = @($numbered | Where-Object { $_.name -notmatch $prereleasePattern })
    $prerelease = @($numbered | Where-Object { $_.name -match $prereleasePattern })

    foreach ($group in @($stable, $prerelease)) {
        $parsed = [System.Collections.Generic.List[object]]::new()
        foreach ($version in $group) {
            $parsed.Add([PSCustomObject]@{
                Entry = $version
                Parts = @(ConvertTo-WingetVersionPart -Version $version.name)
            })
        }

        $parsed.Sort([Comparison[object]] {
            param($x, $y)

            $result = Compare-WingetVersionPart -Left $y.Parts -Right $x.Parts
            if ($result -eq 0) {
                $result = [string]::CompareOrdinal($y.Entry.name, $x.Entry.name)
            }
            return $result
        })

        foreach ($item in $parsed) {
            $item.Entry
        }
    }
    $unnumbered | Sort-Object -Property name -Descending
}
