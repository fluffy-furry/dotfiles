if (-not $Status) { [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false) }
$script:Clock = [Diagnostics.Stopwatch]::StartNew()
# Oh My Posh Catppuccin: session blue, path pink, Git lavender. The two blends fill the five logo rows.
$script:Styles = @{
    Accent      = @('38;2;138;173;244', 'Blue')
    AccentBlend = @('38;2;192;181;237', 'Blue')
    Marker      = @('38;2;245;189;230', 'Magenta')
    InfoBlend   = @('38;2;214;189;239', 'Magenta')
    Info        = @('38;2;183;189;248', 'Cyan')

    Red      = @('38;2;237;135;150', 'Red')
    Peach    = @('38;2;245;169;127', 'DarkYellow')
    Yellow   = @('38;2;238;212;159', 'Yellow')
    Green    = @('38;2;166;218;149', 'Green')
    Teal     = @('38;2;139;213;202', 'DarkCyan')
    Sky      = @('38;2;145;215;227', 'Cyan')
    Sapphire = @('38;2;125;196;228', 'Blue')
    Mauve    = @('38;2;198;160;246', 'Magenta')
    Dim      = @('38;2;110;115;141', 'DarkGray')
}

$script:LabelColors = 'Accent', 'Green', 'Marker', 'Mauve', 'Sky', 'Yellow', 'Teal', 'Peach', 'Info'
$script:FieldIndex = 0
$script:ReviewRows = $null

function Get-TerminalWidth {
    param([switch]$StandardError)

    $redirected = if ($StandardError) { [Console]::IsErrorRedirected } else { [Console]::IsOutputRedirected }
    if ($redirected -or $env:TERM -eq 'dumb') {
        return 0
    }

    $width = [Console]::WindowWidth
    if ($width -gt 0) {
        return [Math]::Min(72, $width)
    }

    return 72
}

function Write-Part {
    param([string]$Text, [string]$Style, [switch]$StandardError, [IO.TextWriter]$Stream)

    if (-not $Stream) {
        $Stream = if ($StandardError) { [Console]::Error } else { [Console]::Out }
    }
    $disabled = $null -ne $env:NO_COLOR -or $env:DOTFILES_NO_COLOR

    if (-not $Style -or $disabled -or (-not $env:DOTFILES_COLOR -and -not (Get-TerminalWidth -StandardError:$StandardError))) {
        $stream.Write($Text)
        return
    }

    $colors = $script:Styles[$Style]
    if ($env:DOTFILES_COLOR -or $Host.UI.SupportsVirtualTerminal) {
        $esc = [char]27
        $stream.Write("$esc[$($colors[0])m$Text$esc[0m")
        return
    }

    $previous = [Console]::ForegroundColor
    try {
        [Console]::ForegroundColor = [ConsoleColor]$colors[1]
        $stream.Write($Text)
    } finally {
        [Console]::ForegroundColor = $previous
    }
}

function Write-CliLine {
    param(
        [object[]]$Parts,
        [switch]$StandardError,
        [IO.TextWriter]$Stream,
        [int]$Width = [int]::MaxValue,
        [Collections.Generic.List[int]]$Lengths
    )

    if ($null -ne $script:ReviewRows) {
        for ($i = 0; $i -lt $Parts.Count; $i += 2) {
            $Parts[$i] = [string]$Parts[$i] -replace '[\p{Cc}\p{Cf}]', '?'
        }
        $script:ReviewRows.Add($Parts)
        return
    }
    if (-not $Stream) {
        $Stream = if ($StandardError) { [Console]::Error } else { [Console]::Out }
    }

    # Count printable text before applying color. Esc may need to erase it at a different width.
    $length = 0
    for ($i = 0; $i -lt $Parts.Count -and $length -lt $Width; $i += 2) {
        $text = [string]$Parts[$i]
        if ($text.Length -gt $Width - $length) {
            $text = $text.Substring(0, $Width - $length)
        }
        Write-Part $text $Parts[$i + 1] -StandardError:$StandardError -Stream $Stream
        $length += $text.Length
    }
    $Stream.WriteLine()
    if ($null -ne $Lengths -and ($StandardError -or -not [Console]::IsOutputRedirected)) {
        $Lengths.Add($length)
    }
}

