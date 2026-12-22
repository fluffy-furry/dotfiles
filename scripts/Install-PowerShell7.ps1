#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$SettingsPath,
    [string]$VSCodeSettingsPath,
    [switch]$SkipInstall,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu,
    [Parameter(DontShow)][switch]$Resumed
)

$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot '../lib/Setup.ps1')

function Test-Administrator {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    try {
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } finally {
        $identity.Dispose()
    }
}

function Find-InlineSudo {
    $executable = Join-Path $env:WINDIR 'System32\sudo.exe'
    if (-not (Test-Path -LiteralPath $executable -PathType Leaf)) {
        return
    }

    try {
        $settings = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Sudo' -ErrorAction Stop
        if ($null -eq $settings.Enabled -or [uint32]$settings.Enabled -lt 3) {
            return
        }

        $policyPath = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Sudo'
        if (Test-Path -LiteralPath $policyPath -ErrorAction Stop) {
            $policy = Get-ItemProperty -LiteralPath $policyPath -ErrorAction Stop
            if ($null -ne $policy.Enabled -and [uint32]$policy.Enabled -lt 3) {
                return
            }
        }
    } catch {
        return
    }

    return $executable
}

function Install-PowerShell7 {
    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $winget) {
        throw 'WinGet was not found. Install App Installer from Microsoft Store, then rerun this script.'
    }

    Write-Step 'Checking PowerShell 7'
    $arguments = @(
        'install', '--id', 'Microsoft.PowerShell', '--exact', '--source', 'winget',
        '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity'
    )

    # Only WinGet may need elevation. UAC credentials can belong to a different account.
    $sudo = if (-not (Test-Administrator)) { Find-InlineSudo }
    $global:LASTEXITCODE = 0
    if ($sudo) {
        & $sudo --inline $winget.Source @arguments | Out-Host
    } else {
        & $winget.Source @arguments | Out-Host
    }

    $noUpgradeAvailable = -1978335189
    if ($global:LASTEXITCODE -eq $noUpgradeAvailable) {
        Write-Status 'PowerShell 7' 'up to date' Info
        $global:LASTEXITCODE = 0
        return $false
    } elseif ($global:LASTEXITCODE -ne 0) {
        throw "PowerShell installation failed with exit code $global:LASTEXITCODE."
    }

    Write-Status 'Install PowerShell 7'
    return $true
}

