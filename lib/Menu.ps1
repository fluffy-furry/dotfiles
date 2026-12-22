function New-MenuPage {
    param(
        [string]$Name,
        [string]$Title,
        [Collections.IDictionary]$Choices,
        [string]$Hint,
        [switch]$Multiple
    )

    $items = foreach ($key in $Choices.Keys) {
        @{ Name = $key; Title = $Choices[$key] }
    }

    return @{
        Name = $Name
        Title = $Title
        Items = @($items)
        Hint = $Hint
        Multiple = $Multiple.IsPresent
        Checked = @{}
        Index = 0
    }
}

function Read-MenuKey {
    $key = [Console]::ReadKey($true)
    if (($key.Modifiers -band [ConsoleModifiers]::Control) -and $key.Key -in 'D', 'Z') {
        return 'Quit'
    }
    if ($key.KeyChar -match '^[1-9]$') { return [string]$key.KeyChar }
    return $key.Key.ToString()
}

function Update-MenuSelection {
    param([hashtable]$Page, [string]$Key)

    $count = $Page.Items.Count
    $Page.Warning = $null
    switch ($Key) {
        'UpArrow'   { $Page.Index = ($Page.Index + $count - 1) % $count }
        'DownArrow' { $Page.Index = ($Page.Index + 1) % $count }
        'Home'      { $Page.Index = 0 }
        'End'       { $Page.Index = $count - 1 }
        'Escape'    { return 'back' }
        'Q'         { return 'quit' }
        'Quit'      { return 'quit' }
        'Y'         { if ($Page.Name -eq 'Confirm') { $Page.Index = 1 } }
        'N'         { if ($Page.Name -eq 'Confirm') { $Page.Index = 0 } }

        'Spacebar' {
            if ($Page.Multiple) {
                $id = $Page.Items[$Page.Index].Name
                if ($Page.Checked.ContainsKey($id)) {
                    $Page.Checked.Remove($id)
                } else {
                    $Page.Checked[$id] = $true
                }
            }
        }

        'A' {
            if ($Page.Multiple) {
                if ($Page.Checked.Count -eq $count) {
                    $Page.Checked.Clear()
                } else {
                    foreach ($item in $Page.Items) { $Page.Checked[$item.Name] = $true }
                }
            }
        }

        'Enter' {
            if ($Page.Multiple -and -not $Page.Checked.Count) {
                $Page.Warning = 'Select at least one item.'
            } else {
                return 'next'
            }
        }

        default {
            if ($Key -match '^[1-9]$' -and [int]$Key -le $count) {
                $Page.Index = [int]$Key - 1
            }
        }
    }
}

