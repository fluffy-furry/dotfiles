#Requires -Version 5.1
[CmdletBinding()]
param(
    [string[]]$Font,
    [string]$TerminalFont,
    [string]$SettingsPath,
    [switch]$List,
    [switch]$Status,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../lib/Setup.ps1')
. (Join-Path $PSScriptRoot '../lib/Settings.ps1')
. (Join-Path $PSScriptRoot '../lib/Fonts.ps1')
. (Join-Path $PSScriptRoot '../lib/WindowsFonts.ps1')

$options = $PSBoundParameters

function Show-Usage {
    Write-Usage '.\scripts\Install-Fonts.ps1 [options]' 'Install or remove Nerd Fonts for the current user.' ([ordered]@{
        '-Font IDS' = 'font IDs separated by commas, or "all"'
        '-TerminalFont ID' = 'use one of them in Windows Terminal'
        '-SettingsPath FILE' = 'edit this settings.json instead of the default ones'
        '-Remove' = 'remove the named fonts'
        '-Yes' = 'do not ask'
        '-Status' = 'check installed fonts'
        '-List' = 'show font IDs'
    })
}

function Show-FontIds {
    foreach ($id in $Fonts.Keys) {
        '{0,-18} {1}' -f $id, $Fonts[$id].Face
    }
}

function Get-FontState {
    param([hashtable]$Entry)

    if ($Entry.Installed -eq $Entry.Total) {
        return 'installed'
    }

    if ($Entry.Installed) {
        return "$($Entry.Installed) of $($Entry.Total)"
    }

    return '--'
}

function Show-Status {
    $complete = @($inventory.Values | Where-Object { $_.Installed -eq $_.Total }).Count
    $any = @($inventory.Values | Where-Object { $_.Installed }).Count

    if (-not $any) {
        'Not installed'
    } elseif ($complete -eq $inventory.Count) {
        'Installed'
    } else {
        "$complete of $($inventory.Count)"
    }

    foreach ($id in $Fonts.Keys) {
        '  {0,-18} {1}' -f $id, (Get-FontState $inventory[$id])
    }
}

# Fonts that this user has at least one file of.
function Get-RemovableFonts {
    foreach ($id in $Fonts.Keys) {
        if ($inventory[$id].Paths.Count -or $inventory[$id].Names.Count) {
            $id
        }
    }
}

function New-FontPage {
    param([string]$Title, [string[]]$Ids)

    $choices = [ordered]@{}
    $details = @{}

    foreach ($id in $Ids) {
        $choices[$id] = $Fonts[$id].Name
        $details[$id] = Get-FontState $inventory[$id]
    }

    return New-Page Fonts $Title $choices $details -Multiple
}

function New-TerminalPage {
    param([hashtable]$Answers)

    if (-not $terminals.Count) {
        return
    }

    $choices = [ordered]@{ keep = 'Current font' }

    foreach ($id in $Answers.Fonts) {
        $choices[$id] = $Fonts[$id].Name
    }

    return New-Page Terminal 'Windows Terminal font' $choices
}

function Get-InstallFields {
    param([hashtable]$Answers)

    foreach ($id in $Answers.Fonts) {
        New-Field Fonts $Fonts[$id].Face
    }

    New-Field To (Get-FontFolder)

    if (-not (Find-Unpacker)) {
        New-Field Install '7-Zip'
    }

    if ($Answers.Terminal -and $Answers.Terminal -ne 'keep') {
        New-Field Terminal $Fonts[$Answers.Terminal].Face

        foreach ($settings in $terminals) {
            New-Field Edit $settings.Name
        }
    }
}

# Font settings in Windows Terminal that point to one of these fonts.
function Get-FontSettings {
    param([hashtable]$Settings, [string[]]$Ids)

    $faces = foreach ($id in $Ids) {
        $Fonts[$id].Face
    }

    Get-ManagedFields $Settings Fonts, OhMyPosh | Where-Object { $_.After -in $faces }
}

function Get-RemoveFields {
    param([hashtable]$Answers)

    foreach ($id in $Answers.Fonts) {
        New-Field Fonts $Fonts[$id].Face
    }

    New-Field From (Get-FontFolder)

    foreach ($settings in $terminals) {
        if (Get-FontSettings $settings $Answers.Fonts) {
            New-Field Edit $settings.Name
        }
    }
}

function Install-Fonts {
    param([hashtable]$Answers)

    $unpacker = Find-Unpacker

    if (-not $unpacker) {
        Install-WinGetPackage '7-Zip' '7zip.7zip'
        $unpacker = Find-Unpacker
    }

    if (-not $unpacker) {
        throw 'Could not find 7-Zip after installing it.'
    }

    $work = Join-Path ([IO.Path]::GetTempPath()) "dotfiles-$([guid]::NewGuid())"

    try {
        $null = [IO.Directory]::CreateDirectory($work)

        # Nothing is installed until every font has been downloaded and checked.
        $files = foreach ($id in $Answers.Fonts) {
            Get-FontPackage $id $unpacker $work
        }

        $paths = Install-FontPackage $files
    } finally {
        if ([IO.Directory]::Exists($work)) {
            [IO.Directory]::Delete($work, $true)
        }
    }

    Enable-FontFiles $paths
    Write-Step (Get-FontFolder)

    if ($Answers.Terminal -and $Answers.Terminal -ne 'keep') {
        foreach ($settings in $terminals) {
            Set-TerminalFont $settings $Fonts[$Answers.Terminal].Face
            Save-Settings $settings
        }
    }
}

function Remove-Fonts {
    param([hashtable]$Answers)

    $locked = 0

    foreach ($settings in $terminals) {
        $fields = @(Get-FontSettings $settings $Answers.Fonts)

        if ($fields.Count) {
            Remove-ManagedFields $settings $fields
            Save-Settings $settings
        }
    }

    foreach ($id in $Answers.Fonts) {
        Disable-FontFiles $inventory[$id].Paths
        $locked += Remove-FontPackage $inventory[$id]
        Write-Step $Fonts[$id].Name 'removed'
    }

    if ($locked) {
        Write-Note "$locked files are in use. Sign out, then remove the fonts again."
    }
}

if ($Help) {
    Show-Usage

    return
}

if ($List) {
    Show-FontIds

    return
}

Invoke-Setup {
    $inventory = Get-FontInventory

    if ($Status) {
        Show-Status

        return
    }

    $terminals = @(Open-TerminalSettings $SettingsPath)
    $removable = @(Get-RemovableFonts)
    $mode = Get-WizardMode $options $Yes
    $answers = @{ Fonts = @(Resolve-FontIds $Font); Terminal = $TerminalFont }

    if ($Remove -and $answers.Fonts.Count) {
        $answers.Fonts = @($answers.Fonts | Where-Object { $_ -in $removable })
    }

    if ($Remove -and (-not $removable.Count -or ($Font -and -not $answers.Fonts.Count))) {
        'Nothing to remove.'

        return
    }

    if (-not $answers.Fonts.Count) {
        if ($mode -eq 'yes') {
            throw '-Yes needs -Font with font IDs, or "all".'
        }

        $mode = 'menu'
    }

    if ($TerminalFont -and $TerminalFont -notin $answers.Fonts) {
        throw '-TerminalFont must be one of the fonts in -Font.'
    }

    if ($TerminalFont -and -not $terminals.Count) {
        throw 'Open Windows Terminal once, so it creates its settings.'
    }

    $operation = Invoke-Wizard @{
        Title = 'Fonts'
        Update = 'Install'
        Remove = 'Remove fonts'
        Mode = $mode
        Operation = if ($Remove) { 'remove' } else { 'install' }
        CanRemove = $removable.Count -gt 0
        Answers = $answers

        Pages = @(
            { New-FontPage 'Fonts' $Fonts.Keys }
            { New-TerminalPage $answers }
        )
        Review = { Get-InstallFields $answers }

        RemovePages = @( { New-FontPage 'Remove fonts' $removable } )
        RemoveReview = { Get-RemoveFields $answers }
    }

    if (-not $operation) {
        return
    }

    if ($operation -eq 'remove') {
        Write-Heading 'Remove fonts'
        Remove-Fonts $answers
    } else {
        Write-Heading 'Fonts'
        Install-Fonts $answers
    }
}
