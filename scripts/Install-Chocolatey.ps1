#Requires -Version 5.1
[CmdletBinding()]
param(
    [switch]$Status,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../lib/Setup.ps1')

$options = $PSBoundParameters

function Show-Usage {
    Write-Usage '.\scripts\Install-Chocolatey.ps1 [options]' 'Install Chocolatey with WinGet.' ([ordered]@{
        '-Remove' = 'remove Chocolatey, but not the apps it installed'
        '-Yes' = 'skip the prompts'
        '-Status' = 'show the current setup'
    })
}

function Show-Status {
    if (-not $program) {
        'Not installed'

        return
    }

    'Installed'
    "  $($program.Path)"
}

# The folder is deleted as administrator, so make sure it really is Chocolatey's own.
function Get-ChocolateyFolder {
    $folder = Split-Path (Split-Path $program.Path)
    $isOwn = $folder -match '^[A-Za-z]:\\[\w .()\\-]+$' -and
        (Test-Path -LiteralPath (Join-Path $folder 'choco.exe')) -and
        (Test-Path -LiteralPath (Join-Path $folder 'helpers/chocolateyInstaller.psm1'))

    if (-not $isOwn) {
        throw "$folder does not look like Chocolatey's folder. Remove it yourself."
    }

    return $folder
}

function Get-InstallFields {
    if ($program) {
        New-Field Update 'Chocolatey, asks for admin'
    } else {
        New-Field Install 'Chocolatey, asks for admin'
    }
}

function Get-RemoveFields {
    New-Field Delete $folder
    New-Field Note 'portable apps in that folder go too'
    New-Field Keep 'other apps it installed'
}

function Install-Chocolatey {
    # WinGet cannot update Chocolatey, which does that itself.
    if ($program) {
        $command = "& '$($program.Path.Replace("'", "''"))' upgrade chocolatey --yes --no-progress; " +
            'if ($LASTEXITCODE -notin 0, 2) { throw }'

        Invoke-Elevated 'Chocolatey' $command

        return
    }

    $null = Install-Program Chocolatey
    Write-Note 'Open a new window to use choco.'
}

# WinGet only forgets its installer, so follow Chocolatey's own steps for the rest.
function Remove-Chocolatey {
    $path = $folder.Replace("'", "''")

    Uninstall-Program Chocolatey

    Invoke-Elevated 'Chocolatey folder' @"
`$folder = '$path'
`$key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey('SYSTEM\CurrentControlSet\Control\Session Manager\Environment', `$true)
`$value = [string]`$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
`$kept = `$value -split ';' | Where-Object { `$_ -and `$_.TrimEnd('\') -notin "`$folder\bin", '%ChocolateyInstall%\bin' }
`$key.SetValue('Path', (`$kept -join ';'), 'ExpandString')
`$key.Dispose()
[Environment]::SetEnvironmentVariable('ChocolateyInstall', `$null, 'Machine')
& cmd.exe /d /c rd /s /q "`$folder"
if (Test-Path -LiteralPath `$folder) { throw }
"@

    foreach ($name in 'ChocolateyInstall', 'ChocolateyLastPathUpdate') {
        [Environment]::SetEnvironmentVariable($name, $null, 'User')
        [Environment]::SetEnvironmentVariable($name, $null, 'Process')
    }
}

if ($Help) {
    Show-Usage

    return
}

Invoke-Setup {
    $program = Find-Program Chocolatey

    if ($Status) {
        Show-Status

        return
    }

    if ($Remove -and -not $program) {
        'Nothing to remove.'

        return
    }

    $operation = Invoke-Wizard @{
        Title = 'Install Chocolatey'
        Update = 'Update'
        Remove = 'Remove Chocolatey'
        Mode = Get-WizardMode $options $Yes
        Operation = if ($Remove) { 'remove' } else { 'install' }
        CanRemove = [bool]$program
        Answers = @{}

        Review = { Get-InstallFields }
        RemoveReview = {
            $script:folder = Get-ChocolateyFolder
            Get-RemoveFields
        }
    }

    if (-not $operation) {
        return
    }

    if ($operation -eq 'remove') {
        $folder = Get-ChocolateyFolder

        Write-Heading 'Remove Chocolatey'
        Remove-Chocolatey
    } else {
        Write-Heading 'Chocolatey'
        Install-Chocolatey
    }
}
