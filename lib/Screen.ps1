# The full-screen terminal page that every menu is drawn on.

# The launcher shares its screen with the scripts it runs, so it never opens twice.
$script:Screen = if ($Menu) { $Menu.Screen } else { @{ Open = $false } }

# Pages are padded to this many lines, so the layout keeps its place between them.
$script:MinimumBody = 9

function Open-Screen {
    if ($Screen.Open) {
        return
    }

    $Screen.Open = $true
    $Screen.ControlC = [Console]::TreatControlCAsInput

    # Read Ctrl+C as a key, so the screen is always closed properly.
    [Console]::TreatControlCAsInput = $true

    # The alternate screen keeps menus out of the scrollback.
    [Console]::Out.Write("$Escape[?1049h$Escape[?25l")
}

function Close-Screen {
    if (-not $Screen.Open) {
        return
    }

    $Screen.Open = $false
    [Console]::TreatControlCAsInput = $Screen.ControlC
    [Console]::Out.Write("$Escape[?25h$Escape[?1049l")

    # Output of a script picked from the menu starts on a clean screen.
    if ($Menu) {
        [Console]::Out.Write("$Escape[H$Escape[2J")
    }
}

function Get-ScreenHeader {
    return @(
        'DOTFILES UNIFIED OPERATING SYSTEM'
        "COPYRIGHT 1977-$([DateTime]::Now.Year) FLUFFY INDUSTRIES"
        "-$([Environment]::MachineName.ToUpperInvariant())-"
    )
}

# Find out how much fits. A short window loses the header first, then the body scrolls.
function Get-ScreenLayout {
    param([int]$BodyCount, [bool]$HasTitle)

    $rows = [Console]::WindowHeight
    $columns = [Console]::WindowWidth
    $width = [Math]::Min($LineWidth, $columns - 4)

    $titleRows = 2 * [int]$HasTitle
    $minimum = $MinimumBody + 2 - $titleRows

    # A blank line, the prompt, another blank line and the hints.
    $fixedRows = $titleRows + 4
    $showHeader = $rows -ge $BodyCount + $fixedRows + 4

    if ($showHeader) {
        $fixedRows += 4
    }

    $view = [Math]::Min([Math]::Max($BodyCount, $minimum), $rows - $fixedRows)

    return @{
        Rows = $rows
        Columns = $columns
        Width = $width
        View = $view
        ShowHeader = $showHeader
        Top = [Math]::Max(0, [Math]::Floor(($rows - $view - $fixedRows) / 2))
        Left = [Math]::Max(0, [Math]::Floor(($columns - $width) / 2))
        Usable = $view -ge 1 -and $width -ge 24
    }
}

# Choose the first visible line. Pages with a selection follow it, the others scroll freely.
function Get-ScreenOffset {
    param([hashtable]$Page, [int]$BodyCount, [int]$View)

    $last = [Math]::Max(0, $BodyCount - $View)

    if ($Page.Focus -ge 0) {
        return [Math]::Min($last, [Math]::Max(0, $Page.Focus - $View + 1))
    }

    $Page.Scroll = [Math]::Max(0, [Math]::Min($last, $Page.Scroll))

    return $Page.Scroll
}

# Repaint from the top left corner. The background is left to the terminal theme.
# Page keys: Title, Note, Body, Focus, Scroll, Prompt and Hints.
function Show-Screen {
    param([hashtable]$Page)

    $body = @($Page.Body)
    $layout = Get-ScreenLayout $body.Count ([bool]$Page.Title)
    $Screen.Layout = $layout

    if (-not $layout.Usable) {
        [Console]::Out.Write("$Escape[H$Escape[JMAKE THE WINDOW BIGGER.")

        return
    }

    $lines = [Collections.Generic.List[string]]::new()

    for ($i = 0; $i -lt $layout.Top; $i++) {
        $lines.Add('')
    }

    if ($layout.ShowHeader) {
        foreach ($text in Get-ScreenHeader) {
            $lines.Add((Format-ScreenLine $text Normal))
        }

        $lines.Add('')
    }

    if ($Page.Title) {
        $title = $Page.Title.ToUpperInvariant()
        $note = ([string]$Page.Note).ToUpperInvariant()
        $gap = [Math]::Max(2, $layout.Width - $title.Length - $note.Length)

        $lines.Add((Format-ScreenLine ($title + ' ' * $gap + $note) Bright))
        $lines.Add('')
    }

    $offset = Get-ScreenOffset $Page $body.Count $layout.View

    for ($i = 0; $i -lt $layout.View; $i++) {
        $index = $offset + $i

        if ($index -ge $body.Count) {
            $lines.Add('')
        } elseif ($index -eq $Page.Focus) {
            $lines.Add((Format-ScreenLine $body[$index].PadRight($layout.Width) Selected))
        } else {
            $lines.Add((Format-ScreenLine $body[$index] Bright))
        }
    }

    $hints = $Page.Hints

    if ($Page.Focus -lt 0 -and $body.Count -gt $layout.View) {
        $hints = "UP/DOWN SCROLL   $hints"
    }

    $lines.Add('')
    $Screen.PromptRow = $lines.Count + 1
    $lines.Add('')
    $lines.Add('')
    $lines.Add((Format-ScreenLine $hints Normal))

    $frame = "$Escape[H" + ($lines -join "$Escape[K`r`n") + "$Escape[K$Escape[J"
    [Console]::Out.Write($frame)

    Show-Prompt $Page.Prompt
}

# Cut one line to the page width and indent it.
function Format-ScreenLine {
    param([string]$Text, [string]$Color)

    if ($Text.Length -gt $Screen.Layout.Width) {
        $Text = $Text.Substring(0, $Screen.Layout.Width)
    }

    return ' ' * $Screen.Layout.Left + (Format-Color $Color $Text)
}

# Replace the prompt line without repainting anything else.
function Show-Prompt {
    param([string]$Text)

    if (-not $Screen.Layout.Usable) {
        return
    }

    $column = $Screen.Layout.Left + 1

    [Console]::Out.Write("$Escape[$($Screen.PromptRow);${column}H$Text$Escape[K")
}
