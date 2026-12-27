#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('frappe', 'latte', 'macchiato', 'mocha', 'all')]
    [string]$Flavor = 'frappe',
    [string]$SettingsPath,
    [switch]$Status,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../lib/Setup.ps1')
. (Join-Path $PSScriptRoot '../lib/Settings.ps1')
. (Join-Path $PSScriptRoot '../lib/Download.ps1')

$options = $PSBoundParameters
$presetUrl = 'https://raw.githubusercontent.com/catppuccin/windows-terminal/main'

function Show-Usage {
    Write-Usage '.\scripts\Install-CatppuccinWindowsTerminal.ps1 [options]' 'Use Catppuccin colors in Windows Terminal.' ([ordered]@{
        '-Flavor NAME' = 'frappe (default), latte, macchiato or mocha'
        '-Flavor all' = 'add all four and keep the current colors'
        '-SettingsPath FILE' = 'edit this settings.json instead of the default ones'
        '-Remove' = 'remove what this script set up'
        '-Yes' = 'do not ask'
        '-Status' = 'check the current colors'
    })
}

function Show-Status {
    if (-not $terminals.Count) {
        'Not found'

        return
    }

    $root = $terminals[0].Root
    $current = [string]$root.profiles.defaults.colorScheme
    $added = @($root.schemes | Where-Object { $_.name -like 'Catppuccin *' })
    $name = $Flavors.Keys | Where-Object { $current -eq "Catppuccin $_" }

    if ($name) {
        $Flavors[$name]
    } elseif ($added.Count) {
        'Installed, not in use'
    } else {
        'Not installed'
    }

    foreach ($settings in $terminals) {
        "  $($settings.Path)"
    }
}

function New-FlavorPage {
    $choices = [ordered]@{}

    foreach ($name in $Flavors.Keys) {
        $choices[$name] = $Flavors[$name]
    }

    $choices.all = 'Add all, keep current colors'

    return New-Page Flavor 'Catppuccin flavor' $choices
}

function Get-InstallFields {
    param([hashtable]$Answers)

    if ($Answers.Flavor -eq 'all') {
        foreach ($title in $Flavors.Values) {
            New-Field Add $title
        }
    } else {
        New-Field Colors $Flavors[$Answers.Flavor]
    }

    foreach ($settings in $terminals) {
        New-Field Edit $settings.Name
    }
}

function Get-RemoveFields {
    foreach ($settings in $terminals) {
        $fields = @(Get-ManagedFields $settings Terminal)

        if (-not $fields.Count) {
            continue
        }

        New-Field Edit $settings.Name

        foreach ($name in $fields | Where-Object { $_.Name } | ForEach-Object { $_.Name } | Select-Object -Unique) {
            New-Field Delete $name
        }

        if ($fields | Where-Object { -not $_.Name }) {
            New-Field Restore 'Previous colors'
        }
    }
}

# Switch the defaults, the window theme, and any profile with colors of its own.
function Set-TerminalColors {
    param([hashtable]$Settings, [string]$Scheme, [string]$Theme)

    Set-ManagedField $Settings Terminal 'profiles/defaults/colorScheme' $Scheme
    Set-ManagedField $Settings Terminal 'theme' $Theme

    foreach ($entry in $Settings.Root.profiles.list) {
        if ($entry.colorScheme) {
            Set-ManagedField $Settings Terminal 'colorScheme' $Scheme -Row (Get-TerminalRow $entry)
        }
    }
}

function Read-Preset {
    param([string]$File)

    $bytes = Read-Download "$presetUrl/$File"
    $preset = ConvertFrom-JsonText ([Text.Encoding]::UTF8.GetString($bytes))

    if (-not $preset.name) {
        throw "$File has no name."
    }

    return $preset
}

function Install-Presets {
    param([string]$Choice)

    $names = if ($Choice -eq 'all') { $Flavors.Keys } else { $Choice }

    foreach ($name in $names) {
        $scheme = Read-Preset "$name.json"
        $theme = Read-Preset "${name}Theme.json"

        foreach ($settings in $terminals) {
            Add-ManagedItem $settings Terminal 'schemes' $scheme
            Add-ManagedItem $settings Terminal 'themes' $theme

            if ($Choice -ne 'all') {
                Set-TerminalColors $settings $scheme.name $theme.name
            }
        }

        Write-Step "Catppuccin $($Flavors[$name])"
    }

    foreach ($settings in $terminals) {
        Save-Settings $settings
    }
}

function Remove-Presets {
    foreach ($settings in $terminals) {
        $fields = @(Get-ManagedFields $settings Terminal)

        if (-not $fields.Count) {
            continue
        }

        # Put the colors back first, then keep any preset that something else still uses.
        $colors = @($fields | Where-Object { -not $_.Name })
        Remove-ManagedFields $settings $colors

        $used = ConvertTo-JsonText @($settings.Root.profiles, $settings.Root.theme)
        $presets = @($fields | Where-Object { $_.Name -and -not $used.Contains("`"$($_.Name)`"") })
        Remove-ManagedFields $settings $presets

        Save-Settings $settings
    }
}

if ($Help) {
    Show-Usage

    return
}

Invoke-Setup {
    $terminals = @(Open-TerminalSettings $SettingsPath)

    if ($Status) {
        Show-Status

        return
    }

    $canRemove = @($terminals | Where-Object { Get-ManagedFields $_ Terminal }).Count -gt 0

    if ($Remove -and -not $canRemove) {
        'Nothing to remove.'

        return
    }

    if (-not $terminals.Count) {
        throw 'Open Windows Terminal once, so it creates its settings.'
    }

    $answers = @{ Flavor = $Flavor.ToLowerInvariant() }

    $operation = Invoke-Wizard @{
        Title = 'Windows Terminal'
        Update = 'Change colors'
        Remove = 'Remove Catppuccin'
        Mode = Get-WizardMode $options $Yes
        Operation = if ($Remove) { 'remove' } else { 'install' }
        CanRemove = $canRemove
        Answers = $answers

        Pages = @( { New-FlavorPage } )
        Review = { Get-InstallFields $answers }
        RemoveReview = { Get-RemoveFields }
    }

    if (-not $operation) {
        return
    }

    if ($operation -eq 'remove') {
        Write-Heading 'Remove Catppuccin'
        Remove-Presets
    } else {
        Write-Heading 'Windows Terminal'
        Install-Presets $answers.Flavor
    }
}
