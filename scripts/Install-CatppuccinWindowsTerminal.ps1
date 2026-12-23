#Requires -Version 5.1
[CmdletBinding()]
param(
    [string[]]$Flavor,
    [string]$SettingsPath,
    [switch]$Status,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../lib/Setup.ps1')

function Get-PresetStatus {
    param($Document, [object[]]$Owned)

    $complete = $partial = $protected = 0
    $details = foreach ($name in $PresetNames.Keys) {
        $present = 0
        foreach ($property in 'themes', 'schemes') {
            $label = $PresetNames[$name]
            $known = @($Document.Fields | Where-Object { $_.Group -eq $name -and $_.Path -eq $property })
            if ($Document.Root[$property] | Where-Object {
                $_.name -and ($_.name -in $known.Name -or $_.name -match "^Catppuccin ($label|$name)( Theme)?$")
            }) { $present++ }
        }
        if ($present -eq 2) { $complete++ } elseif ($present) { $partial++ }
        $managed = @($Owned | Where-Object { $_.Group -eq $name }).Count
        $protected += $present - $managed
        '  {0,-13} {1}/2 entries, {2} removable' -f $PresetNames[$name], $present, $managed
    }
    $summary = "$complete/4 installed"
    if ($partial) { $summary += ", $partial partial" }
    if ($protected) { $summary += ", $protected protected" }
    $summary
    "  Settings: $($Document.Target.Path)"
    $details
}

try {
    if ($Help) {
        Write-Usage '.\scripts\Install-CatppuccinWindowsTerminal.ps1 [options]' 'Manage Catppuccin presets in Windows Terminal.' ([ordered]@{
            '-Flavor <names>' = 'Comma-separated frappe, latte, macchiato, mocha, or all.'
            '-SettingsPath <path>' = 'Use a specific Windows Terminal settings file.'
            '-Status' = 'Check themes and color schemes without changing them.'
            '-Remove' = 'Remove only unchanged entries added by this setup.'
            '-Yes' = 'Skip confirmation. With -Remove, default to all managed presets.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Use Space to check presets, Enter to continue and Esc to go back.'
        Write-Detail 'Without a terminal, pass -Flavor and -Yes to install presets.'
        return
    }

    $SettingsPath = Resolve-TerminalSettingsPath $SettingsPath -Optional
    if (-not $SettingsPath -or -not (Test-Path -LiteralPath $SettingsPath)) {
        if ($Status) { 'Settings not found'; return }
        if ($Remove) { Write-Unchanged 'No managed Terminal presets to remove.'; return }
        throw 'Open Windows Terminal once or specify an existing -SettingsPath.'
    }
    try {
        $document = Open-SettingsDocument $SettingsPath
        $owned = @(Get-ManagedFields $document Terminal)
    } catch {
        if (-not $Status) { throw }
        'Protected Terminal settings'
        "  $_"
        return
    }
    if ($Status) { Get-PresetStatus $document $owned; return }

    $available = [ordered]@{}
    foreach ($name in $PresetNames.Keys) {
        if ($name -in $owned.Group) { $available[$name] = $PresetNames[$name] }
    }
    if ($Remove -and -not $available.Count) { Write-Unchanged 'No managed Terminal presets to remove.'; return }
    $picker = $null
    if ($Menu -or (-not $Yes -and -not $PSBoundParameters.ContainsKey('Flavor'))) {
        $add = New-MenuPage Presets 'Catppuccin presets' $PresetNames -Multiple
        $undo = New-MenuPage Presets 'Remove Catppuccin presets' $available -Multiple
        foreach ($item in $undo.Items) {
            $count = @($owned | Where-Object { $_.Group -eq $item.Name }).Count
            $item.Detail = "$count/2 removable"
        }
        $picker = New-SetupPicker 'Windows Terminal' $add $undo -CanRemove:($owned.Count -gt 0) -Remove:$Remove `
            -InstallTitle 'Add Catppuccin presets' -RemoveTitle 'Remove Catppuccin presets'
    } else {
        if ($Remove -and -not $PSBoundParameters.ContainsKey('Flavor')) { $Flavor = 'all' }
        $selected = @(($Flavor -split '[,;]') | ForEach-Object { $_.Trim().ToLowerInvariant() } | Select-Object -Unique)
        if ($selected.Count -eq 1 -and $selected[0] -eq 'all') {
            $selected = @($PresetNames.Keys)
        } elseif (-not $selected.Count -or @($selected | Where-Object { -not $PresetNames.Contains($_) }).Count) {
            throw 'Use -Flavor with frappe, latte, macchiato, mocha, or all.'
        }
    }

    do {
        if ($picker) {
            if (-not (Read-SetupMenu $picker)) { return }
            $Remove = $picker.Removing
            $selected = $picker.Answers.Presets
        }
        if ($Remove) {
            $fields = @($owned | Where-Object { $_.Group -in $selected })
            if (-not $fields.Count) { Write-Unchanged 'No matching managed presets.'; return }
        }
        Start-Review
        Write-Field 'Settings' $SettingsPath
        if ($Remove) {
            foreach ($field in $fields) { Write-Field $field.Path $field.Name }
            Write-Field 'Keep' 'Existing and edited entries, other Terminal settings'
        } else {
            $labels = $selected | ForEach-Object { $PresetNames[$_] }
            Write-Field 'Presets' ($labels -join ', ')
            Write-Field 'Action' 'Add missing presets; keep active scheme'
        }
        $confirmed = Confirm-SettingsChange 'Terminal presets' -Remove:$Remove -Yes:$Yes -Navigation $picker
    } while ($picker.Status -eq 'edit')
    if (-not $confirmed) { return }

    Assert-Targets $document.Target
    if ($Remove) {
        Remove-ManagedFields $document $fields
        Invoke-ChangeSet $document.Target { Save-SettingsDocument $document } -Removing
        Write-Summary "Removed $($fields.Count) managed Terminal entries"
        return
    }

    $baseUrl = 'https://raw.githubusercontent.com/catppuccin/windows-terminal/refs/heads/main'
    $addedCount = 0
    foreach ($name in $selected) {
        Write-Step "Fetching Catppuccin $($PresetNames[$name])"
        $resources = [ordered]@{ themes = "${name}Theme.json"; schemes = "$name.json" }
        foreach ($property in $resources.Keys) {
            $file = $resources[$property]
            $item = Get-RemoteSettings "$baseUrl/$file"
            if ([string]::IsNullOrWhiteSpace($item.name)) { throw "Downloaded $file has no name." }
            if (Add-TerminalPreset $document $name $property $item) {
                $addedCount++
                Write-Status "$($item.name) $property" 'ready' Accent
            } else {
                Write-Status "$($item.name) $property" 'present' Info
            }
        }
    }
    if ($addedCount) {
        Invoke-ChangeSet $document.Target { Save-SettingsDocument $document }
        Write-Summary "Installed $addedCount theme and color scheme entries"
    } else {
        Write-Unchanged 'All selected themes and color schemes are already installed.'
    }
    Write-Detail 'Select a scheme under Settings > Profiles > Appearance.'
} catch {
    if ($Menu) { throw }
    Write-Failure $_.Exception.Message
    exit 1
}
