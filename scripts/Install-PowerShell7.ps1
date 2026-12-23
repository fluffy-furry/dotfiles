#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$SettingsPath,
    [string]$VSCodeSettingsPath,
    [switch]$SkipInstall,
    [switch]$Status,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu,
    [Parameter(DontShow)][switch]$Resumed,
    [Parameter(DontShow)][string]$ExpectedTargets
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

function Get-PowerShell7Candidates {
    if ($env:ProgramFiles) { Join-Path $env:ProgramFiles 'PowerShell\7\pwsh.exe' }
    if ($env:LOCALAPPDATA) {
        Join-Path $env:LOCALAPPDATA 'Programs\PowerShell\7\pwsh.exe'
        Join-Path $env:LOCALAPPDATA 'Microsoft\WindowsApps\pwsh.exe'
    }
    Get-Command pwsh.exe -All -CommandType Application -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source
}

function Find-PowerShell7 {
    $candidates = @(Get-PowerShell7Candidates)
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
    } elseif ($env:APPDATA) {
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

$profileId = '{d92cc4ba-b07c-4905-9fde-62ecec492131}'

function Set-TerminalPowerShellDefault {
    param($Document, [string]$Executable)

    Set-ManagedField $Document PowerShell7 'profiles/defaults/startingDirectory' '%USERPROFILE%'
    $slot = Get-SettingsList $Document 'profiles/list'
    $list = $slot.Object[$slot.Key]
    foreach ($entry in $list) {
        if ($entry -isnot [Collections.IDictionary]) { throw 'Each Terminal profile must be an object.' }
    }
    $matching = @($list | Where-Object { $_.guid -eq $profileId })
    if ($matching.Count -gt 1) { throw 'Multiple PowerShell profiles have the same identifier.' }
    $row = "guid:$profileId"
    if (-not $matching.Count) {
        $slot.Object[$slot.Key] += [ordered]@{ guid = $profileId; name = 'PowerShell 7' }
        $Document.Parents += @{ Path = 'profiles/list'; Seed = $row }
    }

    Set-ManagedField $Document PowerShell7 'source' -Row $row -Delete
    Set-ManagedField $Document PowerShell7 'commandline' ('"' + $Executable + '" -NoLogo') -Row $row
    Set-ManagedField $Document PowerShell7 'startingDirectory' '%USERPROFILE%' -Row $row
    Set-ManagedField $Document PowerShell7 'hidden' $false -Row $row
    Set-ManagedField $Document PowerShell7 'defaultProfile' $profileId
    Set-ManagedField $Document PowerShell7 'firstWindowPreference' 'defaultProfile'
    Set-ManagedField $Document PowerShell7 'startupActions' -Delete
}

function Set-EditorPowerShellDefault {
    param($Document, [string]$Executable)

    $profileKey = 'terminal.integrated.profiles.windows/PowerShell 7'
    $automation = 'terminal.integrated.automationProfile.windows'
    Set-ManagedField $Document PowerShell7 "$profileKey/source" -Delete
    Set-ManagedField $Document PowerShell7 "$profileKey/path" $Executable
    Set-ManagedField $Document PowerShell7 "$profileKey/args" @('-NoLogo')
    Set-ManagedField $Document PowerShell7 'terminal.integrated.defaultProfile.windows' 'PowerShell 7'
    Set-ManagedField $Document PowerShell7 "$automation/path" $Executable
    Set-ManagedField $Document PowerShell7 "$automation/args" @('-NoLogo', '-NoProfile')
    Set-ManagedField $Document PowerShell7 'terminal.integrated.shell.windows' -Delete
    Set-ManagedField $Document PowerShell7 'terminal.integrated.shellArgs.windows' -Delete
    Set-ManagedField $Document PowerShell7 'powershell.powerShellAdditionalExePaths/PowerShell 7' $Executable
    Set-ManagedField $Document PowerShell7 'powershell.powerShellDefaultVersion' 'PowerShell 7'
}

function Get-ShellPlan {
    foreach ($target in Get-ShellSettingsTargets $SettingsPath $VSCodeSettingsPath) {
        if (($Status -or $Remove) -and ($SettingsPath -or $VSCodeSettingsPath)) {
            if ($target.Kind -eq 'Editor' -and -not $VSCodeSettingsPath) { continue }
            if ($target.Kind -eq 'Terminal' -and -not $SettingsPath) { continue }
        }
        try {
            $doc = Open-SettingsDocument $target.Path
            $owned = @(Get-ManagedFields $doc PowerShell7)
            $total = @($doc.Fields | Where-Object { $_.Owner -eq 'PowerShell7' }).Count
            $current = if ($target.Kind -eq 'Terminal') {
                $doc.Root['defaultProfile'] -eq $profileId
            } else {
                $doc.Root['terminal.integrated.defaultProfile.windows'] -eq 'PowerShell 7'
            }
            @{
                Kind = $target.Kind; Document = $doc; Target = $doc.Target; Fields = $owned
                Current = $current; Protected = $total -gt $owned.Count -or ($current -and -not $owned.Count)
            }
        } catch {
            @{ Kind = $target.Kind; Problem = "$_"; Protected = $true }
        }
    }
}

function Show-ShellStatus {
    param([object[]]$Plan)

    # Discovery must not start a second shell, WinGet or an app execution alias.
    $program = Get-PowerShell7Candidates | Where-Object { [IO.File]::Exists($_) } | Select-Object -First 1
    $default = @($Plan | Where-Object { $_.Current }).Count
    $summary = if ($program -or $PSVersionTable.PSVersion.Major -eq 7) { 'Installed' } else { 'Not installed' }
    if ($Plan.Count) { $summary += ", $default/$($Plan.Count) default" }
    if ($Plan.Protected -contains $true) { $summary += ', protected' }
    $summary
    if ($program) { "  Binary: $program" }
    foreach ($item in $Plan) {
        if ($item.Problem) { "  Protected: $($item.Problem)"; continue }
        $state = if ($item.Current) { 'default' } else { 'not default' }
        "  $($item.Kind): $($item.Target.Path) ($state, $($item.Fields.Count) removable fields)"
    }
}

try {
    if ($Help) {
        Write-Usage '.\scripts\Install-PowerShell7.ps1 [options]' 'Install or upgrade stable PowerShell 7 and configure shell defaults.' ([ordered]@{
            '-SettingsPath <path>' = 'Target a specific Windows Terminal settings file.'
            '-VSCodeSettingsPath <path>' = 'Target a specific editor settings file.'
            '-SkipInstall' = 'Configure an existing PowerShell 7 installation.'
            '-Status' = 'Check installed shell and live defaults.'
            '-Remove' = 'Undo unchanged defaults; keep PowerShell and execution policy.'
            '-Yes' = 'Apply without confirmation.'
            '-Help' = 'Show this help.'
        })
        Write-Detail 'Only the WinGet install can request elevation. -SkipInstall does not.'
        Write-Detail 'Configures Windows Terminal and detected VS Code-family editors.'
        Write-Detail 'Project, remote, and explicit powershell.exe overrides still apply.'
        return
    }

    if ($Resumed -and ($Remove -or $Menu -or -not $SkipInstall -or $ExpectedTargets -notmatch '^[0-9A-F]{64}$')) {
        throw 'Invalid PowerShell 7 setup handoff.'
    }
    $plan = @(Get-ShellPlan)
    if ($Status) { Show-ShellStatus $plan; return }
    $removable = @($plan | Where-Object { $_.Fields.Count })
    if ($Remove -and -not $removable.Count) { Write-Unchanged 'No managed PowerShell 7 defaults to remove.'; return }
    $picker = $null
    if ($Menu -or (-not $Remove -and -not $Yes -and -not $Resumed -and -not $SkipInstall -and -not $SettingsPath -and -not $VSCodeSettingsPath)) {
        $source = New-MenuPage Source 'PowerShell 7' ([ordered]@{
            install = 'Install or upgrade with WinGet'
            existing = 'Use an existing installation'
        })
        $picker = New-SetupPicker 'PowerShell 7' $source -CanRemove:($removable.Count -gt 0) -RemoveTitle 'Remove PowerShell 7 defaults'
    }

    if (-not $Resumed) {
        do {
            if ($picker) {
                if (-not (Read-SetupMenu $picker)) { return }
                $Remove = $picker.Removing
                $SkipInstall = $picker.Answers.Source -eq 'existing'
            }
            Start-Review
            if ($Remove) {
                foreach ($item in $removable) {
                    Write-Field $item.Kind "$($item.Target.Path) ($($item.Fields.Count) fields)"
                }
                Write-Field 'Keep' 'PowerShell, policy and later settings edits'
            } else {
                $label = if ($SkipInstall) { 'Existing stable installation' } else { 'WinGet: Microsoft.PowerShell' }
                Write-Field 'Source' $label
                foreach ($item in $plan) { Write-Field $item.Kind $item.Target.Path }
                Write-Field 'Policy' 'Current user: RemoteSigned if needed'
                if (-not $SkipInstall) { Write-Detail 'WinGet may request administrator approval.' }
                Write-Caution 'Replaces Terminal startup actions and sets PowerShell 7 as the default.'
            }
            $confirmed = Confirm-SettingsChange 'PowerShell 7 defaults' -Remove:$Remove -Yes:$Yes -Navigation $picker
        } while ($picker.Status -eq 'edit')
        if (-not $confirmed) { return }
    }

    if ($Remove) {
        Invoke-ChangeSet $removable.Target {
            foreach ($item in $removable) {
                Remove-ManagedFields $item.Document $item.Fields
                Save-SettingsDocument $item.Document
            }
        } -Removing
        Write-Summary 'Removed managed PowerShell 7 defaults'
        return
    }
    if (-not $plan.Count) { throw 'Open Windows Terminal or VS Code once, or supply a settings path.' }
    foreach ($item in $plan) { if ($item.Problem) { throw $item.Problem } }
    $reviewKey = Get-Digest (@(foreach ($item in $plan) {
        "$($item.Target.Key) $($item.Target.File.Stamp) $($item.Target.Receipt.Stamp)"
    }) -join "`n")
    if ($Resumed -and $ExpectedTargets -cne $reviewKey) { throw 'Shell settings changed after review.' }
    Assert-Targets $plan.Target
    $installed = $false
    if (-not $SkipInstall) { $installed = Install-PowerShell7 }
    $executable = Find-PowerShell7

    # Apply the user policy in the target edition, not in Windows PowerShell 5.1.
    if ($PSVersionTable.PSVersion.Major -lt 7) {
        $arguments = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath,
            '-SkipInstall', '-Resumed', '-ExpectedTargets', $reviewKey)
        if ($SettingsPath) { $arguments += @('-SettingsPath', (Resolve-FilePath $SettingsPath)) }
        if ($VSCodeSettingsPath) { $arguments += @('-VSCodeSettingsPath', (Resolve-FilePath $VSCodeSettingsPath)) }
        & $executable @arguments
        if ($global:LASTEXITCODE -eq 21) {
            $global:LASTEXITCODE = 0
            if ($Menu -and -not $installed) { $Menu.Status = 'unchanged' }
        } elseif ($global:LASTEXITCODE -ne 0) {
            throw "PowerShell 7 setup failed with exit code $global:LASTEXITCODE."
        }
        return
    }

    foreach ($item in $plan) {
        if ($item.Kind -eq 'Terminal') { Set-TerminalPowerShellDefault $item.Document $executable }
        else { Set-EditorPowerShellDefault $item.Document $executable }
    }
    $changes = @($plan | Where-Object { $_.Document.Changed })
    $policyChanged = Invoke-ChangeSet $plan.Target {
        Set-PowerShellUserPolicy
        foreach ($item in $changes) {
            Save-SettingsDocument $item.Document
            Write-Status "Configure $($item.Kind) defaults"
            Write-Detail $item.Target.Path
        }
    }
    if ($changes.Count) {
        Write-Summary "PowerShell 7 defaults updated in $($changes.Count) settings files"
    } elseif ($installed -or $policyChanged) {
        Write-Summary 'PowerShell 7 configured. Shell defaults were already current.'
    } else {
        Write-Unchanged 'PowerShell 7 was already the default in the detected settings.'
        if ($Resumed) { exit 21 }
    }
    Write-Detail 'Restart Windows Terminal and VS Code, then open a new terminal.'
} catch {
    if ($Menu) { throw }
    Write-Failure $_.Exception.Message
    exit 1
}
