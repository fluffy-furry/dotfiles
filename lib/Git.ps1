# Git settings, GPG keys and the GitHub account behind them.

$script:DeveloperKey = 'SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock'
$script:DeveloperValue = 'AllowDevelopmentWithoutDevLicense'

function Get-GitSetting {
    param([string]$Name, [string[]]$Options = @())

    if (-not $git) {
        return
    }

    $result = Read-Program $git.Path (@('config', '--global') + $Options + @('--get', $Name))

    if ($result -and $result.Code -eq 0) {
        return $result.Text.TrimEnd("`r", "`n")
    }
}

function Set-GitSetting {
    param([string]$Name, [string]$Value)

    $result = Read-Program $git.Path 'config', '--global', $Name, $Value

    if (-not $result -or $result.Code -ne 0) {
        throw "Could not set $Name. $($result.Error)"
    }

    Write-Step $Name 'set'
}

function Remove-GitSetting {
    param([string]$Name)

    $result = Read-Program $git.Path 'config', '--global', '--unset-all', $Name

    if (-not $result -or $result.Code -ne 0) {
        throw "Could not remove $Name. $($result.Error)"
    }

    Write-Step $Name 'removed'
}

# Prefer the gpg that Git is set to use, then the installed one, then the one inside Git if it has keys.
function Find-Gpg {
    $current = Get-GitSetting 'gpg.program'

    if ($current -and (Test-Path -LiteralPath $current -PathType Leaf)) {
        return @{ Path = $current }
    }

    $installed = Find-Program Gpg

    if ($installed) {
        return $installed
    }

    if ($git) {
        $bundled = Join-Path (Split-Path (Split-Path $git.Path)) 'usr/bin/gpg.exe'

        if ((Test-Path -LiteralPath $bundled) -and (Test-Path (Join-Path $HOME '.gnupg/private-keys-v1.d/*.key'))) {
            return @{ Path = $bundled; Bundled = $true }
        }
    }
}

# List the secret keys that can sign. The filter can be an ID, a fingerprint or an email.
function Get-SigningKeys {
    param([string]$Filter)

    if (-not $gpg) {
        return
    }

    $arguments = @('--batch', '--with-colons', '--list-secret-keys')

    if ($Filter) {
        $arguments += '--', $Filter
    }

    $result = Read-Program $gpg.Path $arguments

    if (-not $result -or $result.Code -ne 0) {
        return
    }

    $keys = [Collections.Generic.List[hashtable]]::new()
    $key = $null

    foreach ($line in $result.Text -split '\r?\n') {
        $fields = $line -split ':'

        if ($fields[0] -eq 'sec') {
            $key = $null

            # r, e, d, n and i mark unusable keys. A capital S means the key can sign.
            if ($fields[1] -notmatch '^[redni]' -and $fields[11] -cmatch 'S' -and $fields[11] -cnotmatch 'D') {
                $key = @{ Id = $fields[4]; Owner = ''; Emails = @() }
                $keys.Add($key)
            }
        } elseif ($fields[0] -eq 'uid' -and $key -and $fields[1] -notmatch '^[re]') {
            # GPG writes special characters as \x3a.
            $owner = [regex]::Replace($fields[9], '\\x([0-9a-fA-F]{2})', {
                param($match)
                [string][char][Convert]::ToInt32($match.Groups[1].Value, 16)
            })

            $owner = $owner -replace '\p{C}', '?'

            if (-not $key.Owner) {
                $key.Owner = $owner
            }

            if ($owner -match '<([^<>\s]+@[^<>\s]+)>$') {
                $key.Emails += $Matches[1]
            }
        }
    }

    return $keys.ToArray()
}

function Invoke-GitHub {
    param([string]$Path, [string]$Endpoint)

    $result = Read-Program $Path @('api', '--hostname', 'github.com', $Endpoint) 10

    if ($result -and $result.Code -eq 0) {
        # Returning a variable hands out a list one by one in both editions of PowerShell.
        $data = ConvertFrom-Json $result.Text

        return $data
    }
}

# Ask gh for the account it is signed in with. Returns nothing without gh or an account.
function Get-GitHubAccount {
    $gh = Get-Command gh -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1

    if (-not $gh) {
        return
    }

    $user = Invoke-GitHub $gh.Source 'user'

    if (-not $user.login -or -not $user.id) {
        return
    }

    # Private addresses need the user:email scope, which gh does not ask for by default.
    $emails = @(Invoke-GitHub $gh.Source 'user/emails' | Where-Object { $_.verified } | ForEach-Object { $_.email })

    return @{
        Login = $user.login
        Name = $user.name
        NoReply = "$($user.id)+$($user.login)@users.noreply.github.com"
        Emails = @(@($user.email) + $emails | Where-Object { $_ })
    }
}

# Windows only lets normal programs create symlinks in Developer Mode.
function Test-DeveloperMode {
    $key = [Microsoft.Win32.Registry]::LocalMachine.OpenSubKey($DeveloperKey)

    if (-not $key) {
        return $false
    }

    try {
        return $key.GetValue($DeveloperValue) -eq 1
    } finally {
        $key.Dispose()
    }
}

function Set-DeveloperMode {
    param([bool]$Enabled)

    $path = "HKLM:\$DeveloperKey"

    if ($Enabled) {
        Invoke-Elevated 'Developer Mode' (
            "if (-not (Test-Path '$path')) { `$null = New-Item '$path' -Force }; " +
            "Set-ItemProperty '$path' '$DeveloperValue' 1 -Type DWord"
        )

        # Removal turns it off again, but only if it was off before.
        Save-Record $DeveloperKey DeveloperMode @{}

        return
    }

    Invoke-Elevated 'Developer Mode off' "Set-ItemProperty '$path' '$DeveloperValue' 0 -Type DWord"
    Remove-Record $DeveloperKey DeveloperMode
}
