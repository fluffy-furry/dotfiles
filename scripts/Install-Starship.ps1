#Requires -Version 5.1
[CmdletBinding()]
param(
    [ValidateSet('frappe', 'latte', 'macchiato', 'mocha')]
    [string]$Flavor = 'frappe',
    [string]$ProfilePath = $PROFILE,
    [switch]$KeepConfig,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../lib/Setup.ps1')
. (Join-Path $PSScriptRoot '../lib/Prompt.ps1')

$marker = '# Managed by Install-Starship.ps1; local changes will be replaced.'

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
        -not $preset.Contains("[palettes.catppuccin_$Palette]") -or
        -not $preset.Contains($pointed)) {
        throw 'This Starship preset is missing its palette or separators. Upgrade Starship and try again.'
    }

    $preset = $paletteLine.Replace($preset, "palette = 'catppuccin_$Palette'")
    return $marker + "`n" + $preset.Replace($pointed, $rounded)
}

function Assert-StarshipConfig {
    param([string]$Path)

    if (Test-Path -LiteralPath $Path) {
        $firstLine = [IO.File]::ReadLines($Path) | Select-Object -First 1
        if ($firstLine -cne $marker) {
            throw "Refusing to replace a personal Starship config: $Path. Use -KeepConfig to leave it alone."
        }
    }
}

try {
    if ($Help) {
        Write-Usage '.\scripts\Install-Starship.ps1 [options]' 'Install Starship and enable it in the current PowerShell profile.' ([ordered]@{
            '-Flavor <name>' = 'Catppuccin: frappe (default), latte, macchiato, or mocha.'
            '-KeepConfig' = 'Enable Starship without writing a preset.'
            '-ProfilePath <path>' = 'Use a specific PowerShell profile.'
            '-Remove' = 'Restore the original profile. Keep Starship and its config.'
            '-Yes' = 'Skip confirmation when restoring with -Remove.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Uses STARSHIP_CONFIG or ~/.config/starship.toml. Icons need a Nerd Font.'
        return
    }

    if ($Menu) {
        if (-not $Menu.Pages) {
            $choices = $PresetNames + [ordered]@{
                keep = 'Keep my Starship config'
                restore = 'Restore the original profile'
            }
            $Menu.Pages = @(
                Get-ProfilePage
                New-MenuPage -Name Preset -Title 'Starship' -Choices $choices `
                    -Hint 'Catppuccin Powerline with rounded separators and a clock.'
            )
        }
        if (-not (Read-SetupMenu $Menu)) { return }

        if ($Menu.Answers.Profile) { $ProfilePath = $Menu.Answers.Profile }
        $choice = $Menu.Answers.Preset
        $KeepConfig = $choice -eq 'keep'
        $Remove = $choice -eq 'restore'
        if (-not ($KeepConfig -or $Remove)) { $Flavor = $choice }
    } else {
        Write-Section 'Starship prompt'
    }

    $ProfilePath = Resolve-FilePath $ProfilePath
    if ($Remove) {
        Restore-PromptProfile $ProfilePath -Yes:$Yes
        return
    }

    $Flavor = $Flavor.ToLowerInvariant()
    $config = if ($env:STARSHIP_CONFIG) {
        Resolve-FilePath $env:STARSHIP_CONFIG
    } else {
        Join-Path $HOME '.config/starship.toml'
    }

    if ($KeepConfig) {
        Write-Field 'Preset' 'Keep current settings'
    } else {
        Write-Field 'Preset' "Catppuccin $($PresetNames[$Flavor]), rounded separators"
    }
    Write-Field 'Config' $config
    Write-Field 'Profile' $ProfilePath

    $program = Find-PromptProgram 'starship'
    if (-not $program) {
        Write-Field 'Install' 'WinGet: Starship.Starship'
    }
    Write-Detail 'Replaces the Oh My Posh or Starship loader. Icons need a Nerd Font.'

    if ($Menu -and -not (Confirm-SettingsChange)) {
        return
    }

    if (-not $KeepConfig) {
        Assert-StarshipConfig $config
    }

    if (-not $program) {
        Install-PromptProgram 'starship' 'Starship.Starship'
        $program = Find-PromptProgram 'starship'
        if (-not $program) {
            throw 'Starship was not found after installation. Open a new PowerShell session and rerun this script.'
        }
        Write-Status 'Install Starship'
    } else {
        Write-Status 'Use existing Starship'
    }

    $update = Get-PromptUpdate $ProfilePath "Invoke-Expression ($($program.Call) init powershell)"
    if (-not $KeepConfig) {
        $content = New-StarshipConfig $program.Path $Flavor
        Assert-StarshipConfig $config
        if (-not [IO.File]::Exists($config) -or [IO.File]::ReadAllText($config) -cne $content) {
            Write-AtomicText $config $content
            Write-Status "Write $([IO.Path]::GetFileName($config))"
        } else {
            Write-Status 'Starship config' 'current' Info
        }
    }

    Save-PromptUpdate $update
    Write-Summary 'Starship configured'
    Write-ProfileHint $ProfilePath
} catch {
    if ($Menu) { throw }
    Write-Failure $_.Exception.Message
    exit 1
}
