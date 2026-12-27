#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('catppuccin', 'frappe', 'latte', 'macchiato', 'mocha')]
    [string]$Flavor = 'catppuccin',
    [switch]$WindowsPowerShell,
    [switch]$Status,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../lib/Setup.ps1')
. (Join-Path $PSScriptRoot '../lib/Prompt.ps1')
. (Join-Path $PSScriptRoot '../lib/Download.ps1')

$options = $PSBoundParameters
$themeFolder = Join-Path $HOME '.poshthemes'
$themeUrl = 'https://raw.githubusercontent.com/JanDeDobbeleer/oh-my-posh/main/themes'
$themes = [ordered]@{ catppuccin = 'Catppuccin' }

foreach ($name in $Flavors.Keys) {
    $themes[$name] = $Flavors[$name]
}

function Show-Usage {
    Write-Usage '.\scripts\Install-OhMyPosh.ps1 [options]' 'Set up Oh My Posh in PowerShell.' ([ordered]@{
        '-Flavor NAME' = 'catppuccin (default), frappe, latte, macchiato or mocha'
        '-WindowsPowerShell' = 'use Windows PowerShell, even if PowerShell 7 is installed'
        '-Remove' = 'remove what this script set up'
        '-Yes' = 'do not ask'
        '-Status' = 'check the current setup'
    })
}

function Get-ThemeFile {
    param([string]$Name)

    if ($Name -eq 'catppuccin') {
        return 'catppuccin.omp.json'
    }

    return "catppuccin_$Name.omp.json"
}

# Name the theme that the profile loads, if it is one of ours.
function Get-ProfileTheme {
    $line = ($setup.Profiles | Where-Object { $_.Enabled } | Select-Object -First 1).Loader.Text

    foreach ($name in $themes.Keys) {
        if ($line -and $line.Contains((Get-ThemeFile $name))) {
            return $themes[$name]
        }
    }
}

# Themes that still have the contents this script gave them.
function Get-OwnedThemes {
    foreach ($name in $themes.Keys) {
        $path = Join-Path $themeFolder (Get-ThemeFile $name)

        if (Test-CreatedFile $path OhMyPosh) {
            $path
        }
    }
}

function Get-LoaderLine {
    param([string]$Name)

    $call = if ($setup.Program) { $setup.Program.Call } else { 'oh-my-posh' }

    return "$call init pwsh --config `"`$HOME\.poshthemes\$(Get-ThemeFile $Name)`" | Invoke-Expression"
}

function Get-InstallFields {
    param([hashtable]$Answers)

    $theme = Join-Path $themeFolder (Get-ThemeFile $Answers.Theme)
    New-Field Theme $themes[$Answers.Theme]

    if (-not $setup.Program) {
        New-Field Install 'Oh My Posh'
    }

    if (Test-ProfileChange $setup.Target OhMyPosh (Get-LoaderLine $Answers.Theme)) {
        New-Field Edit $setup.Target.Shell.Profile
    }

    New-Field Edit $theme

    if ([IO.File]::Exists($theme) -and $theme -notin $owned) {
        New-Field Backup "$theme$BackupSuffix"
    }

    if (Test-ProfileBlocked $setup.Target.Shell.Path) {
        New-Field Allow "$($setup.Target.Shell.Name) scripts"
    }
}

function Get-RemoveFields {
    foreach ($state in $setup.Profiles | Where-Object { $_.CanRemove }) {
        New-Field Edit $state.Shell.Profile
    }

    foreach ($path in $owned) {
        $label = if ([IO.File]::Exists("$path$BackupSuffix")) { 'Restore' } else { 'Delete' }
        New-Field $label $path
    }
}

function Install-OhMyPosh {
    param([string]$Name)

    if (-not $setup.Program) {
        Install-WinGetPackage 'Oh My Posh' 'JanDeDobbeleer.OhMyPosh'
        $setup.Program = Find-Program 'oh-my-posh'
    }

    if (-not $setup.Program) {
        throw 'Could not find Oh My Posh after installing it. Try again in a new window.'
    }

    $file = Get-ThemeFile $Name
    $bytes = Read-Download "$themeUrl/$file"

    if (-not (ConvertFrom-JsonText ([Text.Encoding]::UTF8.GetString($bytes))).blocks) {
        throw "$file is not a theme."
    }

    Save-CreatedFile (Join-Path $themeFolder $file) OhMyPosh $bytes

    $shell = $setup.Target.Shell

    if (Test-ProfileBlocked $shell.Path) {
        Enable-Profile $shell.Name $shell.Path
    }

    Install-Loader $setup.Target OhMyPosh (Get-LoaderLine $Name)
    Write-Note 'Open a new window to see it.'
}

function Remove-OhMyPosh {
    foreach ($state in $setup.Profiles | Where-Object { $_.CanRemove }) {
        Remove-Loader $state
    }

    foreach ($path in $owned) {
        Remove-CreatedFile $path OhMyPosh
    }
}

if ($Help) {
    Show-Usage

    return
}

Invoke-Setup {
    $setup = Get-PromptSetup OhMyPosh 'oh-my-posh' $WindowsPowerShell

    if ($Status) {
        Write-PromptStatus $setup (Get-ProfileTheme)

        return
    }

    $owned = @(Get-OwnedThemes)
    $canRemove = $owned.Count -gt 0 -or $setup.Profiles.CanRemove -contains $true

    if ($Remove -and -not $canRemove) {
        'Nothing to remove.'

        return
    }

    $answers = @{ Theme = $Flavor.ToLowerInvariant() }

    $operation = Invoke-Wizard @{
        Title = 'Oh My Posh'
        Update = 'Change theme'
        Remove = 'Remove Oh My Posh'
        Mode = Get-WizardMode $options $Yes
        Operation = if ($Remove) { 'remove' } else { 'install' }
        CanRemove = $canRemove
        Answers = $answers

        Pages = @( { Add-ShellSwitch (New-Page Theme 'Theme' $themes) $setup } )
        Review = { Get-InstallFields $answers }
        RemoveReview = { Get-RemoveFields }
    }

    if (-not $operation) {
        return
    }

    if ($operation -eq 'remove') {
        Write-Heading 'Remove Oh My Posh'
        Remove-OhMyPosh
    } else {
        Write-Heading 'Oh My Posh'
        Install-OhMyPosh $answers.Theme
    }
}