function Write-Logo {
    param([Collections.IDictionary]$Facts)

    $width = Get-TerminalWidth
    if ($width -lt 36) { return }

    $lines = @(
        '     _       _    __ _ _',
        '  __| | ___ | |_ / _(_) | ___  ___',
        ' / _` |/ _ \| __| |_| | |/ _ \/ __|',
        '| (_| | (_) | |_|  _| | |  __/\__ \',
        ' \__,_|\___/ \__|_| |_|_|\___||___/'
    )
    $gradient = 'Accent', 'AccentBlend', 'Marker', 'InfoBlend', 'Info'
    $swatches = 'Red', 'Peach', 'Yellow', 'Green', 'Teal', 'Sky', 'Sapphire', 'Accent', 'Info', 'Mauve', 'Marker'
    $keys = @($Facts.Keys)
    $showFacts = $width -ge 68 -and $keys.Count -eq 4

    for ($i = 0; $i -lt $lines.Count; $i++) {
        Write-Part $lines[$i] $gradient[$i]

        if ($showFacts) {
            $gap = ' ' * (40 - $lines[$i].Length)
            if ($i -lt $keys.Count) {
                $key = $keys[$i]
                Write-Part ($gap + "${key}:".PadRight(10)) $script:LabelColors[$i]
                [Console]::Out.Write($Facts[$key])
            } elseif ($null -eq $env:NO_COLOR -and -not $env:DOTFILES_NO_COLOR) {
                [Console]::Out.Write($gap)
                foreach ($color in $swatches) {
                    Write-Part ([string]::new([char]0x2588, 2)) $color
                }
            }
        }
        [Console]::Out.WriteLine()
    }
}

function Write-Section {
    param([string]$Title, [string]$Style = 'Yellow')

    $script:FieldIndex = 0
    $width = Get-TerminalWidth
    if ($width) { Write-CliLine @() }

    $parts = @(' ::', 'Marker', " $Title", $Style)
    $length = $width - $Title.Length - 6
    if ($length -gt 2) {
        $rule = [string]::new([char]0x2500, $length)
        $parts += @(" $rule", 'Dim')
    }
    Write-CliLine $parts
}

function Write-Field {
    param([string]$Label, [string]$Value, [switch]$StandardError)

    $width = Get-TerminalWidth -StandardError:$StandardError
    $prefix = '  {0,-13} ' -f "${Label}:"
    $color = $script:LabelColors[$script:FieldIndex % $script:LabelColors.Count]
    $script:FieldIndex++

    if ($width -and $prefix.Length + $Value.Length -ge $width) {
        Write-CliLine @("  ${Label}:", $color) -StandardError:$StandardError
        Write-CliLine @("    $Value", '') -StandardError:$StandardError
    } else {
        Write-CliLine @($prefix, $color, $Value, '') -StandardError:$StandardError
    }
}

function Write-Detail {
    param([string]$Message, [switch]$StandardError)

    foreach ($line in ($Message -split '\r\n|\n|\r')) {
        if ($line.Length) { $line = "    $line" }
        Write-CliLine @($line, '') -StandardError:$StandardError
    }
}

function Write-Step {
    param([string]$Message)

    Write-Part '  >' Accent
    [Console]::Out.WriteLine(" $Message")
}

function Write-Status {
    param([string]$Label, [string]$Result = 'ok', [string]$Style = 'Green', [string]$Prefix = '  *')

    Write-Part $Prefix $Style
    [Console]::Out.Write(" $Label ")

    $space = (Get-TerminalWidth) - $Prefix.Length - $Label.Length - $Result.Length - 7
    if ($space -ge 2) {
        Write-Part (('. ' * [Math]::Floor($space / 2)).PadRight($space)) Dim
    }

    [Console]::Out.Write('[ ')
    Write-Part $Result $Style
    [Console]::Out.WriteLine(' ]')
}

function Write-Summary {
    param([string]$Message)

    Write-Part " :: $Message" Green
    if (-not $script:Menu -and (Get-TerminalWidth)) {
        Write-Part ('  {0}s' -f [Math]::Floor($script:Clock.Elapsed.TotalSeconds)) Dim
    }
    [Console]::Out.WriteLine()
}

function Write-Unchanged {
    param([string]$Message)

    if ($script:Menu) {
        $script:Menu.Status = 'unchanged'
    }

    Write-Part ' :: Unchanged.' Yellow
    [Console]::Out.WriteLine(" $Message")
}

function Write-Caution {
    param([string]$Message)

    Write-CliLine @('  ! warning:', 'Yellow', " $Message", '') -StandardError
}

function Write-Failure {
    param([string]$Message)

    Write-Part '  ! error:' Red -StandardError
    [Console]::Error.WriteLine(" $Message")
}

function Write-Usage {
    param([string]$Synopsis, [string]$Description, [System.Collections.IDictionary]$Options)

    $width = 0
    foreach ($option in $Options.Keys) {
        $width = [Math]::Max($width, $option.Length)
    }

    Write-Part 'Usage:' Marker
    [Console]::Out.WriteLine(" $Synopsis`n`n$Description`n")
    Write-Part 'Options:' Sky
    [Console]::Out.WriteLine()

    $index = 0
    foreach ($option in $Options.Keys) {
        $color = $script:LabelColors[$index % $script:LabelColors.Count]
        Write-Part "  $($option.PadRight($width))" $color
        [Console]::Out.WriteLine("  $($Options[$option])")
        $index++
    }
}

function Assert-PromptTerminal {
    param([string]$Hint)

    if ([Console]::IsInputRedirected -or [Console]::IsErrorRedirected -or -not [Environment]::UserInteractive) {
        throw "Interactive prompts need terminal input and error output. $Hint"
    }
}
