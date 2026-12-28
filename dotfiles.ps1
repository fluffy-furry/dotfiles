#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$Status,
    [switch]$List,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
$Menu = $null

. (Join-Path $PSScriptRoot 'lib/Setup.ps1')

$tools = @(
    @{ Script = 'Install-PowerShell7'; Title = 'Install PowerShell 7'; Group = 'Shell' }
    @{ Script = 'Install-CatppuccinWindowsTerminal'; Title = 'Set up Windows Terminal colors' }
    @{ Script = 'Install-Fonts'; Title = 'Install fonts' }
    @{ Script = 'Install-Starship'; Title = 'Install Starship' }
    @{ Script = 'Install-OhMyPosh'; Title = 'Install Oh My Posh' }
    @{ Script = 'Configure-Git'; Title = 'Set up Git'; Group = 'Development' }
    @{ Script = 'Install-Chocolatey'; Title = 'Install Chocolatey'; Group = 'System' }
)

foreach ($tool in $tools) {
    $tool.Path = Join-Path $PSScriptRoot "scripts/$($tool.Script).ps1"
}

function Show-Usage {
    Write-Usage '.\dotfiles.ps1 [options]' 'Set up a Windows machine.' ([ordered]@{
        '-Status' = 'show what is installed'
        '-List' = 'show the scripts behind the menu'
    })
}

function Show-Scripts {
    foreach ($tool in $tools) {
        '{0,-30} {1}' -f $tool.Title, $tool.Path
    }
}

function Show-Status {
    foreach ($tool in $tools) {
        $lines = @(& $tool.Path -Status)

        if (-not $lines.Count) {
            $lines = @('Check failed')
        }

        "$($tool.Title): $($lines[0])"
        $lines | Select-Object -Skip 1
    }
}

# Turn the first line of a status report into the short state on the right of the menu.
function Get-ToolState {
    param([hashtable]$Tool)

    try {
        $state = @(& $Tool.Path -Status -Menu @{ Screen = $Screen })[0]
    } catch {
        return 'check failed'
    }

    switch ($state) {
        'Not installed' { return '--' }
        'Installed' { return 'ok' }
        default { return $state -replace '^Installed, ', '' }
    }
}

function New-HomePage {
    $choices = [ordered]@{}
    $details = @{}

    foreach ($tool in $tools) {
        $choices[$tool.Script] = $tool.Title
        $details[$tool.Script] = $tool.State
    }

    $page = New-Page Home '' $choices $details

    for ($i = 0; $i -lt $tools.Count; $i++) {
        $page.Items[$i].Group = $tools[$i].Group
    }

    $page.Hints = 'ENTER OPEN   Q QUIT'

    return $page
}

# Show the menu right away and fill in each state as it arrives.
function Update-Tools {
    param([hashtable]$Position)

    foreach ($tool in $tools) {
        $tool.State = '...'
    }

    foreach ($tool in $tools) {
        Show-List (New-HomePage) $Position 'ENTER OPEN   Q QUIT'
        $tool.State = Get-ToolState $tool
    }
}

# Keep a script's output on screen until the user has read it.
function Wait-AnyKey {
    $control = [Console]::TreatControlCAsInput

    try {
        [Console]::TreatControlCAsInput = $true
        Clear-Keys

        Write-Line
        [Console]::Out.Write((Format-Color Bright '  > PRESS ANY KEY '))
        $null = [Console]::ReadKey($true)
        Clear-Progress
    } finally {
        [Console]::TreatControlCAsInput = $control
    }
}

function Show-Menu {
    Assert-Menu

    $position = @{ Index = 0; Checked = @() }
    $refresh = $true

    while ($true) {
        Open-Screen

        if ($refresh) {
            Update-Tools $position
        }

        $action = Read-List (New-HomePage) $position

        if ($action -ne 'next') {
            return
        }

        # A script replaces this when the user leaves without running it.
        $run = @{ Screen = $Screen; Result = 'done' }
        & $tools[$position.Index].Path -Menu $run

        if ($run.Result -eq 'quit') {
            return
        }

        $refresh = $run.Result -eq 'done'

        if ($refresh) {
            Wait-AnyKey
        }
    }
}

if ($Help) {
    Show-Usage

    return
}

if ($List) {
    Show-Scripts

    return
}

if ($Status) {
    Show-Status

    return
}

Invoke-Setup {
    Show-Menu
}