function Find-PowerShell7 {
    $candidates = @(
        (Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe'),
        (Join-Path $env:LOCALAPPDATA 'Programs\PowerShell\7\pwsh.exe'),
        (Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\pwsh.exe')
    )
    $candidates += @(Get-Command pwsh.exe -All -CommandType Application -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)

    $installations = foreach ($candidate in $candidates | Select-Object -Unique) {
        if (-not (Test-Path -LiteralPath $candidate -PathType Leaf)) {
            continue
        }

        try {
            $global:LASTEXITCODE = 0
            $versionText = & $candidate -NoLogo -NoProfile -NonInteractive -Command '$PSVersionTable.PSVersion.ToString()' 2>$null
            if ($global:LASTEXITCODE -eq 0 -and "$versionText" -match '^7\.\d+\.\d+$') {
                [pscustomobject]@{ Path = $candidate; Version = [version]"$versionText" }
            }
        } catch {
            continue
        }
    }

    $installation = $installations | Sort-Object Version -Descending | Select-Object -First 1
    if (-not $installation) {
        throw 'A stable PowerShell 7 installation was not found. Open a new terminal and rerun this script.'
    }

    $global:LASTEXITCODE = 0
    Write-Status 'Stable PowerShell' $installation.Version Info
    Write-Detail $installation.Path
    return $installation.Path
}

function Get-ShellSettingsTargets {
    param([string]$TerminalPath, [string]$EditorPath)

    if ($TerminalPath) {
        [pscustomobject]@{ Kind = 'Terminal'; Path = (Resolve-FilePath $TerminalPath) }
    } else {
        foreach ($path in Get-TerminalSettingsPaths) {
            if (Test-Path -LiteralPath (Split-Path $path -Parent) -PathType Container) {
                [pscustomobject]@{ Kind = 'Terminal'; Path = $path }
            }
        }
    }

    if ($EditorPath) {
        [pscustomobject]@{ Kind = 'Editor'; Path = (Resolve-FilePath $EditorPath) }
    } else {
        foreach ($editorName in @('Code', 'Code - Insiders', 'VSCodium')) {
            $userDirectory = Join-Path $env:APPDATA "$editorName\User"
            if (-not (Test-Path -LiteralPath $userDirectory -PathType Container)) {
                continue
            }

            [pscustomobject]@{ Kind = 'Editor'; Path = (Join-Path $userDirectory 'settings.json') }
            $profilesDirectory = Join-Path $userDirectory 'profiles'
            if (Test-Path -LiteralPath $profilesDirectory -PathType Container) {
                foreach ($profileDirectory in Get-ChildItem -LiteralPath $profilesDirectory -Directory) {
                    [pscustomobject]@{ Kind = 'Editor'; Path = (Join-Path $profileDirectory.FullName 'settings.json') }
                }
            }
        }
    }
}

function Set-TerminalPowerShellDefault {
    param([System.Collections.IDictionary]$Settings, [string]$Executable)

    $profiles = Get-SettingsObject -Object $Settings -Name 'profiles'
    $defaults = Get-SettingsObject -Object $profiles -Name 'defaults'
    $defaults['startingDirectory'] = '%USERPROFILE%'

    if ($null -eq $profiles['list']) {
        $profiles['list'] = @()
    }
    if ($profiles['list'] -isnot [array]) {
        throw "Settings property 'profiles.list' must be an array."
    }
    foreach ($entry in $profiles['list']) {
        if ($entry -isnot [System.Collections.IDictionary]) {
            throw 'Each terminal profile must be an object.'
        }
    }

    $profileId = '{d92cc4ba-b07c-4905-9fde-62ecec492131}'
    $matchingProfiles = @($profiles['list'] | Where-Object { $_['guid'] -eq $profileId })
    if ($matchingProfiles.Count -gt 1) {
        throw 'Multiple PowerShell profiles have the same identifier.'
    }

    if ($matchingProfiles.Count -eq 1) {
        $entry = $matchingProfiles[0]
    } else {
        $entry = @{ guid = $profileId; name = 'PowerShell 7' }
        $profiles['list'] += $entry
    }

    $entry.Remove('source') | Out-Null
    $entry['commandline'] = '"' + $Executable + '" -NoLogo'
    $entry['startingDirectory'] = '%USERPROFILE%'
    $entry['hidden'] = $false

    $Settings['defaultProfile'] = $profileId
    $Settings['firstWindowPreference'] = 'defaultProfile'
    $Settings.Remove('startupActions') | Out-Null
}

function Set-EditorPowerShellDefault {
    param([System.Collections.IDictionary]$Settings, [string]$Executable)

    $profiles = Get-SettingsObject -Object $Settings -Name 'terminal.integrated.profiles.windows'
    $entry = Get-SettingsObject -Object $profiles -Name 'PowerShell 7'
    $entry.Remove('source') | Out-Null
    $entry['path'] = $Executable
    $entry['args'] = @('-NoLogo')
    $Settings['terminal.integrated.defaultProfile.windows'] = 'PowerShell 7'

    $automationProfile = Get-SettingsObject -Object $Settings -Name 'terminal.integrated.automationProfile.windows'
    $automationProfile['path'] = $Executable
    $automationProfile['args'] = @('-NoLogo', '-NoProfile')
    $Settings.Remove('terminal.integrated.shell.windows') | Out-Null
    $Settings.Remove('terminal.integrated.shellArgs.windows') | Out-Null

    $extensionExecutables = Get-SettingsObject -Object $Settings -Name 'powershell.powerShellAdditionalExePaths'
    $extensionExecutables['PowerShell 7'] = $Executable
    $Settings['powershell.powerShellDefaultVersion'] = 'PowerShell 7'
}

function Set-PowerShellUserPolicy {
    foreach ($scope in @('MachinePolicy', 'UserPolicy')) {
        $policy = Get-ExecutionPolicy -Scope $scope
        if ($policy -in @('Restricted', 'AllSigned')) {
            throw "The $scope execution policy is $policy. An administrator must allow your local profile scripts."
        }
    }
    if ((Get-ExecutionPolicy -Scope CurrentUser) -in @('RemoteSigned', 'Unrestricted', 'Bypass')) {
        Write-Detail 'PowerShell execution policy is already set'
        return $false
    }
    Write-Step 'Allowing local PowerShell profiles for your user account'
    try {
        Set-ExecutionPolicy -Scope CurrentUser -ExecutionPolicy RemoteSigned -Force
    } catch {
        if ((Get-ExecutionPolicy -Scope CurrentUser) -ne 'RemoteSigned') {
            throw "Could not save the current-user execution policy, even with administrator privileges. $($_.Exception.Message)"
        }
    }
    if ((Get-ExecutionPolicy -Scope CurrentUser) -ne 'RemoteSigned') {
        throw 'PowerShell did not save the RemoteSigned execution policy for your user account.'
    }
    return $true
}

function Get-ShellSettingsChanges {
    param([object[]]$Targets, [string]$Executable)

    foreach ($target in $Targets) {
        $settings = if (Test-Path -LiteralPath $target.Path) { Read-Settings $target.Path } else { @{} }
        $original = ConvertTo-Json -InputObject $settings -Depth 100

        if ($target.Kind -eq 'Terminal') {
            Set-TerminalPowerShellDefault $settings $Executable
        } else {
            Set-EditorPowerShellDefault $settings $Executable
        }

        $content = ConvertTo-Json -InputObject $settings -Depth 100
        if ($original -ceq $content) {
            Write-Detail "Already set: $($target.Path)"
            continue
        }

        [pscustomobject]@{ Kind = $target.Kind; Path = $target.Path; Content = $content }
    }
}

try {
    if ($Help) {
        Write-Usage '.\scripts\Install-PowerShell7.ps1 [options]' 'Install or upgrade stable PowerShell 7 and configure shell defaults.' ([ordered]@{
            '-SettingsPath <path>' = 'Target a specific Windows Terminal settings file.'
            '-VSCodeSettingsPath <path>' = 'Target a specific editor settings file.'
            '-SkipInstall' = 'Configure an existing PowerShell 7 installation.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Only the WinGet install can request elevation. -SkipInstall does not.'
        Write-Detail 'Configures Windows Terminal and detected VS Code-family editors.'
        Write-Detail 'Project, remote, and explicit powershell.exe overrides still apply.'
        return
    }

    if (-not $Resumed) {
        if ($Menu) {
            if (-not $Menu.Pages) {
                $Menu.Pages = @(
                    New-MenuPage -Name Source -Title 'PowerShell 7' -Choices ([ordered]@{
                        install = 'Install or upgrade with WinGet'
                        existing = 'Use an existing installation'
                    }) -Hint 'Set defaults in Windows Terminal and detected VS Code editors.'
                )
            }
            if (-not (Read-SetupMenu $Menu)) { return }
            $SkipInstall = $Menu.Answers.Source -eq 'existing'
        } else {
            Write-Section 'PowerShell 7'
        }

        $source = if ($SkipInstall) { 'Existing stable installation' } else { 'WinGet: Microsoft.PowerShell' }
        $terminal = if ($SettingsPath) { Resolve-FilePath $SettingsPath } else { 'Detected Windows Terminal profiles' }
        $editor = if ($VSCodeSettingsPath) { Resolve-FilePath $VSCodeSettingsPath } else { 'VS Code, Insiders and VSCodium' }

        Write-Field 'Source' $source
        Write-Field 'Terminal' $terminal
        Write-Field 'Editors' $editor
        Write-Field 'Policy' 'Current user: RemoteSigned if needed'
        if (-not $SkipInstall) {
            Write-Detail 'WinGet may request administrator approval.'
        }
        Write-Caution 'Replaces Terminal startup actions and sets PowerShell 7 as the default.'

        if ($Menu -and -not (Confirm-SettingsChange)) {
            return
        }
    }

    $installed = $false
    if (-not $SkipInstall) {
        $installed = Install-PowerShell7
    }
    $executable = Find-PowerShell7

    # Apply the user policy in the target edition, not in Windows PowerShell 5.1.
    if ($PSVersionTable.PSVersion.Major -lt 7) {
        $arguments = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath, '-SkipInstall', '-Resumed')
        if ($SettingsPath) {
            $arguments += @('-SettingsPath', (Resolve-FilePath $SettingsPath))
        }
        if ($VSCodeSettingsPath) {
            $arguments += @('-VSCodeSettingsPath', (Resolve-FilePath $VSCodeSettingsPath))
        }

        & $executable @arguments
        if ($global:LASTEXITCODE -eq 21) {
            $global:LASTEXITCODE = 0
            if ($Menu -and -not $installed) {
                $Menu.Status = 'unchanged'
            }
        } elseif ($global:LASTEXITCODE -ne 0) {
            throw "PowerShell 7 setup failed with exit code $global:LASTEXITCODE."
        }
        return
    }

    $targets = @(Get-ShellSettingsTargets $SettingsPath $VSCodeSettingsPath)
    if (-not $targets.Count) {
        throw 'No terminal or editor settings were found. Open Windows Terminal or VS Code once, or supply a settings path.'
    }

    $changes = @(Get-ShellSettingsChanges $targets $executable)
    foreach ($change in $changes) {
        Save-OriginalFile $change.Path -AllowMissing
    }

    $policyChanged = Set-PowerShellUserPolicy
    foreach ($change in $changes) {
        Write-AtomicText $change.Path $change.Content
        Write-Status "Configure $($change.Kind) defaults"
        Write-Detail $change.Path
    }

    if ($changes.Count) {
        Write-Summary "PowerShell 7 defaults updated in $($changes.Count) settings files"
    } elseif ($installed -or $policyChanged) {
        Write-Summary 'PowerShell 7 configured. Shell defaults were already current.'
    } else {
        Write-Unchanged 'PowerShell 7 was already the default in the detected settings.'
        if ($Resumed) {
            exit 21
        }
    }
    Write-Detail 'Restart Windows Terminal and VS Code, then open a new terminal.'
} catch {
    if ($Menu) { throw }
    Write-Failure $_.Exception.Message
    exit 1
}
