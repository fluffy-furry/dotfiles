#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$Status,
    [switch]$List,
    [switch]$Help
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'lib/Setup.ps1')

$tools = @(
    @{ Group = 'Shell'; Color = 'Yellow'; Name = 'PowerShell7'; Title = 'PowerShell 7' }
    @{ Group = 'Prompt'; Color = 'Teal'; Name = 'Starship'; Title = 'Starship' }
    @{ Name = 'OhMyPosh'; Title = 'Oh My Posh' }
    @{ Group = 'Appearance'; Color = 'Info'; Name = 'CatppuccinWindowsTerminal'; Title = 'Windows Terminal' }
    @{ Name = 'Fonts'; Title = 'Nerd Fonts' }
)

function Get-ToolPath {
    param([string]$Name)

    return Join-Path $PSScriptRoot "scripts/Install-$Name.ps1"
}

function Update-ToolStatus {
    param([switch]$Show)

    foreach ($tool in $tools) {
        if ($Show) { Write-Section $tool.Title }
        try {
            $report = @(& (Get-ToolPath $tool.Name) -Status -Menu @{})
            $tool.Detail = $report[0]
            $tool.Style = switch -Regex ($tool.Detail) {
                'protected|partial|edited|missing|unavailable' { 'Yellow'; break }
                '^Not installed|^0/|not found' { 'Dim'; break }
                default { 'Green' }
            }
            if ($Show) { $report }
        } catch {
            $tool.Detail = 'Unavailable'
            $tool.Style = 'Yellow'
            if ($Show) { Write-Caution $_.Exception.Message }
        }
    }
}

function Invoke-Tool {
    param([hashtable]$Tool)

    $run = @{ Timer = [Diagnostics.Stopwatch]::new() }
    try {
        & (Get-ToolPath $Tool.Name) -Menu $run
    } catch {
        Write-Failure $_.Exception.Message
        $run.Status = 'failed'
    }
    switch ($run.Status) {
        'interrupted' { exit 130 }
        'quit' { exit 0 }
        'back' { return }
        'ok' {
            $seconds = [Math]::Floor($run.Timer.Elapsed.TotalSeconds)
            $Tool.Result = @{ Text = "ok  $($seconds)s"; Style = 'Green' }
        }
        'failed' { $Tool.Result = @{ Text = 'failed'; Style = 'Red' } }
        default { $Tool.Result = @{ Text = $run.Status; Style = 'Yellow' } }
    }
}

try {
    if ($Help) {
        Write-Usage '.\dotfiles.ps1 [options]' 'Manage Windows shell and appearance settings.' ([ordered]@{
            '-Status' = 'Check live settings without changing them.'
            '-List' = 'Show the standalone commands.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Windows PowerShell 5.1 is enough. PowerShell 7 is optional.'
        Write-Detail 'Enter opens a tool. R refreshes status. Esc goes back. Q quits.'
        Write-Detail 'Space checks a box. A toggles all. Reviews start on Cancel.'
        Write-Detail 'Removal is available only for changes made by this setup.'
        return
    }
    if ($Status) { Update-ToolStatus -Show; return }
    if ($List) {
        foreach ($tool in $tools) { '& ' + (ConvertTo-PowerShellLiteral (Get-ToolPath $tool.Name)) }
        return
    }

    Assert-PromptTerminal 'Use -Status or -List.'
    if ([Console]::IsOutputRedirected) { throw 'The menu needs terminal output. Use -Status or -List.' }
    . (Join-Path $PSScriptRoot 'lib/Prompt.ps1')
    $terminal = if ($env:WT_SESSION) { 'Windows Terminal' } else { $Host.Name }
    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue
    Write-Logo ([ordered]@{
        Shell = "PowerShell $($PSVersionTable.PSVersion.Major).$($PSVersionTable.PSVersion.Minor)"
        Host = $terminal
        WinGet = if ($winget) { 'available' } else { 'not found' }
        Prompt = Get-ActivePromptName
    })

    $launcher = @{ Name = 'Home'; Index = 0; Items = $tools + @{ Name = 'quit'; Title = 'Quit' } }
    while ($true) {
        Update-ToolStatus
        $action = Read-MenuPage $launcher
        if ($action -eq 'refresh') { continue }
        $tool = $launcher.Items[$launcher.Index]
        if ($action -ne 'next' -or $tool.Name -eq 'quit') { return }
        Invoke-Tool $tool
    }
} catch {
    Write-Failure $_.Exception.Message
    exit 1
}
