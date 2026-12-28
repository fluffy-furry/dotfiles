#Requires -Version 5.1
[CmdletBinding()]
param(
    [string]$Key,
    [string]$Email,
    [string]$Name,
    [switch]$Symlinks,
    [switch]$Status,
    [switch]$Remove,
    [switch]$Yes,
    [switch]$Help,
    [Parameter(DontShow)][hashtable]$Menu
)

$ErrorActionPreference = 'Stop'

. (Join-Path $PSScriptRoot '../lib/Setup.ps1')
. (Join-Path $PSScriptRoot '../lib/Git.ps1')

$options = $PSBoundParameters

function Show-Usage {
    Write-Usage '.\scripts\Configure-Git.ps1 [options]' 'Install Git & GPG, then set up signing, name, email and symlinks.' ([ordered]@{
        '-Key ID' = 'signing key'
        '-Email EMAIL' = 'commit email'
        '-Name NAME' = 'commit name'
        '-Symlinks' = 'enable symlinks, turns on Developer Mode'
        '-Remove' = 'remove all of these settings'
        '-Yes' = 'skip the prompts'
        '-Status' = 'show the current setup'
    })
}

function Read-Setup {
    $script:git = Find-Program Git
    $script:gpg = Find-Gpg

    $script:current = @{
        Key = Get-GitSetting 'user.signingkey'
        Email = Get-GitSetting 'user.email'
        Name = Get-GitSetting 'user.name'
        Format = Get-GitSetting 'gpg.format'
        Program = Get-GitSetting 'gpg.program'
        Signing = (Get-GitSetting 'commit.gpgsign' '--type=bool') -eq 'true'
        Symlinks = (Get-GitSetting 'core.symlinks' '--type=bool') -eq 'true'
    }

    $script:developerMode = Test-DeveloperMode
    $script:ownsDeveloperMode = $developerMode -and [bool](Read-Record $DeveloperKey DeveloperMode)
}

function Test-UsesGpg {
    return $current.Format -in $null, '', 'openpgp'
}

function Show-Status {
    if (-not $git) {
        'Not installed'

        return
    }

    if (-not $current.Signing) {
        'Installed, not signing'
    } elseif (-not (Test-UsesGpg)) {
        'Installed'
    } elseif (-not $gpg) {
        'Installed, GPG missing'
    } elseif (-not $current.Key -or -not (Get-SigningKeys $current.Key)) {
        'Installed, key missing'
    } else {
        'Installed'
    }

    $symlinks = if (-not $current.Symlinks) {
        'off'
    } elseif ($developerMode) {
        'on'
    } else {
        'on, but Developer Mode is off'
    }

    "  Key: $(if ($current.Key) { $current.Key } else { 'not set' })"
    "  Email: $(if ($current.Email) { $current.Email } else { 'not set' })"
    "  Name: $(if ($current.Name) { $current.Name } else { 'not set' })"
    "  Symlinks: $symlinks"
}

# --- First part: what to do

function New-TaskPage {
    $choices = [ordered]@{}
    $details = @{}

    if (-not $git) {
        $choices.Git = 'Install Git'
    }

    if (-not $gpg) {
        $choices.Gpg = 'Install GPG'
    }

    $choices.Identity = 'Signing, name & email'
    $choices.Symlinks = 'Enable symlinks'
    $details.Symlinks = if ($current.Symlinks -and $developerMode) { 'on' } else { 'needs admin' }

    $page = New-Page Tasks 'Set up Git' $choices $details -Multiple
    $page.Next = 'Continue'

    # Symlinks need Developer Mode, which changes more than Git, so that one is up to you.
    $page.Checked = @($choices.Keys | Where-Object { $_ -ne 'Symlinks' })

    return $page
}

# Without the menu, the options decide.
function Get-DefaultTasks {
    $identity = $Key -or $Email -or $Name -or -not $Symlinks

    if (-not $git) {
        'Git'
    }

    if ($identity) {
        if (-not $gpg) {
            'Gpg'
        }

        'Identity'
    }

    if ($Symlinks) {
        'Symlinks'
    }
}

function Get-TaskFields {
    param([hashtable]$Answers)

    foreach ($task in $Answers.Tasks | Where-Object { $_ -in 'Git', 'Gpg' }) {
        New-Field Install $Programs[$task].Title
    }

    if ($Key) {
        New-Field Key $Key
    }

    if ($Email) {
        New-Field Email $Email -Exact
    }

    if ($Name) {
        New-Field Name $Name -Exact
    }

    if ('Identity' -in $Answers.Tasks -and -not $Key) {
        New-Field Key 'your only signing key, if you have one'
    }

    if ('Symlinks' -in $Answers.Tasks) {
        New-Field Symlinks 'on'

        if (-not $developerMode) {
            New-Field 'Turn on' 'Developer Mode, asks for admin'
        }
    }
}

