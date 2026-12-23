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
. (Join-Path $PSScriptRoot '../lib/Fonts.ps1')
. (Join-Path $PSScriptRoot '../lib/WindowsFonts.ps1')

function Show-FontStatus {
    param($Inventory)

    $complete = $partial = $protected = 0
    $details = foreach ($id in $FontCatalog.Keys) {
        $family = $FontCatalog[$id]
        $stats = $Inventory.Families[$id]
        if ($stats.Count -eq $family.Styles) { $complete++ }
        elseif ($stats.Count -or $stats.Protected) { $partial++ }
        $protected += $stats.Protected
        $line = '  {0,-27} {1,2}/{2} styles, {3} removable' -f $family.Label, $stats.Count, $family.Styles, $stats.Removable
        if ($stats.Protected) { $line += ", $($stats.Protected) protected" }
        if ($stats.Faces.Count) { $line += ", $($stats.Faces.Count) Terminal fields" }
        $line
    }
    $summary = "$complete/$($FontCatalog.Count) installed"
    if ($partial) { $summary += ", $partial partial" }
    if ($protected) { $summary += ", $protected protected" }
    $summary
    $details
}

try {
    if ($Help) {
        Write-Usage '.\scripts\Install-Fonts.ps1 [options]' 'Manage Nerd Fonts for the current Windows user.' ([ordered]@{
            '-Font <ids>' = 'Choose one ID, a comma-separated list, or all.'
            '-TerminalFont <id>' = 'Use one selected font for every Windows Terminal profile.'
            '-SettingsPath <path>' = 'Choose a Terminal settings file to configure or undo.'
            '-List' = 'Show font IDs and families.'
            '-Status' = 'Check font files, registrations and Terminal face.'
            '-Remove' = 'Remove only verified files, registrations and face changes.'
            '-Yes' = 'Skip confirmation. With -Remove, default to all managed fonts.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Without -Font, use Space to check families, Enter to continue and Esc to go back.'
        Write-Detail 'Requires Windows 10 1809 or later and tar.exe with XZ support or 7-Zip.'
        Write-Detail 'Example: .\scripts\Install-Fonts.ps1 -Font all -TerminalFont jetbrains-mono'
        return
    }
    if ($List) {
        foreach ($id in $FontCatalog.Keys) { '{0,-18} {1}' -f $id, $FontCatalog[$id].Label }
        return
    }

    $directory = Get-UserFontDirectory -Inspect
    $terminalPath = Resolve-TerminalSettingsPath $SettingsPath -Optional
    $document = $null
    if ($terminalPath) {
        try { $document = Open-SettingsDocument $terminalPath }
        catch { $terminalProblem = "$_" }
    }
    $inventory = Get-FontInventory $directory -Terminal $document
    if ($Status) {
        Show-FontStatus $inventory
        if ($terminalProblem) { "  Protected Terminal settings: $terminalProblem" }
        elseif ($document.Target.File.Id) {
            $face = $document.Root.profiles.defaults.font.face
            if (-not $face) { $face = 'not set' }
            "  Terminal: $terminalPath (default face: $face)"
        }
        return
    }
    if ($Remove -and -not $inventory.CanRemove) { Write-Unchanged 'No managed fonts to remove.'; return }
    $picker = $null
    if (-not $PSBoundParameters.ContainsKey('Font') -and -not ($Remove -and $Yes)) {
        if ($Yes -or $TerminalFont -or ($SettingsPath -and -not $Remove)) {
            throw 'Supply -Font with these options. Use -List to see font IDs.'
        }
        $install = @(New-FontMenu $inventory)
        $undo = @(New-FontMenu $inventory -Remove)
        $picker = New-SetupPicker 'Nerd Fonts' $install $undo -CanRemove:$inventory.CanRemove -Remove:$Remove `
            -InstallTitle 'Install or repair' -RemoveTitle 'Remove font families'
    } else {
        if ($Remove -and -not $PSBoundParameters.ContainsKey('Font')) { $Font = 'all' }
        $selected = @(Resolve-FontSelection $Font)
        if ($TerminalFont -and ($Remove -or $TerminalFont -notin $selected)) {
            throw '-TerminalFont must name one font selected for installation.'
        }
        if ($SettingsPath -and -not ($TerminalFont -or $Remove)) { throw '-SettingsPath requires -TerminalFont or -Remove.' }
    }

    do {
        if ($picker) {
            if (-not (Read-SetupMenu $picker)) { return }
            $Remove = $picker.Removing
            $selected = $picker.Answers.Fonts
            $TerminalFont = if (-not $Remove -and $picker.Answers.Terminal -ne 'leave') { $picker.Answers.Terminal }
        }
        if ($Remove) {
            $selected = @($selected | Where-Object { $inventory.Families[$_].Eligible })
            if (-not $selected.Count) { Write-Unchanged 'No matching managed fonts.'; return }
        }
        $styles = @($inventory.Styles | Where-Object { $_.Id -in $selected -and (-not $Remove -or $_.Removable) })
        $faces = @(Get-ManagedFields $document Fonts $selected)
        Start-Review
        foreach ($id in $selected) {
            $family = $FontCatalog[$id]
            if ($Remove) {
                $files = @($styles | Where-Object { $_.Id -eq $id -and $_.RemoveFile }).Count
                $keys = @($styles | Where-Object { $_.Id -eq $id -and $_.Unregister }).Count
                Write-Field 'Remove' "$($family.Label) ($files files, $keys registrations)"
            } else {
                Write-Field 'Family' "$($family.Label) ($($family.Styles) styles)"
            }
        }
        if ($Remove) {
            Write-Field 'From' $directory
            if ($faces.Count) { Write-Field 'Undo face' "$terminalPath ($($faces.Count) fields)" }
            Write-Field 'Keep' 'Existing, edited and linked items'
        } else {
            Write-Field 'Install to' $directory
            if ($TerminalFont) {
                if ($terminalProblem) { throw $terminalProblem }
                if (-not $document.Target.File.Id) { throw 'Specify an existing Windows Terminal settings path.' }
                Write-Field 'Terminal' $terminalPath
                Write-Field 'Font face' "$($FontCatalog[$TerminalFont].Face) (all profiles)"
            } else {
                Write-Field 'Terminal' 'Leave settings alone'
            }
        }
        $confirmed = Confirm-SettingsChange 'Nerd Fonts' -Remove:$Remove -Yes:$Yes -Navigation $picker
    } while ($picker.Status -eq 'edit')
    if (-not $confirmed) { return }

    $checked = @($styles.Target)
    if ($TerminalFont -or ($Remove -and $faces.Count)) { $checked += $document.Target }
    if ($Remove) {
        Invoke-ChangeSet $checked {
            Remove-FontSelection $inventory $styles
            if ($faces.Count) {
                Remove-ManagedFields $document $faces
                Save-SettingsDocument $document
            }
        } -Removing
        Write-Summary 'Removed managed Nerd Fonts setup'
        Write-Detail 'Sign out and back in if a font remains visible.'
        return
    }

    if ((Get-UserFontDirectory) -ne $directory) { throw 'The font directory changed after review.' }
    foreach ($style in $styles) { if ($style.Problem) { throw $style.Problem } }
    if ($TerminalFont) { Set-TerminalFont $document $FontCatalog[$TerminalFont].Face $TerminalFont }
    $installed = @(Invoke-ChangeSet $checked {
        Install-FontSelection $inventory $selected
        if ($TerminalFont) { Save-SettingsDocument $document }
    })
    if ($installed.Count) {
        Write-Status 'Register fonts for this user' "$($installed.Count) styles" Green
        Invoke-FontRefresh $installed
    } elseif (-not $document.Changed) {
        Write-Unchanged 'The selected fonts and settings are current.'
        return
    }
    Write-Summary 'Nerd Fonts configured'
} catch {
    if ($Menu) { throw }
    Write-Failure $_.Exception.Message
    exit 1
}
