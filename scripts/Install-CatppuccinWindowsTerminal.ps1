#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Flavor,
    [string]$SettingsPath,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../lib/Setup.ps1')

try {
    if ($Help) {
        Write-Usage '.\scripts\Install-CatppuccinWindowsTerminal.ps1 [options]' 'Add Catppuccin presets to Windows Terminal.' ([ordered]@{
            '-Flavor <names>' = 'Comma-separated frappe, latte, macchiato, mocha, or all.'
            '-SettingsPath <path>' = 'Use a specific Windows Terminal settings file.'
            '-Remove' = 'Restore the original terminal settings snapshot.'
            '-Yes' = 'Apply without confirmation.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Use Space to check presets, Enter to continue and Esc to go back.'
        Write-Detail 'Without a terminal, pass -Flavor and -Yes to install presets.'
        return
    }

    $picker = $null
    $flavors = @($PresetNames.Keys)
    if ($Menu -or (-not $Remove -and -not $PSBoundParameters.ContainsKey('Flavor'))) {
        Assert-PromptTerminal 'Supply an explicit preset with -Flavor to skip selection.'
        $picker = if ($Menu) { $Menu } else { @{ Title = 'Windows Terminal' } }
        if (-not $picker.Pages) {
            $picker.Pages = @(
                if ($Menu) {
                    New-MenuPage -Name Action -Title 'Windows Terminal' -Choices ([ordered]@{
                        add = 'Add Catppuccin presets'
                        restore = 'Restore original Terminal settings'
                    })
                }
                New-MenuPage -Name Presets -Title 'Catppuccin presets' -Choices $PresetNames -Multiple `
                    -Hint 'Add themes and color schemes without changing the active scheme.'
            )
        }
    } else {
        Write-Section 'Catppuccin for Windows Terminal'
        if (-not $Remove) {
            if ($Flavor.Trim() -eq 'all') {
                $selected = $flavors
            } else {
                $selected = @($Flavor -split '[,;]' | ForEach-Object { $_.Trim().ToLowerInvariant() } | Select-Object -Unique)
            }

            $invalid = @($selected | Where-Object { $_ -notin $flavors })
            if ($invalid.Count) {
                throw "Invalid flavor: $($invalid -join ', '). Choose frappe, latte, macchiato, mocha, or all."
            }
        }
    }

    do {
        if ($picker) {
            if (-not (Read-SetupMenu $picker)) { return }
            $Remove = $picker.Answers.Action -eq 'restore'
            $selected = $picker.Answers.Presets
        }

        $SettingsPath = Resolve-TerminalSettingsPath $SettingsPath
        Write-Field 'Settings' $SettingsPath -StandardError
        if ($Remove) {
            Write-Field 'Action' 'Restore original snapshot' -StandardError
            Write-Caution 'Restoring the shared snapshot also reverts later Terminal edits.'
        } else {
            $labels = $selected | ForEach-Object { $PresetNames[$_] }
            Write-Field 'Presets' ($labels -join ', ') -StandardError
            Write-Field 'Action' 'Add missing themes and color schemes' -StandardError
        }
        $confirmed = Confirm-SettingsChange -Yes:$Yes -Navigation $picker
    } while (-not $Menu -and $picker.Status -eq 'edit')

    if (-not $confirmed) { return }
    if ($Remove) {
        Restore-OriginalFile $SettingsPath
        Write-Summary 'Windows Terminal settings restored'
        return
    }

    $settings = Read-Settings $SettingsPath
    foreach ($property in @('themes', 'schemes')) {
        if ($null -eq $settings[$property]) {
            $settings[$property] = @()
        }
        if ($settings[$property] -isnot [array]) {
            throw "Settings property '$property' must be an array."
        }
    }

    $baseUrl = 'https://raw.githubusercontent.com/catppuccin/windows-terminal/refs/heads/main'
    $addedCount = 0
    foreach ($name in $selected) {
        Write-Step "Fetching Catppuccin $($PresetNames[$name])"
        $resources = [ordered]@{ themes = "${name}Theme.json"; schemes = "$name.json" }

        foreach ($property in $resources.Keys) {
            $file = $resources[$property]
            $item = Get-RemoteSettings "$baseUrl/$file"
            if ([string]::IsNullOrWhiteSpace($item.name)) {
                throw "Downloaded $file has no name. Settings were not changed."
            }

            if ($settings[$property] | Where-Object { $_.name -eq $item.name }) {
                Write-Status "$($item.name) $property" 'present' Info
                continue
            }

            $settings[$property] += $item
            $addedCount++
            Write-Status "$($item.name) $property" 'ready' Accent
        }
    }

    if ($addedCount) {
        $content = ConvertTo-Json -InputObject $settings -Depth 100
        Save-OriginalFile $SettingsPath
        Write-AtomicText $SettingsPath $content
        Write-Status 'Update Windows Terminal settings'
        Write-Summary "Installed $addedCount theme and color scheme entries"
    } else {
        Write-Unchanged 'All selected themes and color schemes are already installed.'
    }

    Write-Detail 'Select a scheme under Settings > Profiles > Appearance.'
} catch {
    if ($Menu) { throw }
    Write-Failure $_.Exception.Message
    exit 1
}