# --- Second part: signing key, email and name

# Collects each value once, with a note about where it came from. Values keep their case.
function New-ValuePage {
    param([string]$Id, [string]$Title, [string]$Current, [object[]]$Offers, [hashtable]$Ask)

    $choices = [Collections.Specialized.OrderedDictionary]::new()
    $details = [Collections.Hashtable]::new()

    foreach ($offer in $Offers) {
        if ($offer.Value -and -not $choices.Contains($offer.Value)) {
            $choices.Add($offer.Value, $offer.Value)
            $details[$offer.Value] = $offer.Note
        }
    }

    if (-not $Current) {
        $choices.Add('', 'Leave unset')
    }

    $choices.Add('*ask', 'Type your own')

    $page = New-Page $Id $Title $choices $details -Exact
    $page.Ask = $Ask

    return $page
}

function New-KeyPage {
    if (-not $keys.Count) {
        return
    }

    $choices = [ordered]@{}
    $details = @{}

    foreach ($entry in $keys) {
        $choices[$entry.Id] = $entry.Id
        $details[$entry.Id] = $entry.Owner
    }

    $page = New-Page Key 'Signing key' $choices $details
    $page.Index = [Math]::Max(0, [Array]::IndexOf(@($keys | ForEach-Object { $_.Id }), $answers.Key))

    return $page
}

function New-EmailPage {
    $offers = @(
        @{ Value = $current.Email; Note = 'current' }
        @{ Value = $account.NoReply; Note = 'private' }

        foreach ($address in $account.Emails) {
            @{ Value = $address; Note = 'GitHub' }
        }

        foreach ($address in (Get-ChosenKey).Emails) {
            @{ Value = $address; Note = 'GPG key' }
        }
    )

    return New-ValuePage Email 'Commit email' $current.Email $offers @{
        Check = { param($text) $text -match '^[^\s@<>]+@[^\s@<>]+$' }
        Problem = 'Not an email address'
    }
}

function New-NamePage {
    # A key owner looks like "Name (comment) <email>".
    $keyName = ([string](Get-ChosenKey).Owner -replace ' <.*$', '') -replace ' \(.*$', ''

    if ($keyName -match '@') {
        $keyName = ''
    }

    $offers = @(
        @{ Value = $current.Name; Note = 'current' }
        @{ Value = $account.Name; Note = 'GitHub' }
        @{ Value = $keyName; Note = 'GPG key' }

        if (-not $account.Name) {
            @{ Value = $account.Login; Note = 'GitHub username' }
        }
    )

    return New-ValuePage Name 'Commit name' $current.Name $offers @{
        Check = { param($text) $text -match '\S' -and $text -notmatch '[<>]' }
        Problem = 'Type a name without < or >'
    }
}

function Get-ChosenKey {
    return $keys | Where-Object { $_.Id -eq $answers.Key } | Select-Object -First 1
}

function Get-IdentityFields {
    $chosen = Get-ChosenKey
    $address = if ($answers.Email) { $answers.Email } else { $current.Email }
    $person = if ($answers.Name) { $answers.Name } else { $current.Name }

    if ($chosen) {
        New-Field Key $chosen.Id
        New-Field Owner $chosen.Owner -Exact
        New-Field Sign 'every commit'
    } else {
        New-Field Key 'none'
    }

    New-Field Email $(if ($address) { $address } else { 'not set' }) -Exact
    New-Field Name $(if ($person) { $person } else { 'not set' }) -Exact

    if ($chosen -and $address -and $address -notin $chosen.Emails) {
        New-Field Note 'email not on key, GitHub shows Unverified'
    }
}

# Pick the key that was asked for, the current one, or the only one.
function Select-DefaultKey {
    if ($Key) {
        $match = Get-SigningKeys $Key | Select-Object -First 1

        if (-not $match) {
            throw "No usable signing key matches $Key."
        }

        return $match.Id
    }

    if ($current.Key) {
        $match = Get-SigningKeys $current.Key | Select-Object -First 1

        if ($match) {
            return $match.Id
        }
    }

    if ($keys.Count -gt 1 -and $mode -ne 'menu') {
        throw 'You have several keys. Pick one with -Key.'
    }

    if ($keys.Count) {
        return $keys[0].Id
    }
}

