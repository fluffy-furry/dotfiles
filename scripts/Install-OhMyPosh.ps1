#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('catppuccin', 'frappe', 'latte', 'macchiato', 'mocha')]
    [string]$Flavor = 'catppuccin',
    [string]$SettingsPath,
    [string]$ProfilePath = $PROFILE,
    [string]$ThemeDirectory = (Join-Path $HOME '.poshthemes'),
    [switch]$InstallFont,
    [switch]$Status,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../lib/Setup.ps1')
. (Join-Path $PSScriptRoot '../lib/Prompt.ps1')
. (Join-Path $PSScriptRoot '../lib/Fonts.ps1')
. (Join-Path $PSScriptRoot '../lib/WindowsFonts.ps1')

try {
    if ($Help) {
        Write-Usage '.\scripts\Install-OhMyPosh.ps1 [options]' 'Manage a Catppuccin prompt for PowerShell.' ([ordered]@{
            '-Flavor <name>' = 'catppuccin (default), frappe, latte, macchiato, or mocha.'
            '-InstallFont' = 'Install Cascadia Mono Nerd Font and configure Windows Terminal.'
            '-SettingsPath <path>' = 'Use a specific Windows Terminal settings file.'
            '-ProfilePath <path>' = 'Use a specific PowerShell profile.'
            '-ThemeDirectory <dir>' = 'Store downloaded themes in this directory.'
            '-Status' = 'Check the binary, profile loader, themes and font settings.'
            '-Remove' = 'Undo the managed loader, unshared themes and Terminal face.'
            '-Yes' = 'Apply without confirmation.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Installed fonts are shared. Manage them separately with Install-Fonts.ps1.'
        return
    }

    $themes = [ordered]@{ catppuccin = 'Catppuccin' } + $PresetNames
    $paths = [ordered]@{}
    foreach ($id in $themes.Keys) {
        $filename = if ($id -eq 'catppuccin') { 'catppuccin.omp.json' } else { "catppuccin_$id.omp.json" }
        $paths[$id] = Join-Path (Resolve-FilePath $ThemeDirectory) $filename
    }
    $interactive = $Menu -or (-not $Yes -and -not $Remove -and -not $PSBoundParameters.Count)
    $allProfiles = $interactive -or ($Status -and -not $PSBoundParameters.ContainsKey('ProfilePath'))
    $terminal = Resolve-TerminalSettingsPath $SettingsPath -Optional
    $info = Get-PromptInventory OhMyPosh $ProfilePath $paths -AllProfiles:$allProfiles -TerminalPath $terminal
    if ($Status) { Show-PromptStatus $info; return }
    $picker = $null
    if ($interactive) {
        $pages = @(
            New-MenuPage Theme 'Oh My Posh theme' $themes
            New-MenuPage Font 'Oh My Posh font' ([ordered]@{
                leave = 'Leave fonts alone'
                install = 'Install Cascadia Mono Nerd Font'
            })
        )
        $picker = New-PromptPicker $info $pages
    }

    do {
        if ($picker) {
            if (-not (Read-SetupMenu $picker)) { return }
            $Remove = $picker.Removing
            if (-not $Remove) {
                $Flavor = $picker.Answers.Theme
                $InstallFont = $picker.Answers.Font -eq 'install'
            }
        }
        $selection = Get-PromptSelection $info $picker
        if ($Remove -and -not $selection.CanRemove) { Write-Unchanged 'No managed Oh My Posh setup to remove.'; return }
        Start-Review
        if ($Remove) {
            Write-PromptRemoval $info $selection
        } else {
            if ($selection.Problem) { throw $selection.Problem }
            $asset = $info.Assets[$Flavor.ToLowerInvariant()]
            if ($asset.Problem) { throw $asset.Problem }
            if ($asset.State -eq 'edited or replaced') { throw "Protected theme: $($asset.Path)" }
            Write-Field 'Theme' $themes[$Flavor]
            if ($asset.State -eq 'personal') { Write-Field 'Use existing' $asset.Path }
            else { Write-Field 'Config' $asset.Path }
            Write-Field 'Profile' $selection.Path
            if ($InstallFont) {
                if ($info.TerminalProblem) { throw $info.TerminalProblem }
                if (-not $info.Terminal.Target.File.Id) { throw 'Specify an existing Terminal settings path.' }
                $fonts = Get-FontInventory (Get-UserFontDirectory) 'cascadia-mono'
                Write-Field 'Terminal' $terminal
                Write-Field 'Font' 'Cascadia Mono Nerd Font (all profiles)'
            }
            if (-not $info.Program) { Write-Field 'Install' 'WinGet: JanDeDobbeleer.OhMyPosh (current user)' }
            if ($selection.Live.Loader) { Write-Field 'Replaces' 'Current prompt loader' }
        }
        $confirmed = Confirm-SettingsChange 'Oh My Posh' -Remove:$Remove -Yes:$Yes -Navigation $picker
    } while ($picker.Status -eq 'edit')
    if (-not $confirmed) { return }
    if ($Remove) { Invoke-PromptRemoval $info $selection; return }

    $checked = @($selection.Target, $asset.Target)
    if ($InstallFont) {
        $checked += $info.Terminal.Target
        $checked += $fonts.Styles.Target
        Set-TerminalFont $info.Terminal $FontCatalog['cascadia-mono'].Face $selection.Target.Key 'OhMyPosh'
    }
    Assert-Targets $checked
    $program = $info.Program
    if (-not $program) {
        Install-PromptProgram 'oh-my-posh' 'JanDeDobbeleer.OhMyPosh' -UserScope
        $program = Find-PromptProgram 'oh-my-posh'
        if (-not $program) { throw 'Oh My Posh was not found after installation. Open a new session and rerun this script.' }
    }
    $loader = "$($program.Call) init pwsh --config $(ConvertTo-PowerShellLiteral $asset.Path) | Invoke-Expression"
    $content = $null
    if ($asset.State -eq 'personal') {
        if (-not (Read-Settings $asset.Path).blocks) { throw "Existing theme has no blocks: $($asset.Path)" }
    } else {
        $themeName = [IO.Path]::GetFileName($asset.Path)
        Write-Step "Fetching $($themes[$Flavor]) prompt"
        $theme = Get-RemoteSettings "https://raw.githubusercontent.com/JanDeDobbeleer/oh-my-posh/main/themes/$themeName"
        if (-not $theme.blocks) { throw 'The downloaded prompt theme has no blocks.' }
        $content = ConvertTo-Json -InputObject $theme -Depth 100
    }
    $installed = @(Invoke-ChangeSet $checked {
        Save-PromptSetup $info $selection $loader $asset $content
        if ($InstallFont) {
            Install-FontSelection $fonts 'cascadia-mono'
            Save-SettingsDocument $info.Terminal
        }
    })
    if ($installed.Count) { Invoke-FontRefresh $installed }
    Write-Summary 'Oh My Posh configured'
    Write-ProfileHint $selection.Path
} catch {
    if ($Menu) { throw }
    Write-Failure $_.Exception.Message
    exit 1
}
