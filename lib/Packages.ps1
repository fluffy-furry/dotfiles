# Programs installed with WinGet, and where to find them afterwards.

# WinGet reports these when the newest version is already installed.
$script:WinGetCurrent = -1978335189, -1978335135

function Install-WinGetPackage {
    param([string]$Name, [string]$Id)

    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

    if (-not $winget) {
        throw 'WinGet is missing. Install App Installer from the Microsoft Store.'
    }

    $arguments = @(
        'install', '--id', $Id, '--exact', '--source', 'winget'
        '--accept-package-agreements', '--accept-source-agreements', '--disable-interactivity'
    )

    Invoke-Program $Name $winget.Source $arguments -SuccessCodes (@(0) + $WinGetCurrent)
    Update-SessionPath
}

# An installer changes the PATH of new terminals only, so read it again for this one.
function Update-SessionPath {
    $current = $env:Path -split ';'

    $added = foreach ($scope in 'Machine', 'User') {
        [Environment]::GetEnvironmentVariable('Path', $scope) -split ';' | Where-Object { $_ -and $_ -notin $current }
    }

    if ($added) {
        $env:Path = ($current + $added) -join ';'
    }
}

# Return the path of a program and how to call it from a profile.
function Find-Program {
    param([string]$Name)

    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

    if ($command) {
        return @{ Path = $command.Source; Call = $Name }
    }

    foreach ($pattern in @(
        "`$env:LOCALAPPDATA\Programs\$Name\bin\$Name.exe"
        "`$env:LOCALAPPDATA\Microsoft\WinGet\Links\$Name.exe"
        "`$env:ProgramFiles\$Name\bin\$Name.exe"
    )) {
        $path = $ExecutionContext.InvokeCommand.ExpandString($pattern)

        if ([IO.File]::Exists($path)) {
            return @{ Path = $path; Call = "& `"$pattern`"" }
        }
    }
}

function Find-PowerShell7 {
    $candidates = @(
        "$env:ProgramFiles\PowerShell\7\pwsh.exe"
        "$env:LOCALAPPDATA\Programs\PowerShell\7\pwsh.exe"
        "$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe"
        (Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue).Source
    )

    # The Store version is an alias that .NET cannot always open, so use Test-Path.
    foreach ($path in $candidates) {
        if ($path -and (Test-Path -LiteralPath $path)) {
            return $path
        }
    }
}

# Run a command in another edition of PowerShell. Each edition has its own execution policy.
function Invoke-Shell {
    param([string]$Path, [string]$Command)

    & $Path -NoLogo -NoProfile -NonInteractive -Command $Command
}

# True if a new window of this shell would refuse to load a profile.
function Test-ProfileBlocked {
    param([string]$Shell)

    $command = "'MachinePolicy', 'UserPolicy', 'CurrentUser', 'LocalMachine' | " +
        "ForEach-Object { (Get-ExecutionPolicy -Scope `$_).ToString() }"

    $policy = Invoke-Shell $Shell $command | Where-Object { $_ -ne 'Undefined' } | Select-Object -First 1

    return $policy -in $null, 'Restricted', 'AllSigned'
}

function Enable-Profile {
    param([string]$Name, [string]$Shell)

    $null = Invoke-Shell $Shell 'Set-ExecutionPolicy RemoteSigned -Scope CurrentUser -Force' 2>&1

    if (Test-ProfileBlocked $Shell) {
        throw "A group policy stops $Name from loading profiles."
    }

    Write-Step "$Name scripts" 'allowed'
}
