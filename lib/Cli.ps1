# Plain output, shared by every script. Colors come from the terminal's own palette.

$script:Escape = [char]27
$script:LineWidth = 62

$script:Colors = @{
    Normal   = '32'
    Bright   = '92'
    Selected = '7;92'
}

function Test-Terminal {
    if ([Console]::IsOutputRedirected -or $env:TERM -eq 'dumb') {
        return $false
    }

    return $Host.UI.SupportsVirtualTerminal
}

function Test-Color {
    if ($null -ne $env:NO_COLOR -or $env:DOTFILES_NO_COLOR) {
        return $false
    }

    return Test-Terminal
}

function Format-Color {
    param([string]$Color, [string]$Text)

    if (-not $Text -or -not (Test-Color)) {
        return $Text
    }

    return "$Escape[$($Colors[$Color])m$Text$Escape[0m"
}

# Shorten paths in the home folder.
function Format-Home {
    param([string]$Text)

    $separator = [IO.Path]::DirectorySeparatorChar

    return $Text.Replace("$HOME$separator", "~$separator")
}

# Join a label and a value with dots, so the value ends at the right edge.
function Format-Leader {
    param([string]$Label, [string]$Value, [int]$Width)

    $dots = [Math]::Max(3, $Width - $Label.Length - $Value.Length - 2)

    return $Label + ' ' + ('.' * $dots) + ' ' + $Value
}

function Get-LineWidth {
    if (-not (Test-Terminal)) {
        return $LineWidth
    }

    # The spare column stops a full line from wrapping.
    return [Math]::Max(1, [Math]::Min($LineWidth, [Console]::WindowWidth - 3))
}

function Write-Line {
    param([string]$Text, [string]$Color = 'Normal')

    [Console]::Out.WriteLine((Format-Color $Color $Text))
}

function Write-Heading {
    param([string]$Text)

    Write-Line
    Write-Line "  > $($Text.ToUpperInvariant())" Bright
    Write-Line
}

# Show one step as "[NAME] ........ OK".
function Write-Step {
    param([string]$Name, [string]$Result = 'ok')

    $width = Get-LineWidth
    $label = Format-Home $Name

    # Keep the end of a long path, since that part names the file.
    $room = $width - $Result.Length - 7

    if ($label.Length -gt $room -and $room -gt 3) {
        $label = '...' + $label.Substring($label.Length - $room + 3)
    }

    $line = Format-Leader "[$label]".ToUpperInvariant() $Result.ToUpperInvariant() $width

    Write-Line "  $line" Bright
}

function Write-Note {
    param([string]$Text)

    Write-Line "  $((Format-Home $Text).ToUpperInvariant())"
}

function Write-Failure {
    param([string]$Text)

    $label = Format-Color Selected ' ERROR '
    $message = Format-Color Bright (Format-Home $Text).ToUpperInvariant()

    [Console]::Error.WriteLine("  $label $message")
}

# Redraw the current line. It stays unfinished until Write-Step replaces it.
function Write-Progressing {
    param([string]$Text)

    [Console]::Out.Write("`r$Escape[K" + (Format-Color Bright $Text))
}

function Clear-Progress {
    if (Test-Terminal) {
        [Console]::Out.Write("`r$Escape[K")
    }
}

# Print the end of a log without the blank lines and progress bars.
function Write-LogTail {
    param([string[]]$Paths)

    $lines = foreach ($path in $Paths) {
        [IO.File]::ReadAllText($path) -split '[\r\n]+' | Where-Object { $_ -match '\w{3}' }
    }

    $lines | Select-Object -Last 12 | ForEach-Object { Write-Line "    $($_.Trim())" }
}