function Get-MenuFrame {
    param([hashtable]$Page, [int]$Width, [int]$Height)

    $rows = [Collections.Generic.List[object]]::new()
    $items = $Page.Items
    $isLauncher = $Page.Name -eq 'Home'
    $labelWidth = ($items.Title | Measure-Object -Property Length -Maximum).Maximum + 4

    # Keep the focused choice on screen even when the window is too short for the whole list.
    $showCount = $Page.Multiple -and ($Height -ge 3 -or ($Page.Warning -and $Height -eq 2))
    $showHelp = $Height -gt 1 + [int]$showCount
    $footer = [int]$showHelp + [int]$showCount
    $spare = $Height - $items.Count - $footer
    $groups = $isLauncher -and $spare -ge 8
    $separator = $spare -ge 2

    if (-not $isLauncher -and $spare -ge 1) {
        if ($spare -ge 5) { $rows.Add(@()) }
        $rows.Add(@(' :: ', 'Marker', $Page.Title, 'Yellow'))
        if ($Page.Hint -and $spare -ge 4 -and $Width -ge $Page.Hint.Length + 4) {
            $rows.Add(@("    $($Page.Hint)", ''))
        }
        if ($spare -ge 3) { $rows.Add(@()) }
    }

    $visible = $Height - $rows.Count - $footer - [int]$separator
    $start = [Math]::Max(0, $Page.Index - $visible + 1)
    $end = [Math]::Min($items.Count, $start + $visible)

    for ($i = $start; $i -lt $end; $i++) {
        $item = $items[$i]
        if ($groups -and $item.Group) {
            $rows.Add(@())
            $rule = [string]::new([char]0x2500, [Math]::Max(0, $Width - $item.Group.Length - 5))
            $rows.Add(@(' :: ', 'Marker', $item.Group, $item.Color, " $rule", 'Dim'))
        }

        $pointer = if ($i -eq $Page.Index) { '> ' } else { '  ' }
        $color = $script:LabelColors[$i % $script:LabelColors.Count]
        $prefix = "$($i + 1))  "
        $prefixColor = $color
        if ($Page.Multiple) {
            $checked = $Page.Checked.ContainsKey($item.Name)
            $prefix = if ($checked) { '[x]  ' } else { '[ ]  ' }
            $prefixColor = if ($checked) { 'Green' } else { 'Dim' }
        } elseif ($item.Name -eq 'quit') {
            if ($groups) { $rows.Add(@()) }
            $prefix = 'q)  '
            $color = $prefixColor = 'Red'
        }

        $left = $Width - $pointer.Length - $prefix.Length
        $title = $item.Title
        if ($title.Length -gt $left) {
            $title = $title -replace ' Nerd Font( Mono)?$', ''
        }
        $row = @($pointer, 'Yellow', $prefix, $prefixColor, $title, $color)
        if ($item.Result) {
            $result = "[ $($item.Result.Text) ]"
            $gap = $left - $item.Title.Length - $result.Length
            if ($gap -gt 0) {
                $row += @((' .' * [Math]::Floor($gap / 2)).PadRight($gap), 'Dim', $result, $item.Result.Style)
            }
        } elseif ($item.Detail -and $left -ge $labelWidth + $item.Detail.Length) {
            $padding = ' ' * ($labelWidth - $item.Title.Length)
            $row += @("$padding$($item.Detail)", '')
        }
        $rows.Add($row)
    }

    if ($separator) { $rows.Add(@()) }
    if ($showCount) {
        if ($Page.Warning) {
            $rows.Add(@("  $($Page.Warning)", 'Yellow'))
        } else {
            $rows.Add(@("  $($Page.Checked.Count) of $($items.Count) selected", 'Teal'))
        }
    }

    if ($showHelp) {
        if ($Page.Multiple) {
            $help = 'Space Toggle   A All/none   Enter Next   Esc Back'
            if ($Width -lt $help.Length + 2) { $help = 'Space  Enter Next  Esc Back' }
            if ($Width -lt $help.Length + 2) { $help = 'Space  Enter  Esc' }
        } elseif ($isLauncher) {
            $help = 'Enter Open   Esc Quit'
        } else {
            $help = 'Enter Select   Esc Back'
        }
        if ($Width -ge $help.Length + 17) { $help = "Up/Down Move   $help" }
        $rows.Add(@("  $help", 'Info'))
    }
    return ,$rows
}

function Write-MenuFrame {
    param([int[]]$Previous, $Rows, [int]$Width)

    $interactive = -not [Console]::IsErrorRedirected -and $env:TERM -ne 'dumb'
    $vt = $interactive -and $Host.UI.SupportsVirtualTerminal
    $stream = if ($vt) { [IO.StringWriter]::new() } else { [Console]::Error }

    if ($Previous.Count -and $interactive) {
        # Terminal reflows long lines when it gets narrower between keystrokes.
        $columns = [Math]::Max(1, [Console]::WindowWidth)
        $count = 0
        foreach ($length in $Previous) {
            $count += [Math]::Max(1, [int][Math]::Ceiling($length / $columns))
        }
        $count = [Math]::Min($count, [Math]::Max(1, [Console]::WindowHeight - 1))

        if ($vt) {
            $esc = [char]27
            $stream.Write("`r$esc[${count}A$esc[J")
        } elseif ($env:OS -eq 'Windows_NT' -and -not [Console]::IsOutputRedirected) {
            $top = [Math]::Max(0, [Console]::CursorTop - $count)
            $blank = ' ' * ($columns - 1)
            for ($i = 0; $i -lt $count; $i++) {
                [Console]::SetCursorPosition(0, $top + $i)
                $stream.Write($blank)
            }
            [Console]::SetCursorPosition(0, $top)
        }
    }

    $lengths = [Collections.Generic.List[int]]::new()
    foreach ($row in $Rows) {
        Write-CliLine -Parts $row -StandardError -Width $Width -Stream $stream -Lengths $lengths
    }

    # Flush once so the user never sees a blank frame between arrow presses.
    if ($vt) {
        [Console]::Error.Write($stream.ToString())
        $stream.Dispose()
    }
    if ($Rows) { return ,$lengths.ToArray() }
}

