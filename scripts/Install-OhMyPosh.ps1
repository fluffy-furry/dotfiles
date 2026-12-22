#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('catppuccin', 'frappe', 'latte', 'macchiato', 'mocha')]
    [string]$Flavor = 'catppuccin',
    [string]$SettingsPath,
    [string]$ProfilePath = $PROFILE,
    [string]$ThemeDirectory = (Join-Path $HOME '.poshthemes'),
    [switch]$InstallFont,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../lib/Setup.ps1')
. (Join-Path $PSScriptRoot '../lib/Prompt.ps1')

try {
    if ($Help) {
        Write-Usage '.\scripts\Install-OhMyPosh.ps1 [options]' 'Set up a Catppuccin prompt for PowerShell.' ([ordered]@{
            '-Flavor <name>' = 'catppuccin (default), frappe, latte, macchiato, or mocha.'
            '-InstallFont' = 'Install Cascadia Mono Nerd Font and configure Windows Terminal.'
            '-SettingsPath <path>' = 'Use a specific Windows Terminal settings file.'
            '-ProfilePath <path>' = 'Use a specific PowerShell profile.'
            '-ThemeDirectory <dir>' = 'Store downloaded themes in this directory.'
            '-Remove' = 'Restore the original profile and any Terminal settings snapshot.'
            '-Yes' = 'Skip confirmation when restoring with -Remove.'
            '-Help' = 'Show this help.'
        })
        return
    }

    if ($Menu) {
        if (-not $Menu.Pages) {
            $themes = [ordered]@{ catppuccin = 'Catppuccin' } + $PresetNames
            $themes['restore'] = 'Restore profile and Terminal snapshots'
            $Menu.Pages = @(
                Get-ProfilePage
                New-MenuPage -Name Theme -Title 'Oh My Posh theme' -Choices $themes
                New-MenuPage -Name Font -Title 'Oh My Posh font' -Choices ([ordered]@{
                    leave = 'Leave fonts alone'
                    install = 'Install Cascadia Mono Nerd Font'
                }) -Hint 'If installed, this becomes the font for all Terminal profiles.'
            )
        }
        if (-not (Read-SetupMenu $Menu)) { return }

        if ($Menu.Answers.Profile) { $ProfilePath = $Menu.Answers.Profile }
        $Remove = $Menu.Answers.Theme -eq 'restore'
        if (-not $Remove) {
            $Flavor = $Menu.Answers.Theme
            $InstallFont = $Menu.Answers.Font -eq 'install'
        }
    } else {
        Write-Section 'Oh My Posh prompt'
    }

    $ProfilePath = Resolve-FilePath $ProfilePath
    if ($Remove) {
        $terminal = Resolve-TerminalSettingsPath $SettingsPath -Optional
        if ($terminal -and (Test-Path -LiteralPath "$terminal.dotfiles.bak" -PathType Leaf)) {
            Restore-PromptProfile $ProfilePath -TerminalPath $terminal -Yes:$Yes
        } else {
            Restore-PromptProfile $ProfilePath -Yes:$Yes
        }
        return
    }

    $Flavor = $Flavor.ToLowerInvariant()
    $label = 'Catppuccin'
    $themeName = 'catppuccin.omp.json'
    if ($Flavor -ne 'catppuccin') {
        $label += " $($PresetNames[$Flavor])"
        $themeName = "catppuccin_$Flavor.omp.json"
    }
    $themePath = Join-Path (Resolve-FilePath $ThemeDirectory) $themeName

    Write-Field 'Theme' $label
    Write-Field 'Config' $themePath
    Write-Field 'Profile' $ProfilePath

    $fontFace = 'CaskaydiaMono Nerd Font Mono'
    if ($InstallFont) {
        $SettingsPath = Resolve-TerminalSettingsPath $SettingsPath
        Write-Field 'Terminal' $SettingsPath
        Write-Field 'Font' "$fontFace (all Terminal profiles)"
    }

    $program = Find-PromptProgram 'oh-my-posh'
    if (-not $program) {
        Write-Field 'Install' 'WinGet: JanDeDobbeleer.OhMyPosh (current user)'
    }
    Write-Detail 'Replaces the Starship or Oh My Posh loader in this profile.'

    if ($Menu -and -not (Confirm-SettingsChange)) {
        return
    }

    if ($InstallFont) {
        $settings = Read-Settings $SettingsPath
        Set-TerminalFont $settings $fontFace
    }

    if (-not $program) {
        Install-PromptProgram 'oh-my-posh' 'JanDeDobbeleer.OhMyPosh' -UserScope
        $program = Find-PromptProgram 'oh-my-posh'
        if (-not $program) {
            throw 'Oh My Posh was not found after installation. Open a new PowerShell session and rerun this script.'
        }
        Write-Status 'Install Oh My Posh'
    } else {
        Write-Status 'Use existing Oh My Posh'
    }

    $loader = "$($program.Call) init pwsh --config $(ConvertTo-PowerShellLiteral $themePath) | Invoke-Expression"
    $update = Get-PromptUpdate $ProfilePath $loader

    Write-Step "Fetching $label prompt"
    $theme = Get-RemoteSettings "https://raw.githubusercontent.com/JanDeDobbeleer/oh-my-posh/main/themes/$themeName"
    if (-not $theme.blocks) {
        throw 'The downloaded prompt theme has no blocks.'
    }

    if ($InstallFont) {
        Invoke-CheckedCommand $program.Path @('font', 'install', 'CascadiaMono')
        Save-OriginalFile $SettingsPath
        Write-AtomicText $SettingsPath (ConvertTo-Json -InputObject $settings -Depth 100)
        Write-Status 'Configure Windows Terminal font'
    }

    Write-AtomicText $themePath (ConvertTo-Json -InputObject $theme -Depth 100)
    Write-Status "Write $themeName"
    Save-PromptUpdate $update

    Write-Summary 'Oh My Posh configured'
    Write-ProfileHint $ProfilePath
} catch {
    if ($Menu) { throw }
    Write-Failure $_.Exception.Message
    exit 1
}
