#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$List,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
# A caller's strict mode treats optional menu and settings keys as errors.
Set-StrictMode -Off
. (Join-Path $PSScriptRoot 'lib/Setup.ps1')
. (Join-Path $PSScriptRoot 'lib/Prompt.ps1')

$tools = @(
    @{
        Group = 'Shell'; Color = 'Yellow'
        Name = 'PowerShell7'; Title = 'PowerShell 7'
        Detail = 'Install or use an existing version'
    },
    @{
        Group = 'Prompt'; Color = 'Teal'
        Name = 'Starship'; Title = 'Starship'
        Detail = 'Catppuccin Powerline'
    },
    @{
        Name = 'OhMyPosh'; Title = 'Oh My Posh'
        Detail = 'Catppuccin themes'
    },
    @{
        Group = 'Appearance'; Color = 'Info'
        Name = 'CatppuccinWindowsTerminal'; Title = 'Windows Terminal'
        Detail = 'Catppuccin presets'
    },
    @{
        Name = 'Fonts'; Title = 'Nerd Fonts'
        Detail = 'SF Mono, JetBrains Mono, Cascadia Mono'
    }
)

function Get-ToolPath {
    param([string]$Name)

    return Join-Path $PSScriptRoot "scripts/Install-$Name.ps1"
}

function Invoke-Tool {
    param([hashtable]$Tool)

    $path = Get-ToolPath $Tool.Name
    $run = @{ Title = $Tool.Title; Timer = [Diagnostics.Stopwatch]::new() }

    # A review can return to the last page without reusing resolved paths or old installer parameters.
    do {
        try {
            & $path -Menu $run
        } catch {
            Write-Failure $_.Exception.Message
            $run.Status = 'failed'
        }
    } while ($run.Status -eq 'edit')

    switch ($run.Status) {
        'quit' { exit 0 }
        'back' { return }
        'ok' {
            $seconds = [Math]::Floor($run.Timer.Elapsed.TotalSeconds)
            $Tool.Result = @{ Text = "ok  $($seconds)s"; Style = 'Green' }
        }
        'failed' {
            $Tool.Result = @{ Text = 'failed'; Style = 'Red' }
        }
        default {
            $Tool.Result = @{ Text = $run.Status; Style = 'Yellow' }
        }
    }
}

try {
    if ($Help) {
        Write-Usage '.\dotfiles.ps1 [options]' 'Choose a Windows setup tool and review its changes.' ([ordered]@{
            '-List' = 'Show the standalone commands.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Windows PowerShell 5.1 is enough. PowerShell 7 is optional.'
        Write-Detail 'Use Up/Down to move, Space to check a box and A to toggle all.'
        Write-Detail 'Enter continues. Esc goes back one page. Q quits.'
        Write-Detail 'At review, select Apply changes and press Enter. Cancel is the default.'
        return
    }

    if ($List) {
        foreach ($tool in $tools) {
            '& ' + (ConvertTo-PowerShellLiteral (Get-ToolPath $tool.Name))
        }
        return
    }

    Assert-PromptTerminal 'Use -List for standalone commands.'
    if ([Console]::IsOutputRedirected) {
        throw 'The menu needs terminal output. Use -List for standalone commands.'
    }

    $terminal = if ($env:WT_SESSION) { 'Windows Terminal' } else { $Host.Name }
    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue
    Write-Logo ([ordered]@{
        Shell = "PowerShell $($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)"
        Host = $terminal
        WinGet = if ($winget) { 'available' } else { 'not found' }
        Prompt = Get-ActivePromptName
    })

    $launcher = @{
        Name = 'Home'
        Index = 0
        Items = $tools + @{ Name = 'quit'; Title = 'Quit' }
    }
    while ((Read-MenuPage $launcher) -eq 'next') {
        $tool = $launcher.Items[$launcher.Index]
        if ($tool.Name -eq 'quit') { return }
        Invoke-Tool $tool
    }
} catch {
    Write-Failure $_.Exception.Message
    exit 1
}
