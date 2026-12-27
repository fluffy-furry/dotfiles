#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$SettingsPath,
    [string]$VSCodeSettingsPath,
    [switch]$SkipInstall,
    [switch]$Status,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../lib/Setup.ps1')
. (Join-Path $PSScriptRoot '../lib/Settings.ps1')
. (Join-Path $PSScriptRoot '../lib/Packages.ps1')

$options = $PSBoundParameters
$profileId = '{d92cc4ba-b07c-4905-9fde-62ecec492131}'
$profileName = 'PowerShell 7'
$editorDefault = 'terminal.integrated.defaultProfile.windows'

function Show-Usage {
    Write-Usage '.\scripts\Install-PowerShell7.ps1 [options]' 'Install or update PowerShell 7 and make it the default shell.' ([ordered]@{
        '-SkipInstall' = 'only change the default shell'
        '-SettingsPath FILE' = 'edit this Windows Terminal settings.json'
        '-VSCodeSettingsPath FILE' = 'edit this VS Code settings.json'
        '-Remove' = 'put the old default shell back and keep PowerShell 7'
        '-Yes' = 'do not ask'
        '-Status' = 'check the current setup'
    })
}

# Naming one settings file leaves the other program alone.
function Open-EditorSettings {
    if ($VSCodeSettingsPath) {
        return Open-Settings (Get-FullPath $VSCodeSettingsPath)
    }

    if ($SettingsPath) {
        return
    }

    $editors = [ordered]@{
        'Code' = 'VS Code'
        'Code - Insiders' = 'VS Code Insiders'
        'VSCodium' = 'VSCodium'
    }

    foreach ($editor in $editors.Keys) {
        $folder = Join-Path $env:APPDATA "$editor\User"

        if (-not [IO.Directory]::Exists($folder)) {
            continue
        }

        Open-Settings (Join-Path $folder 'settings.json') "$($editors[$editor]) settings"

        # VS Code profiles with settings of their own.
        foreach ($file in Get-ChildItem -Path (Join-Path $folder 'profiles\*\settings.json') -File -ErrorAction SilentlyContinue) {
            Open-Settings $file.FullName "$($editors[$editor]) profile $($file.Directory.Name)"
        }
    }
}

function Get-TerminalProfile {
    param([hashtable]$Settings)

    $found = Find-TerminalProfile $Settings "guid:$profileId"

    if ($found) {
        return $found
    }

    return Find-TerminalProfile $Settings "name:$profileName"
}

function Test-TerminalDefault {
    param([hashtable]$Settings)

    $entry = Get-TerminalProfile $Settings

    return $entry -and $Settings.Root.defaultProfile -in $entry.guid, $entry.name
}

function Test-EditorDefault {
    param([hashtable]$Settings)

    return $Settings.Root[$editorDefault] -eq $profileName
}

function Show-Status {
    $defaults = @(
        $terminals | Where-Object { Test-TerminalDefault $_ }
        $editors | Where-Object { Test-EditorDefault $_ }
    )

    if (-not $program) {
        'Not installed'

        return
    }

    if ($defaults.Count -lt $terminals.Count + $editors.Count) {
        'Installed, not default'
    } else {
        'Installed'
    }

    "  $program"

    foreach ($settings in $defaults) {
        "  $($settings.Path)"
    }
}

function Get-InstallFields {
    if (-not $SkipInstall) {
        $label = if ($program) { 'Update' } else { 'Install' }
        New-Field $label 'PowerShell 7, asks for admin'
    }

    foreach ($settings in $terminals + $editors) {
        New-Field 'Default in' $settings.Name
    }

    if ($program -and (Test-ProfileBlocked $program)) {
        New-Field Allow 'PowerShell 7 scripts'
    }
}

function Get-RemoveFields {
    foreach ($settings in $managed) {
        New-Field Edit $settings.Name
    }

    New-Field Keep 'PowerShell 7'
}

