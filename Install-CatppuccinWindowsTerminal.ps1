[CmdletBinding()]
param(
    [string]$Flavor,
    [string]$SettingsPath,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'Common.ps1')

try {
    if ($Help) {
        Write-Usage -Synopsis './Install-CatppuccinWindowsTerminal.ps1 [options]' -Description 'Install Catppuccin presets for Windows Terminal.' -Options ([ordered]@{
            '-Flavor <names>' = 'Comma-separated frappe, latte, macchiato, mocha, or all.'
            '-SettingsPath <path>' = 'Use a specific Windows Terminal settings file.'
            '-Remove' = 'Restore the original terminal settings snapshot.'
            '-Yes' = 'Apply without confirmation.'
            '-Help' = 'Show this help.'
        })
        Write-Detail ''
        Write-Detail 'Without a terminal, pass -Flavor and -Yes to install presets.'
        return
    }

    Assert-PowerShellVersion
    if ($Remove) {
        $SettingsPath = Resolve-TerminalSettingsPath -Path $SettingsPath
        Write-Step 'Review proposed changes' -StandardError
        Write-ReviewField 'Settings' $SettingsPath
        Write-ReviewField 'Action' 'Restore original snapshot'
        Write-Caution 'Restoring the shared snapshot also reverts later terminal settings edits.'
        if (-not (Confirm-SettingsChange -Yes:$Yes)) { return }
        Write-Step 'Restoring Windows Terminal settings'
        Restore-OriginalFile -Path $SettingsPath
        Write-Summary 'Windows Terminal settings restored'
        return
    }

    $flavorLabels = [ordered]@{
        frappe = 'Frappé'
        latte = 'Latte'
        macchiato = 'Macchiato'
        mocha = 'Mocha'
    }
    $availableFlavors = @($flavorLabels.Keys)
    if (-not $PSBoundParameters.ContainsKey('Flavor')) {
        $options = @($availableFlavors) + 'all'
        $labels = @($flavorLabels.Values) + 'All presets'
        $selection = Read-MenuChoice -Title 'Select a Catppuccin preset' -Options $labels
        if ($null -eq $selection) { return }
        $Flavor = $options[$selection]
    }
    $selectedFlavors = if ($Flavor.Trim() -ieq 'all') {
        $availableFlavors
    } else {
        @($Flavor -split '[,;]' | ForEach-Object { $_.Trim().ToLowerInvariant() } | Select-Object -Unique)
    }
    $invalidFlavors = @($selectedFlavors | Where-Object { $_ -notin $availableFlavors })
    if ($invalidFlavors.Count -gt 0) {
        throw "Invalid flavor: $($invalidFlavors -join ', '). Choose frappe, latte, macchiato, mocha, or all."
    }

    $SettingsPath = Resolve-TerminalSettingsPath -Path $SettingsPath
    Write-Step 'Review proposed changes' -StandardError
    Write-ReviewField 'Settings' $SettingsPath
    Write-ReviewField 'Presets' (($selectedFlavors | ForEach-Object { $flavorLabels[$_] }) -join ', ')
    Write-ReviewField 'Action' 'Add missing themes and color schemes'
    if (-not (Confirm-SettingsChange -Yes:$Yes)) { return }

    Write-Step 'Installing Catppuccin for Windows Terminal'
    $settings = Read-Settings -Path $SettingsPath
    foreach ($property in @('themes', 'schemes')) {
        if ($null -eq $settings[$property]) { $settings[$property] = @() }
        if ($settings[$property] -isnot [array]) { throw "Settings property '$property' must be an array." }
    }

    $addedCount = 0
    foreach ($selectedFlavor in $selectedFlavors) {
        Write-Step "Fetching Catppuccin $($flavorLabels[$selectedFlavor])"
        $baseUrl = 'https://raw.githubusercontent.com/catppuccin/windows-terminal/refs/heads/main'
        foreach ($resource in @(
            @{ Property = 'themes'; File = "${selectedFlavor}Theme.json" },
            @{ Property = 'schemes'; File = "$selectedFlavor.json" }
        )) {
            $item = Invoke-RestMethod -Uri "$baseUrl/$($resource.File)" -TimeoutSec 60
            if ([string]::IsNullOrWhiteSpace($item.name)) {
                throw "Downloaded $($resource.File) has no name. Settings were not changed."
            }
            $property = $resource.Property
            if ($settings[$property] | Where-Object { $_.name -eq $item.name }) {
                Write-Detail "$($item.name) $property already present"
                continue
            }
            $settings[$property] += $item
            $addedCount++
        }
    }

    if ($addedCount -gt 0) {
        Save-OriginalFile -Path $SettingsPath
        Write-AtomicText -Path $SettingsPath -Content ($settings | ConvertTo-Json -Depth 100)
    }
    Write-Step 'Next step'
    Write-Detail 'Choose a Catppuccin color scheme under Settings > Profiles > Appearance.'
    if ($addedCount -gt 0) {
        Write-Summary "Installed $addedCount theme and color scheme entries"
    } else {
        Write-Outcome 'Unchanged' 'All selected themes and color schemes are already installed.'
    }
} catch {
    Write-Failure $_.Exception.Message
    exit 1
}
