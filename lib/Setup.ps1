# Loaded first by every script.

# Settings files have optional keys, so reading a missing one must stay silent.
Set-StrictMode -Off

. (Join-Path $PSScriptRoot 'Cli.ps1')
. (Join-Path $PSScriptRoot 'Screen.ps1')
. (Join-Path $PSScriptRoot 'Menu.ps1')
. (Join-Path $PSScriptRoot 'Json.ps1')
. (Join-Path $PSScriptRoot 'State.ps1')
. (Join-Path $PSScriptRoot 'Packages.ps1')

# Source files stay ASCII, because Windows PowerShell misreads UTF-8 without a byte order mark.
$script:Flavors = [ordered]@{
    frappe = "Frapp$([char]0xE9)"
    latte = 'Latte'
    macchiato = 'Macchiato'
    mocha = 'Mocha'
}

function Assert-Windows {
    if ($env:OS -ne 'Windows_NT') {
        throw 'This only runs on Windows.'
    }
}

# Run a script body, then put the terminal back the way it was.
function Invoke-Setup {
    param([scriptblock]$Body)

    $encoding = [Console]::OutputEncoding
    $failed = $false

    try {
        [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
        Assert-Windows
        & $Body
    } catch {
        # The launcher shows a failed check in its own list.
        if ($Menu -and $Status) {
            throw
        }

        Close-Screen
        Write-Failure $_.Exception.Message
        $failed = $true
    } finally {
        # The launcher keeps its screen up when the user only went back.
        if (-not $Menu) {
            Close-Screen
        }

        [Console]::OutputEncoding = $encoding
    }

    if ($failed -and -not $Menu) {
        exit 1
    }
}

# "-Yes" asks nothing, other options skip to the last page, and no options show the menu.
function Get-WizardMode {
    param([Collections.IDictionary]$Options, [bool]$Yes)

    if ($Yes) {
        return 'yes'
    }

    if (@($Options.Keys | Where-Object { $_ -ne 'Menu' }).Count) {
        return 'review'
    }

    return 'menu'
}
