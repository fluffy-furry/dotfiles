#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('frappe', 'latte', 'macchiato', 'mocha')]
    [string]$Flavor = 'frappe',
    [switch]$KeepConfig,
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

$options = $PSBoundParameters

function Show-Usage {
    Write-Usage '.\scripts\Install-Starship.ps1 [options]' 'Set up Starship in PowerShell.' ([ordered]@{
        '-Flavor NAME' = 'frappe (default), latte, macchiato or mocha'
        '-KeepConfig' = 'keep your current Starship config'
        '-WindowsPowerShell' = 'use Windows PowerShell, even if PowerShell 7 is installed'
        '-Remove' = 'remove what this script set up'
        '-Yes' = 'do not ask'
        '-Status' = 'check the current setup'
    })
}

function Get-ConfigPath {
    if ($env:STARSHIP_CONFIG) {
        return $env:STARSHIP_CONFIG
    }

    return Join-Path $HOME '.config/starship.toml'
}

# Name the Catppuccin flavor in the current config, if it has one.
function Get-ConfigFlavor {
    if (-not [IO.File]::Exists($config)) {
        return
    }

    if ([IO.File]::ReadAllText($config) -match '(?m)^palette\s*=\s*[''"]catppuccin_(\w+)[''"]') {
        return $Flavors[$Matches[1]]
    }
}

function New-FlavorPage {
    $choices = [ordered]@{}

    foreach ($name in $Flavors.Keys) {
        $choices[$name] = $Flavors[$name]
    }

    # There is nothing to keep on a fresh machine.
    if ([IO.File]::Exists($config)) {
        $choices.keep = 'Current config'
    }

    return Add-ShellSwitch (New-Page Flavor 'Catppuccin flavor' $choices) $setup
}

function Get-InstallFields {
    param([hashtable]$Answers)

    $title = if ($Answers.Flavor -eq 'keep') { 'Current config' } else { $Flavors[$Answers.Flavor] }
    New-Field Flavor $title

    if (-not $setup.Program) {
        New-Field Install 'Starship'
    }

    if (Test-ProfileChange $setup.Target Starship (Get-LoaderLine)) {
        New-Field Edit $setup.Target.Shell.Profile
    }

    if ($Answers.Flavor -ne 'keep') {
        New-Field Edit $config

        if ([IO.File]::Exists($config) -and -not $ownsConfig) {
            New-Field Backup "$config$BackupSuffix"
        }
    }

    if (Test-ProfileBlocked $setup.Target.Shell.Path) {
        New-Field Allow "$($setup.Target.Shell.Name) scripts"
    }
}

function Get-RemoveFields {
    foreach ($state in $setup.Profiles | Where-Object { $_.CanRemove }) {
        New-Field Edit $state.Shell.Profile
    }

    if ($ownsConfig) {
        $label = if ([IO.File]::Exists("$config$BackupSuffix")) { 'Restore' } else { 'Delete' }
        New-Field $label $config
    }
}

function Get-LoaderLine {
    $call = if ($setup.Program) { $setup.Program.Call } else { 'starship' }

    if (-not $call.StartsWith('&')) {
        $call = "&$call"
    }

    return "Invoke-Expression ($call init powershell)"
}

# Start from Starship's own preset, then switch the flavor, round the ends and add the hostname.
function New-StarshipConfig {
    param([string]$Name)

    $file = [IO.Path]::GetTempFileName()

    try {
        # Let Starship write the file, because Windows PowerShell garbles icons in a pipe.
        $arguments = 'preset', 'catppuccin-powerline', '--output', $file, '--force'
        Invoke-Program 'Starship preset' $setup.Program.Path $arguments -Silent

        $text = [IO.File]::ReadAllText($file)
    } finally {
        [IO.File]::Delete($file)
    }

    $palette = [regex]'(?m)^palette[ \t]*=[^\r\n]*'
    $arrow = "[$([char]0xE0B0)]"
    $halfCircle = "[$([char]0xE0B4)]"

    $expected = $palette.IsMatch($text) -and
        $text.Contains("[palettes.catppuccin_$Name]") -and
        $text.Contains($arrow) -and
        $text.Contains('$username') -and
        -not $text.Contains('[hostname]')

    if (-not $expected) {
        throw 'The Catppuccin preset changed, so this script needs an update.'
    }

    $text = $palette.Replace($text, "palette = 'catppuccin_$Name'")
    $text = $text.Replace($arrow, $halfCircle).Replace('$username', '$username$hostname')

    return $text.TrimEnd() + @'


[hostname]
ssh_only = false
trim_at = "."
style = "bg:red fg:crust"
format = "[@$hostname]($style)"

'@
}

function Install-Starship {
    param([string]$Name)

    if (-not $setup.Program) {
        Install-WinGetPackage 'Starship' 'Starship.Starship'
        $setup.Program = Find-Program 'starship'
    }

    if (-not $setup.Program) {
        throw 'Could not find Starship after installing it. Try again in a new window.'
    }

    if ($Name -ne 'keep') {
        $text = New-StarshipConfig $Name
        Save-CreatedFile $config Starship ([Text.Encoding]::UTF8.GetBytes($text))
    }

    $shell = $setup.Target.Shell

    if (Test-ProfileBlocked $shell.Path) {
        Enable-Profile $shell.Name $shell.Path
    }

    Install-Loader $setup.Target Starship (Get-LoaderLine)
    Write-Note 'Open a new window to see it.'
}

function Remove-Starship {
    foreach ($state in $setup.Profiles | Where-Object { $_.CanRemove }) {
        Remove-Loader $state
    }

    if ($ownsConfig) {
        Remove-CreatedFile $config Starship
    }
}

if ($Help) {
    Show-Usage

    return
}

Invoke-Setup {
    $config = Get-ConfigPath
    $setup = Get-PromptSetup Starship 'starship' $WindowsPowerShell

    if ($Status) {
        Write-PromptStatus $setup (Get-ConfigFlavor)

        return
    }

    $ownsConfig = Test-CreatedFile $config Starship
    $canRemove = $ownsConfig -or $setup.Profiles.CanRemove -contains $true

    if ($Remove -and -not $canRemove) {
        'Nothing to remove.'

        return
    }

    $answers = @{ Flavor = if ($KeepConfig) { 'keep' } else { $Flavor } }

    $operation = Invoke-Wizard @{
        Title = 'Starship'
        Update = 'Change flavor'
        Remove = 'Remove Starship'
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
        Write-Heading 'Remove Starship'
        Remove-Starship
    } else {
        Write-Heading 'Starship'
        Install-Starship $answers.Flavor
    }
}
