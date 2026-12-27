# The line in a PowerShell profile that loads Starship or Oh My Posh.

. (Join-Path $PSScriptRoot 'Packages.ps1')

# Only match a loader that has a line to itself, in any of its common spellings.
$script:LoaderPatterns = @{
    Starship = '(?:Invoke-Expression|iex)\s*\(\s*{0}\s+init\s+powershell\b[^\r\n]*\)'
    OhMyPosh = '{0}\s+init\s+(?:pwsh|powershell)\b[^\r\n]*\|\s*(?:Invoke-Expression|iex)'
}

$script:LoaderPrograms = @{
    Starship = 'starship'
    OhMyPosh = 'oh-my-posh'
}

# PowerShell 7 comes first, then the one that ships with Windows.
function Get-Shells {
    $documents = [Environment]::GetFolderPath('MyDocuments')
    $pwsh = Find-PowerShell7

    if ($pwsh) {
        @{
            Name = 'PowerShell 7'
            Path = $pwsh
            Profile = Join-Path $documents 'PowerShell/Microsoft.PowerShell_profile.ps1'
        }
    }

    @{
        Name = 'Windows PowerShell'
        Path = Join-Path $env:WINDIR 'System32/WindowsPowerShell/v1.0/powershell.exe'
        Profile = Join-Path $documents 'WindowsPowerShell/Microsoft.PowerShell_profile.ps1'
    }
}

# Find the loaders in a profile. The last one decides which prompt is shown.
function Find-Loader {
    param([string]$Text)

    $loaders = foreach ($owner in $LoaderPatterns.Keys) {
        $name = $LoaderPrograms[$owner]
        $program = "(?:&?\s*$name(?:\.exe)?|&\s*(?:'[^\r\n]*?$name(?:\.exe)?'|`"[^\r\n]*?$name(?:\.exe)?`"))"
        $pattern = '(?im)^' + $LoaderPatterns[$owner].Replace('{0}', $program) + '(?=[ \t]*\r?$)'

        foreach ($match in [regex]::Matches($Text, $pattern)) {
            @{ Owner = $owner; Text = $match.Value; Index = $match.Index; Length = $match.Length }
        }
    }

    $loaders | Sort-Object { $_.Index } | Select-Object -Last 1
}

# True if the profile loads this prompt anywhere, even inside a condition.
function Test-LoaderMention {
    param([string]$Text, [string]$Owner)

    return $Text -match "(?im)^[^#\r\n]*$($LoaderPrograms[$Owner])(?:\.exe)?['`"]?\s+init\s"
}

function Get-ProfileState {
    param([hashtable]$Shell, [string]$Owner)

    $file = Read-TextFile $Shell.Profile
    $loader = Find-Loader $file.Text
    $record = Read-Record $Shell.Profile Profile

    # The line is ours only while it still reads the way it was written.
    $managed = $loader -and $record.Loader -ceq $loader.Text

    return @{
        Shell = $Shell
        File = $file
        Loader = $loader
        Record = if ($managed) { $record }
        Enabled = $loader.Owner -eq $Owner -or (-not $loader -and (Test-LoaderMention $file.Text $Owner))
        CanRemove = $managed -and $loader.Owner -eq $Owner
    }
}

# Everything the prompt scripts share: the program, the profiles, and the one to edit.
function Get-PromptSetup {
    param([string]$Owner, [string]$Program, [bool]$Legacy)

    $profiles = @(Get-Shells | ForEach-Object { Get-ProfileState $_ $Owner })
    $target = $profiles[0]

    if ($Legacy) {
        $target = $profiles[-1]
    }

    return @{
        Program = Find-Program $Program
        Profiles = $profiles
        Target = $target
    }
}

# True if installing would change the profile. Any working Starship line is good enough,
# but Oh My Posh names its theme there.
function Test-ProfileChange {
    param([hashtable]$State, [string]$Owner, [string]$Line)

    if ($State.Loader.Text -ceq $Line) {
        return $false
    }

    return $Owner -ne 'Starship' -or -not $State.Enabled -or $State.CanRemove
}

function Install-Loader {
    param([hashtable]$State, [string]$Owner, [string]$Line)

    $path = $State.Shell.Profile

    if (-not (Test-ProfileChange $State $Owner $Line)) {
        Write-Step $path 'no change'

        return
    }

    $file = $State.File
    $loader = $State.Loader
    $record = @{ Owner = $Owner; Loader = $Line; Previous = $loader.Text; Placement = 'replaced' }

    if ($State.Record) {
        # Switching prompts must not lose the line that was there before either of them.
        $record.Previous = $State.Record.Previous
        $record.Placement = $State.Record.Placement
    } elseif (-not [IO.File]::Exists($path)) {
        $record.Placement = 'created'
    } elseif (-not $loader) {
        $record.Placement = 'appended'
    }

    if ($loader) {
        $file.Text = $file.Text.Remove($loader.Index, $loader.Length).Insert($loader.Index, $Line)
    } else {
        $newline = if ($file.Text -match '\r?\n') { $Matches[0] } else { [Environment]::NewLine }

        if ($file.Text -and -not $file.Text.EndsWith("`n")) {
            $file.Text += $newline
            $record.Placement = 'joined'
        }

        $file.Text += $Line + $newline
    }

    Save-TextFile $path $file
    Save-Record $path Profile $record
    Write-Step $path
}

function Remove-Loader {
    param([hashtable]$State)

    $path = $State.Shell.Profile
    $file = $State.File
    $start = $State.Loader.Index
    $previous = [string]$State.Record.Previous
    $rest = $file.Text.Substring($start + $State.Loader.Length)

    if (-not $previous) {
        # Take the line break along with the line.
        $rest = $rest -replace '^[ \t]*\r?\n', ''
    }

    $before = $file.Text.Substring(0, $start)

    # The line break in front was added too.
    if ($State.Record.Placement -eq 'joined' -and -not $previous -and -not $rest) {
        $before = $before -replace '\r?\n$', ''
    }

    $file.Text = $before + $previous + $rest
    Remove-Record $path Profile

    if ($State.Record.Placement -eq 'created' -and -not $file.Text.Trim()) {
        [IO.File]::Delete($path)
        Write-Step $path 'deleted'

        return
    }

    Save-TextFile $path $file
    Write-Step $path 'restored'
}

# The first line is the short state for the menu.
function Write-PromptStatus {
    param([hashtable]$Setup, [string]$Style)

    $enabled = @($Setup.Profiles | Where-Object { $_.Enabled })

    if ($enabled.Count -and -not $Setup.Program) {
        'Program missing'
    } elseif (-not $Setup.Program) {
        'Not installed'
    } elseif (-not $enabled.Count) {
        'Installed, not in profile'
    } elseif ($Style) {
        $Style
    } else {
        'Installed'
    }

    if ($Setup.Program) {
        "  $($Setup.Program.Path)"
    }

    foreach ($state in $enabled) {
        "  $($state.Shell.Profile)"
    }
}

# The S key on the first page switches between the two editions of PowerShell.
function Add-ShellSwitch {
    param([hashtable]$Page, [hashtable]$Setup)

    $Page.Note = $Setup.Target.Shell.Name

    if ($Setup.Profiles.Count -gt 1) {
        $other = $Setup.Profiles | Where-Object { $_ -ne $Setup.Target } | Select-Object -First 1

        $Page.Switch = @{
            Label = $other.Shell.Name
            Action = { $Setup.Target = $other }.GetNewClosure()
        }
    }

    return $Page
}