function Set-TerminalDefault {
    param([hashtable]$Settings, [string]$Path)

    $command = "`"$Path`" -NoLogo"
    $entry = Get-TerminalProfile $Settings

    if ($entry) {
        Set-ManagedField $Settings PowerShell7 'commandline' $command -Row (Get-TerminalRow $entry)
    } else {
        $entry = [ordered]@{ guid = $profileId; name = $profileName; commandline = $command; hidden = $false }
        Add-ManagedItem $Settings PowerShell7 'profiles/list' $entry
    }

    $default = if ($entry.guid) { $entry.guid } else { $entry.name }
    Set-ManagedField $Settings PowerShell7 'defaultProfile' $default
}

function Set-EditorDefault {
    param([hashtable]$Settings, [string]$Path)

    $shell = [ordered]@{ path = $Path; args = @('-NoLogo') }

    # Tasks ignore the default profile and have a setting of their own.
    $tasks = [ordered]@{ path = $Path; args = @('-NoLogo', '-NoProfile') }

    Set-ManagedField $Settings PowerShell7 "terminal.integrated.profiles.windows/$profileName" $shell
    Set-ManagedField $Settings PowerShell7 $editorDefault $profileName
    Set-ManagedField $Settings PowerShell7 'terminal.integrated.automationProfile.windows' $tasks
}

function Install-PowerShell7 {
    if (-not $SkipInstall) {
        Install-WinGetPackage 'PowerShell 7' 'Microsoft.PowerShell'
    }

    $path = Find-PowerShell7

    if (-not $path) {
        throw 'Could not find PowerShell 7. Try again in a new window.'
    }

    if (Test-ProfileBlocked $path) {
        Enable-Profile 'PowerShell 7' $path
    }

    foreach ($settings in $terminals) {
        Set-TerminalDefault $settings $path
        Save-Settings $settings
    }

    foreach ($settings in $editors) {
        Set-EditorDefault $settings $path
        Save-Settings $settings
    }
}

# Older versions of this script set each part of the Terminal profile on its own,
# which leaves a profile with nothing but its name.
function Remove-BareProfile {
    param([hashtable]$Settings)

    $entry = Find-TerminalProfile $Settings "guid:$profileId"

    if ($entry -and $entry.PSBase.Count -eq 2 -and $entry.name -eq $profileName) {
        $list = @($Settings.Root.profiles.list | Where-Object { $_ -ne $entry })
        $Settings.Root.profiles.list = $list
    }
}

function Remove-Defaults {
    foreach ($settings in $managed) {
        Remove-ManagedFields $settings @(Get-ManagedFields $settings PowerShell7)
        Remove-BareProfile $settings
        Save-Settings $settings
    }
}

if ($Help) {
    Show-Usage

    return
}

Invoke-Setup {
    $program = Find-PowerShell7

    $terminals = @(
        if ($SettingsPath -or -not $VSCodeSettingsPath) {
            Open-TerminalSettings $SettingsPath
        }
    )

    $editors = @(Open-EditorSettings)

    if ($Status) {
        Show-Status

        return
    }

    $managed = @($terminals + $editors | Where-Object { Get-ManagedFields $_ PowerShell7 })

    if ($Remove -and -not $managed.Count) {
        'Nothing to remove.'

        return
    }

    $operation = Invoke-Wizard @{
        Title = 'PowerShell 7'
        Update = 'Update'
        Remove = 'Undo default shell'
        Mode = Get-WizardMode $options $Yes
        Operation = if ($Remove) { 'remove' } else { 'install' }
        CanRemove = $managed.Count -gt 0
        Answers = @{}

        Review = { Get-InstallFields }
        RemoveReview = { Get-RemoveFields }
    }

    if (-not $operation) {
        return
    }

    if ($operation -eq 'remove') {
        Write-Heading 'Undo default shell'
        Remove-Defaults
    } else {
        Write-Heading 'PowerShell 7'
        Install-PowerShell7
    }
}
