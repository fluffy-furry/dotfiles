#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('frappe', 'latte', 'macchiato', 'mocha')]
    [string]$Flavor = 'frappe',
    [string]$ProfilePath = $PROFILE,
    [switch]$KeepConfig,
    [switch]$Status,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../lib/Setup.ps1')
. (Join-Path $PSScriptRoot '../lib/Prompt.ps1')

function New-StarshipConfig {
    param([string]$Executable, [string]$Palette)

    # Native redirection in Windows PowerShell would re-encode the Nerd Font glyphs.
    $temporary = [IO.Path]::GetTempFileName()
    try {
        Invoke-CheckedCommand $Executable @('preset', 'catppuccin-powerline', '--output', $temporary, '--force') | Out-Null
        $preset = [IO.File]::ReadAllText($temporary, [Text.UTF8Encoding]::new($false, $true))
    } finally {
        [IO.File]::Delete($temporary)
    }

    $paletteLine = [regex]'(?m)^palette[ \t]*=[^\r\n]*'
    $pointed = "[$([char]0xE0B0)]"
    $rounded = "[$([char]0xE0B4)]"
    if ($paletteLine.Matches($preset).Count -ne 1 -or
        -not $preset.Contains("[palettes.catppuccin_$Palette]") -or -not $preset.Contains($pointed)) {
        throw 'This Starship preset is missing its palette or separators. Upgrade Starship and try again.'
    }

    $preset = $paletteLine.Replace($preset, "palette = 'catppuccin_$Palette'").Replace($pointed, $rounded)
    if ([regex]::Matches($preset, '\$username').Count -ne 1 -or $preset.Contains('[hostname]')) {
        throw 'The Starship preset has an unexpected username or hostname format. No settings were changed.'
    }
    $preset = $preset.Replace('$username', '$username$hostname') + @'

[hostname]
ssh_only = false
trim_at = "."
style = "bg:red fg:crust"
format = "[@$hostname]($style)"
'@
    return $preset.TrimEnd() + "`n"
}

try {
    if ($Help) {
        Write-Usage '.\scripts\Install-Starship.ps1 [options]' 'Manage Starship in a PowerShell profile.' ([ordered]@{
            '-Flavor <name>' = 'Catppuccin: frappe (default), latte, macchiato, or mocha.'
            '-KeepConfig' = 'Leave the Starship config alone.'
            '-ProfilePath <path>' = 'Use a specific PowerShell profile.'
            '-Status' = 'Check the binary, profile loader and preset.'
            '-Remove' = 'Undo the managed loader and remove an unchanged, unshared preset.'
            '-Yes' = 'Apply without confirmation.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Uses STARSHIP_CONFIG or ~/.config/starship.toml. Icons need a Nerd Font.'
        return
    }

    $config = if ($env:STARSHIP_CONFIG) { Resolve-FilePath $env:STARSHIP_CONFIG } else { Join-Path $HOME '.config/starship.toml' }
    $interactive = $Menu -or (-not $Yes -and -not $Remove -and -not $PSBoundParameters.Count)
    $allProfiles = $interactive -or ($Status -and -not $PSBoundParameters.ContainsKey('ProfilePath'))
    $info = Get-PromptInventory Starship $ProfilePath @{ preset = $config } -AllProfiles:$allProfiles
    if ($Status) { Show-PromptStatus $info; return }
    $asset = $info.Assets.preset
    $picker = $null
    if ($interactive) {
        $choices = [ordered]@{}
        if ($asset.State -in 'absent', 'managed') { $choices += $PresetNames }
        $choices['keep'] = 'Keep my Starship config'
        $picker = New-PromptPicker $info (New-MenuPage Preset 'Starship' $choices)
    }

    do {
        if ($picker) {
            if (-not (Read-SetupMenu $picker)) { return }
            $Remove = $picker.Removing
            $KeepConfig = $picker.Answers.Preset -eq 'keep'
            if (-not ($KeepConfig -or $Remove)) { $Flavor = $picker.Answers.Preset }
        }
        $selection = Get-PromptSelection $info $picker
        if ($Remove -and $KeepConfig) { $selection.Assets = @() }
        if ($Remove -and -not ($selection.UndoLoader -or $selection.Assets.Count)) {
            Write-Unchanged 'No managed Starship setup to remove.'
            return
        }
        Start-Review
        if ($Remove) {
            Write-PromptRemoval $info $selection
        } else {
            if ($selection.Problem) { throw $selection.Problem }
            if (-not $KeepConfig -and $asset.State -notin 'managed', 'absent') {
                throw "Protected Starship config: $config. Use -KeepConfig to leave it alone."
            }
            $label = if ($KeepConfig) { 'Keep current settings' } else { "Catppuccin $($PresetNames[$Flavor])" }
            Write-Field 'Preset' $label
            Write-Field 'Config' $config
            Write-Field 'Profile' $selection.Path
            if (-not $info.Program) { Write-Field 'Install' 'WinGet: Starship.Starship' }
            if ($selection.Live.Owner -eq 'OhMyPosh') { Write-Field 'Replaces' 'Oh My Posh loader' }
        }
        $confirmed = Confirm-SettingsChange 'Starship' -Remove:$Remove -Yes:$Yes -Navigation $picker
    } while ($picker.Status -eq 'edit')
    if (-not $confirmed) { return }
    if ($Remove) { Invoke-PromptRemoval $info $selection; return }

    $checked = @($selection.Target)
    if (-not $KeepConfig) { $checked += $asset.Target }
    Assert-Targets $checked
    $program = $info.Program
    if (-not $program) {
        Install-PromptProgram 'starship' 'Starship.Starship'
        $program = Find-PromptProgram 'starship'
        if (-not $program) { throw 'Starship was not found after installation. Open a new session and rerun this script.' }
    }
    $loader = "Invoke-Expression ($($program.Call) init powershell)"
    if (-not $selection.Managed -and $selection.Live.Owner -eq 'Starship') { $loader = $selection.Live.Loader }
    $content = if (-not $KeepConfig) { New-StarshipConfig $program.Path $Flavor.ToLowerInvariant() }
    Invoke-ChangeSet $checked { Save-PromptSetup $info $selection $loader $asset $content }
    Write-Summary 'Starship configured'
    Write-ProfileHint $selection.Path
} catch {
    if ($Menu) { throw }
    Write-Failure $_.Exception.Message
    exit 1
}