function Read-MenuPage {
    param([hashtable]$Page)

    $previous = @()
    while ($true) {
        $width = [Math]::Min(72, [Console]::WindowWidth) - 1
        $height = [Console]::WindowHeight - 1
        if ($width -lt 1) { $width = 71 }
        if ($height -lt 1) { $height = 24 }

        $rows = Get-MenuFrame -Page $Page -Width $width -Height $height
        $previous = Write-MenuFrame -Previous $previous -Rows $rows -Width $width
        $action = Update-MenuSelection $Page (Read-MenuKey)
        if ($action) {
            Write-MenuFrame -Previous $previous
            return $action
        }
    }
}

function Read-SetupMenu {
    param([hashtable]$State)

    $State.Status = 'ok'
    if (-not $State.Answers) { $State.Answers = @{} }
    $State.Step = [int]$State.Step

    while ($true) {
        $page = $State.Pages[$State.Step]
        if ($page.Refresh) { & $page.Refresh $page $State.Answers }
        $action = Read-MenuPage $page

        if ($action -eq 'back' -and $State.Step -gt 0) {
            $State.Step--
            continue
        }
        if ($action -ne 'next') {
            $State.Status = $action
            return $false
        }

        if ($page.Multiple) {
            $State.Answers[$page.Name] = @(foreach ($item in $page.Items) {
                if ($page.Checked.ContainsKey($item.Name)) { $item.Name }
            })
        } else {
            $State.Answers[$page.Name] = $page.Items[$page.Index].Name
        }

        if ($State.Step -eq $State.Pages.Count - 1 -or $State.Answers[$page.Name] -eq 'restore') {
            # A restore can bypass pages that were answered before going back.
            for ($i = $State.Step + 1; $i -lt $State.Pages.Count; $i++) {
                $State.Answers.Remove($State.Pages[$i].Name)
            }
            $script:ReviewLines = [Collections.Generic.List[int]]::new()
            Write-Section "$($State.Title) / Review"
            return $true
        }
        $State.Step++
    }
}

function Confirm-SettingsChange {
    param([switch]$Yes, [hashtable]$Navigation = $script:Menu)

    $review = $script:ReviewLines
    $script:ReviewLines = $null
    if ($Yes -and -not $script:Menu) { return $true }
    Assert-PromptTerminal 'Use -Yes to apply without prompting.'

    # Keys queued on a setup page must never approve the review.
    while ([Console]::KeyAvailable) {
        [void][Console]::ReadKey($true)
    }

    $page = New-MenuPage -Name Confirm -Title 'Apply these changes?' -Choices ([ordered]@{
        cancel = 'Cancel'
        apply = 'Apply changes'
    })
    $action = Read-MenuPage $page
    if ($action -eq 'next' -and $page.Items[$page.Index].Name -eq 'apply') {
        if ($script:Menu) { $script:Menu.Timer.Restart() } else { $script:Clock.Restart() }
        return $true
    }

    if ($review) { Write-MenuFrame -Previous $review }
    if ($Navigation -and $action -ne 'next') {
        $Navigation.Status = if ($action -eq 'back') { 'edit' } else { 'quit' }
        return $false
    }

    if ($Navigation) { $Navigation.Status = 'cancelled' }
    Write-Part ' :: Cancelled.' Yellow -StandardError
    [Console]::Error.WriteLine(' No settings changed.')
    return $false
}
