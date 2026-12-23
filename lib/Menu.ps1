function New-MenuPage {
    param(
        [string]$Name,
        [string]$Title,
        [Collections.IDictionary]$Choices,
        [switch]$Multiple
    )

    $items = foreach ($key in $Choices.Keys) {
        @{ Name = $key; Title = $Choices[$key] }
    }

    return @{
        Name = $Name
        Title = $Title
        Items = @($items)
        Multiple = $Multiple.IsPresent
        Checked = @{}
        Index = 0
    }
}

function Read-MenuKey {
    $key = [Console]::ReadKey($true)
    if ($key.KeyChar -eq [char]3 -or (($key.Modifiers -band [ConsoleModifiers]::Control) -and $key.Key -eq 'C')) {
        if ($script:Menu) { $script:Menu.Status = 'interrupted' }
        exit 130
    }
    if (($key.Modifiers -band [ConsoleModifiers]::Control) -and $key.Key -in 'D', 'Z') {
        return 'Quit'
    }
    if ($key.Modifiers -band ([ConsoleModifiers]::Control -bor [ConsoleModifiers]::Alt)) { return 'Ignore' }
    if ($key.KeyChar -match '^[1-9]$') { return [string]$key.KeyChar }
    return $key.Key.ToString()
}

function Update-MenuSelection {
    param([hashtable]$Page, [string]$Key)

    if ($Page.Name -eq 'Confirm') {
        if ($Key -in 'Escape', 'Q', 'Quit') { return $(if ($Key -eq 'Escape') { 'back' } else { 'quit' }) }
        if ($Page.More) {
            if ($Page.More -gt 0 -and $Key -eq 'Enter') {
                $Page.Start = $Page.More
                Clear-MenuKeys
            }
            return
        }
        # Only a complete shortcut can select the second choice, never a letter in a sentence.
        if ($Key -in 'UpArrow', 'DownArrow', 'Home', 'End') {
            $Page.Answer = ''
        } elseif ($Key -ne 'Enter') {
            $Page.Answer += $Key
            $Page.Index = [int]($Page.Answer -in 'Y', 'YES', '2')
            if ($Page.Answer -notin 'Y', 'YE', 'YES', '1', '2') { $Page.Answer = 'invalid' }
            return
        }
    }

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
        'R'         { if ($Page.Name -eq 'Home') { return 'refresh' } }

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
    if ($Page.Name -eq 'Confirm') {
        Add-ReviewPanel $Page $rows $Width $Height
        if ($Page.More) { return ,$rows }
    }
    $labelWidth = ($items.Title | Measure-Object -Property Length -Maximum).Maximum + 3

    # Keep the focused choice on screen even when the window is too short for the whole list.
    $showCount = $Page.Multiple -and ($Height -ge 3 -or ($Page.Warning -and $Height -eq 2))
    $showHelp = $Height -gt 1 + [int]$showCount
    $footer = [int]$showHelp + [int]$showCount
    $spare = $Height - $rows.Count - $items.Count - $footer
    $groups = $isLauncher -and $spare -ge 8
    $separator = $spare -ge 2

    if (-not $isLauncher -and $spare -ge 1) {
        if ($spare -ge 4) { $rows.Add(@()) }
        $rows.Add(@(' :: ', 'Marker', $Page.Title, 'Yellow'))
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
        if ($item.Name -eq 'remove') { $color = $prefixColor = 'Red' }
        $result = ''
        if ($item.Result) {
            $result = "[ $($item.Result.Text) ]"
            if ($left -lt $labelWidth + $result.Length + 10) { $result = "[ $($item.Result.Text.Split(' ')[0]) ]" }
        }
        $room = $left - $result.Length - [int][bool]$result
        if ($title.Length -gt $room -and $room -ge 5) { $title = $title.Substring(0, $room - 3) + '...' }
        $row = @($pointer, 'Yellow', $prefix, $prefixColor, $title, $color)
        $detail = $item.Detail
        if ($detail -and $room -lt $labelWidth + $detail.Length) { $detail = $detail.Split(',')[0] }
        $used = $title.Length
        if ($detail -and $room -ge $labelWidth + $detail.Length) {
            $style = if ($isLauncher) { $item.Style } else { '' }
            $padding = ' ' * ($labelWidth - $title.Length)
            $row += @("$padding$detail", $style)
            $used = $labelWidth + $detail.Length
        }
        if ($result) {
            $gap = $left - $used - $result.Length
            if ($gap -gt 0) {
                $row += @((' .' * [Math]::Floor($gap / 2)).PadRight($gap), 'Dim', $result, $item.Result.Style)
            }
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
            $help = if ($Width -ge 35) { 'Enter Open   R Refresh   Esc Quit' } else { 'Enter  R Refresh  Esc' }
        } elseif ($Page.BackLabel) {
            $help = "Enter Select   Esc $($Page.BackLabel)"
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

    # Console.ReadKey can otherwise wait forever after PowerShell handles Ctrl+C.
    $control = [Console]::TreatControlCAsInput
    $previous = @()
    try {
        [Console]::TreatControlCAsInput = $true
        if ($Page.Name -eq 'Confirm') { Clear-MenuKeys }
        while ($true) {
            $columns = [Console]::WindowWidth
            $lines = [Console]::WindowHeight
            $width = [Math]::Max(1, [Math]::Min(72, $columns) - 1)
            $height = [Math]::Max(1, $lines - 1)
            $rows = Get-MenuFrame -Page $Page -Width $width -Height $height
            $previous = Write-MenuFrame -Previous $previous -Rows $rows -Width $width
            $key = Read-MenuKey
            if ($Page.Name -eq 'Confirm' -and $key -notin 'Escape', 'Q', 'Quit' -and
                ($columns -ne [Console]::WindowWidth -or $lines -ne [Console]::WindowHeight)) {
                $Page.Size = ''
                Clear-MenuKeys
                continue
            }
            $action = Update-MenuSelection $Page $key
            if ($action) {
                if ($Page.Name -eq 'Confirm' -and $action -eq 'next' -and $Page.Index -eq 1) {
                    while ([Console]::KeyAvailable) { $null = Read-MenuKey }
                }
                return $action
            }
        }
    } finally {
        [Console]::TreatControlCAsInput = $control
        if ($previous.Count) { Write-MenuFrame -Previous $previous }
    }
}

function New-SetupPicker {
    param(
        [string]$Title, [object[]]$InstallPages, [object[]]$RemovePages,
        [switch]$CanRemove, [switch]$Remove, [string]$InstallTitle = 'Install or configure',
        [string]$RemoveTitle = "Remove $Title setup"
    )

    Assert-PromptTerminal 'Use -Status or pass explicit options and -Yes.'
    $state = if ($script:Menu) { $script:Menu } else { @{} }
    $state.Title = $Title
    $state.Step = 0
    $state.Answers = @{}
    $state.InstallPages = $InstallPages
    $state.RemovePages = $RemovePages
    $state.Removing = $Remove.IsPresent
    if ($CanRemove -and -not $Remove) {
        $state.ActionPage = New-MenuPage Action $Title ([ordered]@{
            install = $InstallTitle
            remove = $RemoveTitle
        })
    }
    return $state
}

function Read-SetupMenu {
    param([hashtable]$State)

    $State.Status = 'ok'
    while ($true) {
        $pages = @(
            if ($State.ActionPage) { $State.ActionPage }
            if ($State.Removing) { $State.RemovePages } else { $State.InstallPages }
        )
        $page = $pages[$State.Step]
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
        if ($page.Name -eq 'Action') {
            $removing = $State.Answers.Action -eq 'remove'
            if ($State.Removing -ne $removing) {
                $State.Answers.Clear()
                foreach ($step in ($State.InstallPages + $State.RemovePages)) {
                    if (-not $step) { continue }
                    $step.Index = 0
                    $step.Checked.Clear()
                    $step.Warning = $null
                }
            }
            $State.Removing = $removing
            if ($State.Removing -and -not $State.RemovePages.Count) { return $true }
        } elseif ($State.Step -eq $pages.Count - 1) {
            return $true
        }
        $State.Step++
    }
}

function Start-Review {
    $script:FieldIndex = 0
    $script:ReviewRows = [Collections.Generic.List[object]]::new()
}

function Clear-MenuKeys {
    # Wait for the end of a pasted or auto-repeated sequence, before displaying choices.
    do {
        while ([Console]::KeyAvailable) { $null = Read-MenuKey }
        Start-Sleep -Milliseconds 70
    } while ([Console]::KeyAvailable)
}

function Add-ReviewPanel {
    param($Page, $Rows, [int]$Width, [int]$Height)

    if ($Page.Size -ne "$Width/$Height") {
        $Page.Size = "$Width/$Height"
        $Page.Start = $Page.Index = 0
        $Page.Answer = ''
    }
    if ($Width -lt 20 -or $Height -lt 6) {
        $Page.More = -1
        $Rows.Add(@(' Resize to review', 'Yellow'))
        if ($Height -gt 1) { $Rows.Add(@(" Esc $($Page.BackLabel)", 'Info')) }
        return
    }

    $lines = [Collections.Generic.List[object]]::new()
    foreach ($parts in $Page.Review) {
        $line = @()
        $space = $Width
        for ($i = 0; $i -lt $parts.Count; $i += 2) {
            $text = [string]$parts[$i]
            while ($text.Length -gt $space) {
                $lines.Add($line + @($text.Substring(0, $space), $parts[$i + 1]))
                $text = $text.Substring($space)
                $line = @('    ', '')
                $space = $Width - 4
            }
            $line += @($text, $parts[$i + 1])
            $space -= $text.Length
        }
        $lines.Add($line)
    }

    $Rows.Add(@(' :: ', 'Marker', $Page.Heading, 'Yellow'))
    $end = $lines.Count
    $Page.More = 0
    if ($end - $Page.Start + 5 -gt $Height) {
        $end = [Math]::Min($end - 1, $Page.Start + $Height - 2)
        $Page.More = $end
    }
    for ($i = $Page.Start; $i -lt $end; $i++) { $Rows.Add($lines[$i]) }
    if ($Page.More) { $Rows.Add(@(" Enter More  Esc $($Page.BackLabel)", 'Info')) }
}

function Confirm-SettingsChange {
    param([string]$Title, [switch]$Remove, [switch]$Yes, [hashtable]$Navigation)

    $review = $script:ReviewRows
    $script:ReviewRows = $null
    if ($Remove) { $Title = "Remove $Title" }
    if ($Yes -and -not $script:Menu) {
        Write-CliLine @(' :: ', 'Marker', $Title, 'Yellow') -StandardError
        foreach ($row in $review) { Write-CliLine $row -StandardError }
        return $true
    }
    Assert-PromptTerminal 'Use -Yes to apply without prompting.'
    $page = if ($Remove) {
        New-MenuPage Confirm 'Remove these items?' ([ordered]@{ cancel = 'Cancel'; remove = 'Remove' })
    } else {
        New-MenuPage Confirm 'Apply these changes?' ([ordered]@{ cancel = 'Cancel'; apply = 'Apply changes' })
    }
    $page.Review = $review
    $page.Heading = "$Title / Review"
    $page.BackLabel = if ($Navigation) { 'Back' } else { 'Cancel' }
    $action = Read-MenuPage $page
    if ($action -eq 'next' -and $page.Index -eq 1) {
        if ($script:Menu) { $script:Menu.Timer.Restart() } else { $script:Clock.Restart() }
        return $true
    }
    if ($Navigation -and $action -ne 'next') {
        $Navigation.Status = if ($action -eq 'back') { 'edit' } else { 'quit' }
        return $false
    }
    if ($Navigation) { $Navigation.Status = 'cancelled' }
    Write-Part ' :: Cancelled.' Yellow -StandardError
    [Console]::Error.WriteLine(' No settings changed.')
    return $false
}
