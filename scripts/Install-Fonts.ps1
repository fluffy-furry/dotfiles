#Requires -Version 5.1
[CmdletBinding()]
param(
    [string[]]$Font,
    [string]$TerminalFont,
    [string]$SettingsPath,
    [switch]$List,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../lib/Setup.ps1')
. (Join-Path $PSScriptRoot '../lib/Fonts.ps1')
. (Join-Path $PSScriptRoot '../lib/WindowsFonts.ps1')

function Install-FontSelection {
    param([string[]]$Ids, [string]$Directory, [string]$Terminal, [string]$Face)

    if ($Terminal) {
        $original = (Get-FileHash -LiteralPath $Terminal -Algorithm SHA256).Hash
        $settings = Read-Settings $Terminal
        $before = ConvertTo-Json -InputObject $settings -Depth 100
        Set-TerminalFont $settings $Face
        $after = ConvertTo-Json -InputObject $settings -Depth 100
    }

    $work = Join-Path ([IO.Path]::GetTempPath()) ('dotfiles-fonts-' + [guid]::NewGuid())
    [void][IO.Directory]::CreateDirectory($work)
    try {
        $files = @(foreach ($id in $Ids) {
            Get-FontFile $id $work
        })
        $installed = @(Install-UserFontSet $files $Directory)
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force
    }

    if ($installed.Count) {
        Write-Status 'Register fonts for this user' "$($installed.Count) styles" Green
        Invoke-FontRefresh $installed
    } else {
        Write-Status 'Font files and registrations' 'current' Info
    }

    if ($Terminal -and $before -cne $after) {
        if ((Get-FileHash -LiteralPath $Terminal -Algorithm SHA256).Hash -ne $original) {
            throw 'Fonts are installed, but Terminal settings changed during setup. Rerun to apply the font.'
        }
        Save-OriginalFile $Terminal
        Write-AtomicText $Terminal $after
        Write-Status 'Configure Windows Terminal font'
    } elseif (-not $installed.Count) {
        Write-Unchanged 'The selected fonts and settings are current.'
        return
    }

    Write-Summary 'Nerd Fonts configured'
}

try {
    if ($Help) {
        Write-Usage '.\scripts\Install-Fonts.ps1 [options]' 'Install Nerd Fonts for the current Windows user.' ([ordered]@{
            '-Font <ids>' = 'Choose one ID, a comma-separated list, or all.'
            '-TerminalFont <id>' = 'Use one selected font for every Windows Terminal profile.'
            '-SettingsPath <path>' = 'Choose a Terminal settings file with -TerminalFont.'
            '-List' = 'Show font IDs and families.'
            '-Yes' = 'Apply an explicit -Font selection without confirmation.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Without -Font, use Space to check families, Enter to continue and Esc to go back.'
        Write-Detail 'Requires Windows 10 1809 or later and tar.exe with XZ support or 7-Zip.'
        Write-Detail 'Example: .\scripts\Install-Fonts.ps1 -Font all -TerminalFont jetbrains-mono'
        return
    }

    if ($List) {
        foreach ($id in $FontCatalog.Keys) {
            '{0,-18} {1}' -f $id, $FontCatalog[$id].Label
        }
        return
    }

    $picker = $null
    if (-not $PSBoundParameters.ContainsKey('Font')) {
        if ($Yes -or $TerminalFont -or $SettingsPath) {
            throw 'Supply -Font with these options. Use -List to see font IDs.'
        }
        Assert-PromptTerminal 'Use -Font and -Yes to install without prompts.'
        $picker = if ($Menu) { $Menu } else { @{ Title = 'Nerd Fonts' } }
        if (-not $picker.Pages) { $picker.Pages = New-FontMenu }
    } else {
        Write-Section 'Nerd Fonts for the current user'
        $selected = @(Resolve-FontSelection $Font)
        if ($TerminalFont -and $TerminalFont -notin $selected) {
            throw '-TerminalFont must name one font selected with -Font.'
        }
        if ($SettingsPath -and -not $TerminalFont) {
            throw '-SettingsPath requires -TerminalFont.'
        }
    }

    do {
        if ($picker) {
            if (-not (Read-SetupMenu $picker)) { return }
            $selected = $picker.Answers.Fonts
            $TerminalFont = if ($picker.Answers.Terminal -ne 'leave') { $picker.Answers.Terminal }
        }

        $directory = Get-UserFontDirectory
        foreach ($id in $selected) {
            $family = $FontCatalog[$id]
            Write-Field 'Family' "$($family.Label) ($($family.Styles) styles)" -StandardError
        }
        Write-Field 'Install to' $directory -StandardError

        $terminal = $null
        $face = $null
        if ($TerminalFont) {
            $face = $FontCatalog[$TerminalFont].Face
            $terminal = Resolve-TerminalSettingsPath $SettingsPath
            Write-Field 'Terminal' $terminal -StandardError
            Write-Field 'Font face' "$face (all profiles)" -StandardError
        } else {
            Write-Field 'Terminal' 'Leave settings alone' -StandardError
        }

        $confirmed = Confirm-SettingsChange -Yes:$Yes -Navigation $picker
    } while (-not $Menu -and $picker.Status -eq 'edit')

    if ($confirmed) {
        Install-FontSelection -Ids $selected -Directory $directory -Terminal $terminal -Face $face
    }
} catch {
    if ($Menu) { throw }
    Write-Failure $_.Exception.Message
    exit 1
}
