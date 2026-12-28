# Programs from WinGet. To add one, list it here and call Install-Program with its key.
#
#   Title      shown in menus
#   Id         WinGet package
#   Command    name on the PATH
#   Files      where to look when it is not on the PATH
#   FilesFirst prefer those files over the PATH

$script:Programs = @{
    PowerShell7 = @{
        Title = 'PowerShell 7'
        Id = 'Microsoft.PowerShell'
        Command = 'pwsh'
        FilesFirst = $true
        Files = @(
            '$env:ProgramFiles\PowerShell\7\pwsh.exe'
            '$env:LOCALAPPDATA\Programs\PowerShell\7\pwsh.exe'
            '$env:LOCALAPPDATA\Microsoft\WindowsApps\pwsh.exe'
        )
    }

    Starship = @{
        Title = 'Starship'
        Id = 'Starship.Starship'
        Command = 'starship'
        Files = @(
            '$env:LOCALAPPDATA\Programs\starship\bin\starship.exe'
            '$env:LOCALAPPDATA\Microsoft\WinGet\Links\starship.exe'
            '$env:ProgramFiles\starship\bin\starship.exe'
        )
    }

    OhMyPosh = @{
        Title = 'Oh My Posh'
        Id = 'JanDeDobbeleer.OhMyPosh'
        Command = 'oh-my-posh'
        Files = @(
            '$env:LOCALAPPDATA\Programs\oh-my-posh\bin\oh-my-posh.exe'
            '$env:LOCALAPPDATA\Microsoft\WindowsApps\oh-my-posh.exe'
            '$env:LOCALAPPDATA\Microsoft\WinGet\Links\oh-my-posh.exe'
            '$env:ProgramFiles\oh-my-posh\bin\oh-my-posh.exe'
        )
    }

    SevenZip = @{
        Title = '7-Zip'
        Id = '7zip.7zip'
        Command = '7z'
        FilesFirst = $true
        Files = @('$env:ProgramFiles\7-Zip\7z.exe')
    }

    Git = @{
        Title = 'Git'
        Id = 'Git.Git'
        Command = 'git'
        Files = @(
            '$env:ProgramFiles\Git\cmd\git.exe'
            '$env:LOCALAPPDATA\Programs\Git\cmd\git.exe'
        )
    }

    # Git brings a gpg of its own, which keeps its keys in another folder.
    Gpg = @{
        Title = 'GPG'
        Id = 'GnuPG.GnuPG'
        Command = 'gpg'
        FilesFirst = $true
        Files = @(
            '$env:ProgramFiles\GnuPG\bin\gpg.exe'
            '${env:ProgramFiles(x86)}\GnuPG\bin\gpg.exe'
        )
    }

    Chocolatey = @{
        Title = 'Chocolatey'
        Id = 'Chocolatey.Chocolatey'
        Command = 'choco'
        FilesFirst = $true
        Files = @(
            '$env:ChocolateyInstall\bin\choco.exe'
            '$env:ProgramData\chocolatey\bin\choco.exe'
        )
    }
}

# WinGet reports these when the newest version is already installed.
$script:WinGetCurrent = -1978335189, -1978335135
$script:WinGetNotFound = -1978335212

function Invoke-WinGet {
    param([string]$Name, [string[]]$Arguments, [int[]]$SuccessCodes)

    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

    if (-not $winget) {
        throw 'WinGet is missing. Install App Installer from the Microsoft Store.'
    }

    $arguments = $Arguments + '--exact', '--source', 'winget', '--accept-source-agreements', '--disable-interactivity'

    Invoke-Program $Name $winget.Source $arguments -SuccessCodes $SuccessCodes
}

# Install or update a program, then return where it is.
function Install-Program {
    param([string]$Key)

    $program = $Programs[$Key]

    Invoke-WinGet $program.Title @('install', '--id', $program.Id, '--accept-package-agreements') (@(0) + $WinGetCurrent)
    Update-SessionPath

    $found = Find-Program $Key

    if (-not $found) {
        throw "Could not find $($program.Title) after installing it. Try again in a new window."
    }

    return $found
}

function Uninstall-Program {
    param([string]$Key)

    $program = $Programs[$Key]

    Invoke-WinGet "remove $($program.Title)" @('uninstall', '--id', $program.Id) @(0, $WinGetNotFound)
}

# Return the path of a program and how to call it from a profile.
function Find-Program {
    param([string]$Key)

    $program = $Programs[$Key]

    $command = Get-Command $program.Command -CommandType Application -ErrorAction SilentlyContinue |
        Select-Object -First 1

    if ($command -and -not $program.FilesFirst) {
        return @{ Path = $command.Source; Call = $program.Command }
    }

    foreach ($pattern in $program.Files) {
        $path = $ExecutionContext.InvokeCommand.ExpandString($pattern)

        # Store programs are aliases that .NET cannot always open, so use Test-Path.
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            return @{ Path = $path; Call = "& `"$pattern`"" }
        }
    }

    if ($command) {
        return @{ Path = $command.Source; Call = $program.Command }
    }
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