function Set-Identity {
    if ($answers.Key) {
        # Keep the current spelling if it already means this key. It may name a subkey.
        $value = $answers.Key

        if ($current.Key -and (Get-SigningKeys $current.Key | Select-Object -First 1).Id -eq $value) {
            $value = $current.Key
        }

        # Git may be set to sign with SSH or X.509, which cannot use a GPG key.
        if (-not (Test-UsesGpg)) {
            Set-GitSetting 'gpg.format' 'openpgp'
        }

        # Git would otherwise use its own gpg, which does not see these keys.
        $program = $gpg.Path.Replace('\', '/')

        if (-not $gpg.Bundled -and $current.Program -ne $program -and $current.Program -ne $gpg.Path) {
            Set-GitSetting 'gpg.program' $program
        }

        Set-GitSetting 'user.signingkey' $value
        Set-GitSetting 'commit.gpgsign' 'true'
    }

    if ($answers.Email) {
        Set-GitSetting 'user.email' $answers.Email
    }

    if ($answers.Name) {
        Set-GitSetting 'user.name' $answers.Name
    }

    if (-not $answers.Key) {
        Write-Note 'To sign commits, run gpg --full-generate-key'
        Write-Note 'in a new window, then this script again.'
    }
}

function Enable-Symlinks {
    if (-not $developerMode) {
        Set-DeveloperMode $true
    }

    Set-GitSetting 'core.symlinks' 'true'
    Write-Note 'Repositories you already cloned keep their own setting.'
}

# --- Removal

$settings = 'user.signingkey', 'commit.gpgsign', 'gpg.program', 'user.email', 'user.name', 'core.symlinks'

function Get-UsedSettings {
    foreach ($setting in $settings) {
        if (Get-GitSetting $setting) {
            $setting
        }
    }
}

function Get-RemoveFields {
    foreach ($setting in $used) {
        New-Field Remove "$setting = $(Get-GitSetting $setting)" -Exact
    }

    if ($ownsDeveloperMode) {
        New-Field 'Turn off' 'Developer Mode, asks for admin'
    }

    New-Field Keep 'Git, GPG and your keys'
}

function Remove-Setup {
    foreach ($setting in $used) {
        Remove-GitSetting $setting
    }

    if ($ownsDeveloperMode) {
        Set-DeveloperMode $false
    }
}

if ($Help) {
    Show-Usage

    return
}

Invoke-Setup {
    Read-Setup

    if ($Status) {
        Show-Status

        return
    }

    $used = @(Get-UsedSettings)
    $canRemove = $used.Count -gt 0 -or $ownsDeveloperMode

    if ($Remove -and -not $canRemove) {
        'Nothing to remove.'

        return
    }

    $mode = Get-WizardMode $options $Yes
    $answers = @{ Tasks = @(Get-DefaultTasks); Email = $Email; Name = $Name }

    $operation = Invoke-Wizard @{
        Title = 'Set up Git'
        Update = 'Change setup'
        Remove = 'Remove Git settings'
        Mode = $mode
        Operation = if ($Remove) { 'remove' } else { 'install' }
        CanRemove = $canRemove
        Answers = $answers
        Direct = $true

        Pages = @( { New-TaskPage } )
        Review = { Get-TaskFields $answers }
        RemoveReview = { Get-RemoveFields }
    }

    if (-not $operation) {
        return
    }

    if ($operation -eq 'remove') {
        Write-Heading 'Remove Git settings'
        Remove-Setup

        return
    }

    $installs = @($answers.Tasks | Where-Object { $_ -in 'Git', 'Gpg' })
    $identity = 'Identity' -in $answers.Tasks

    if ($installs.Count) {
        Write-Heading 'Install Git & GPG'

        foreach ($task in $installs) {
            $null = Install-Program $task
        }

        Read-Setup
    }

    if (-not $git) {
        throw 'Git is not installed.'
    }

    if ($identity) {
        $keys = @(Get-SigningKeys)
        $answers.Key = Select-DefaultKey

        if ($mode -eq 'menu') {
            $account = Get-GitHubAccount

            $operation = Invoke-Wizard @{
                Title = 'Set up Git'
                Accept = 'Apply'
                Mode = $mode
                Operation = 'install'
                Answers = $answers

                Pages = @(
                    { New-KeyPage }
                    { New-EmailPage }
                    { New-NamePage }
                )
                Review = { Get-IdentityFields }
            }

            if (-not $operation) {
                return
            }
        }
    }

    if ($identity -or 'Symlinks' -in $answers.Tasks) {
        Write-Heading 'Git'
    }

    if ($identity) {
        Set-Identity
    }

    if ('Symlinks' -in $answers.Tasks) {
        Enable-Symlinks
    }
}