# Quote arguments by the rules that Windows programs use to split them again.
function Join-Arguments {
    param([string[]]$Arguments)

    $quoted = foreach ($argument in $Arguments) {
        if ($argument -and $argument -notmatch '[\s"]') {
            $argument
        } else {
            $escaped = $argument -replace '(\\*)"', '$1$1\"' -replace '(\\+)$', '$1$1'
            "`"$escaped`""
        }
    }

    return $quoted -join ' '
}

# Run a program without showing anything. Returns nothing if it takes too long.
function Read-Program {
    param([string]$Path, [string[]]$Arguments, [int]$Seconds = 15)

    $start = [Diagnostics.ProcessStartInfo]::new($Path, (Join-Arguments $Arguments))
    $start.UseShellExecute = $false
    $start.CreateNoWindow = $true
    $start.RedirectStandardOutput = $true
    $start.RedirectStandardError = $true
    $start.StandardOutputEncoding = [Text.UTF8Encoding]::new($false)

    $process = [Diagnostics.Process]::Start($start)

    try {
        $output = $process.StandardOutput.ReadToEndAsync()
        $errors = $process.StandardError.ReadToEndAsync()

        if (-not $process.WaitForExit(1000 * $Seconds)) {
            $process.Kill()

            return
        }

        if ($output.Wait(2000) -and $errors.Wait(2000)) {
            return @{ Code = $process.ExitCode; Text = $output.Result; Error = $errors.Result.Trim() }
        }
    } finally {
        $process.Dispose()
    }
}

# Run a few commands as administrator. Windows asks for permission first.
function Invoke-Elevated {
    param([string]$Name, [string]$Command)

    $script = "`$ErrorActionPreference = 'Stop'; try { $Command } catch { exit 1 }"
    $encoded = [Convert]::ToBase64String([Text.Encoding]::Unicode.GetBytes($script))
    $shell = Join-Path $env:WINDIR 'System32/WindowsPowerShell/v1.0/powershell.exe'
    $arguments = '-NoLogo', '-NoProfile', '-NonInteractive', '-EncodedCommand', $encoded

    try {
        $process = Start-Process -FilePath $shell -ArgumentList $arguments -Verb RunAs -WindowStyle Hidden -PassThru
        $null = $process.Handle
    } catch {
        throw "$Name needs admin permission."
    }

    Wait-Program $Name $process

    if ($process.ExitCode -ne 0) {
        Write-Step $Name 'failed'

        throw "$Name failed."
    }

    Write-Step $Name
}

# Run a noisy program behind one line. Show its output only if it fails.
function Invoke-Program {
    param(
        [string]$Name,
        [string]$Path,
        [string[]]$Arguments,
        [int[]]$SuccessCodes = @(0),
        [switch]$Silent
    )

    $output = [IO.Path]::GetTempFileName()
    $errors = [IO.Path]::GetTempFileName()
    $process = $null

    try {
        $process = Start-Process -FilePath $Path -ArgumentList (Join-Arguments $Arguments) -NoNewWindow -PassThru `
            -RedirectStandardOutput $output -RedirectStandardError $errors

        # Windows PowerShell only keeps the exit code if the handle was opened in time.
        $null = $process.Handle

        Wait-Program $Name $process

        if ($process.ExitCode -in $SuccessCodes) {
            if (-not $Silent) {
                Write-Step $Name
            }

            return
        }

        Write-Step $Name 'failed'
        Write-LogTail $output, $errors

        throw "$Name failed with code $($process.ExitCode)."
    } finally {
        if ($process -and -not $process.HasExited) {
            $process.Kill()
            $process.WaitForExit()
        }

        [IO.File]::Delete($output)
        [IO.File]::Delete($errors)
    }
}

function Wait-Program {
    param([string]$Name, $Process)

    $frames = '|', '/', '-', '\'
    $frame = 0
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $label = "[$Name]".ToUpperInvariant()

    while (-not $Process.WaitForExit(100)) {
        if (-not (Test-Terminal)) {
            continue
        }

        $state = $frames[$frame % 4]
        $frame++

        if ($timer.Elapsed.TotalSeconds -ge 3) {
            $state = "$([int]$timer.Elapsed.TotalSeconds)S $state"
        }

        Write-Progressing "  $(Format-Leader $label $state (Get-LineWidth))"
    }

    # The version without a time limit also waits for the last output.
    $Process.WaitForExit()
    Clear-Progress
}

function Write-Usage {
    param([string]$Command, [string]$Description, [Collections.IDictionary]$Options)

    $Options['-Help'] = 'show this help'
    $width = ($Options.Keys | Measure-Object -Property Length -Maximum).Maximum

    "Usage: $Command"
    ''
    $Description
    ''

    foreach ($option in $Options.Keys) {
        "  $($option.PadRight($width))  $($Options[$option])"
    }
}
