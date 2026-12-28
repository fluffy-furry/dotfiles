# Menu pages, key handling, and the wizard that strings pages together.

function Assert-Menu {
    if ([Console]::IsInputRedirected -or -not (Test-Terminal)) {
        throw 'The menu needs a terminal. Use -Yes to run without it.'
    }
}

# Choices map names to titles. Details map the same names to a short state on the right.
function New-Page {
    param(
        [string]$Name,
        [string]$Title,
        [Collections.IDictionary]$Choices,
        [hashtable]$Details = @{},
        [switch]$Multiple,
        [switch]$Exact
    )

    $items = foreach ($key in $Choices.Keys) {
        @{ Name = $key; Title = $Choices[$key]; Detail = $Details[$key] }
    }

    return @{
        Name = $Name
        Title = $Title
        Items = @($items)
        Multiple = [bool]$Multiple

        # Names and email addresses keep their case.
        Exact = [bool]$Exact
    }
}

function New-Field {
    param([string]$Label, [string]$Value, [switch]$Exact)

    return @{ Label = $Label; Value = $Value; Exact = [bool]$Exact }
}

function Clear-Keys {
    while ([Console]::KeyAvailable) {
        $null = [Console]::ReadKey($true)
    }
}

function Read-Key {
    $key = [Console]::ReadKey($true)

    if ($key.Modifiers -band [ConsoleModifiers]::Control) {
        if ($key.Key -in 'C', 'D') {
            return 'Quit'
        }

        return 'Ignore'
    }

    if ($key.KeyChar -match '^[1-9]$') {
        return [string]$key.KeyChar
    }

    return [string]$key.Key
}

# Wait for a key or a resize. Meanwhile, type out the prompt and blink its cursor.
function Wait-Key {
    param([string]$Prompt)

    $columns = [Console]::WindowWidth
    $rows = [Console]::WindowHeight
    $cursor = [string][char]0x2588
    $typed = 0
    $ticks = 0

    while (-not [Console]::KeyAvailable) {
        if ($columns -ne [Console]::WindowWidth -or $rows -ne [Console]::WindowHeight) {
            return 'Resize'
        }

        if ($Prompt -and $typed -lt $Prompt.Length) {
            $typed = [Math]::Min($Prompt.Length, $typed + 2)
            Show-Prompt (Format-Color Bright ($Prompt.Substring(0, $typed) + $cursor))
        } elseif ($Prompt) {
            $ticks++

            if ($ticks % 20 -eq 0) {
                Show-Prompt (Format-Color Bright $Prompt)
            } elseif ($ticks % 20 -eq 10) {
                Show-Prompt (Format-Color Bright "$Prompt$cursor")
            }
        }

        Start-Sleep -Milliseconds 25
    }

    return Read-Key
}

function Format-Case {
    param([string]$Text, [bool]$Exact)

    if ($Exact) {
        return $Text
    }

    return $Text.ToUpperInvariant()
}

function Format-Item {
    param($Item, [bool]$Selected, [hashtable]$Page, [bool]$Checked, [int]$Width)

    $title = Format-Case $Item.Title $Page.Exact
    $pointer = if ($Selected) { ' > ' } else { '   ' }

    if ($Page.Multiple) {
        $mark = if ($Checked) { '[X] ' } else { '[ ] ' }
        $label = "$pointer$mark$title"
    } elseif ($Selected) {
        $label = "$pointer$title "
    } else {
        $label = "  [$title]"
    }

    if (-not $Item.Detail) {
        return $label
    }

    return (Format-Leader $label $Item.Detail.ToUpperInvariant() ($Width - 1)) + ' '
}

function Show-List {
    param([hashtable]$Page, [hashtable]$State, [string]$Hints)

    $width = [Math]::Min($LineWidth, [Console]::WindowWidth - 4)

    $body = [Collections.Generic.List[string]]::new()
    $focus = 0

    for ($i = 0; $i -lt $Page.Items.Count; $i++) {
        $item = $Page.Items[$i]

        if ($item.Group) {
            $body.Add($item.Group.ToUpperInvariant())
        }

        if ($i -eq $State.Index) {
            $focus = $body.Count
        }

        $body.Add((Format-Item $item ($i -eq $State.Index) $Page ($item.Name -in $State.Checked) $width))
    }

    Show-Screen @{
        Title = $Page.Title
        Note = $Page.Note
        Body = $body
        Focus = $focus
        Hints = $Hints
    }
}

# Checklists show a count. Other lists already mark the selected line.
function Get-ListPrompt {
    param([hashtable]$Page, [hashtable]$State)

    if ($State.Warning) {
        return "> $($State.Warning)"
    }

    if ($Page.Multiple) {
        return "> $($State.Checked.Count) CHECKED"
    }
}

function Get-ListHints {
    param([hashtable]$Page, [string]$Back)

    if ($Page.Hints) {
        return $Page.Hints
    }

    $hints = @(
        if ($Page.Multiple) {
            'SPACE CHECK'
            'A ALL'
        }

        if ($Page.Switch) {
            "S $($Page.Switch.Label)".ToUpperInvariant()
        }

        if ($Page.Next) { "ENTER $($Page.Next)".ToUpperInvariant() } else { 'ENTER NEXT' }
        "ESC $Back"
    )

    return $hints -join '   '
}

# Show a list and return "next", "back", "quit" or "switch".
# State keeps the position and the checkmarks, so they survive going back.
function Read-List {
    param([hashtable]$Page, [hashtable]$State, [string]$Back = 'BACK')

    $count = $Page.Items.Count
    $names = @($Page.Items | ForEach-Object { $_.Name })
    $State.Index = [Math]::Min([int]$State.Index, $count - 1)
    $State.Checked = @($State.Checked | Where-Object { $_ -in $names })
    $State.Warning = $null

    while ($true) {
        Show-List $Page $State (Get-ListHints $Page $Back)
        $key = Wait-Key (Get-ListPrompt $Page $State)
        $State.Warning = $null

        switch -Regex ($key) {
            '^UpArrow$' { $State.Index = ($State.Index + $count - 1) % $count }
            '^(DownArrow|Tab)$' { $State.Index = ($State.Index + 1) % $count }
            '^Home$' { $State.Index = 0 }
            '^End$' { $State.Index = $count - 1 }

            '^[1-9]$' {
                if ([int]$key -le $count) {
                    $State.Index = [int]$key - 1
                }
            }

            '^Spacebar$' {
                $name = $names[$State.Index]

                if ($name -in $State.Checked) {
                    $State.Checked = @($State.Checked | Where-Object { $_ -ne $name })
                } else {
                    $State.Checked += $name
                }
            }

            '^A$' {
                $all = $State.Checked.Count -eq $count
                $State.Checked = @(if (-not $all) { $names })
            }

            '^S$' {
                if ($Page.Switch) {
                    return 'switch'
                }
            }

            '^Enter$' {
                if (-not $Page.Multiple -or $State.Checked.Count) {
                    return 'next'
                }

                $State.Warning = 'NOTHING CHECKED'
            }

            '^Escape$' { return 'back' }
            '^(Q|Quit)$' { return 'quit' }
        }
    }
}

# Let the user type a value. Page.Ask holds a Check for it and the Problem to show if that fails.
function Read-Answer {
    param([hashtable]$Page, [hashtable]$State)

    $text = [string]$State.Text
    $problem = ''
    $cursor = [string][char]0x2588

    while ($true) {
        $columns = [Console]::WindowWidth
        $rows = [Console]::WindowHeight
        $room = [Math]::Max(1, [Math]::Min($LineWidth, $columns - 4) - 3)
        $shown = $text.Substring([Math]::Max(0, $text.Length - $room))

        Show-Screen @{
            Title = $Page.Title
            Body = @($problem.ToUpperInvariant())
            Focus = -1
            Scroll = 0
            Prompt = Format-Color Bright "> $shown$cursor"
            Hints = 'ENTER NEXT   ESC BACK'
        }

        while (-not [Console]::KeyAvailable -and
            $columns -eq [Console]::WindowWidth -and $rows -eq [Console]::WindowHeight) {
            Start-Sleep -Milliseconds 25
        }

        if (-not [Console]::KeyAvailable) {
            continue
        }

        $key = [Console]::ReadKey($true)

        # AltGr arrives as Control and Alt together, and types an @ on many keyboards.
        $control = $key.Modifiers -band [ConsoleModifiers]::Control -and
            -not ($key.Modifiers -band [ConsoleModifiers]::Alt)

        if ($control) {
            if ($key.Key -in 'C', 'D') {
                return 'quit'
            }
        } elseif ($key.Key -eq 'Escape') {
            return 'back'
        } elseif ($key.Key -eq 'Backspace') {
            $text = $text.Substring(0, [Math]::Max(0, $text.Length - 1))
            $problem = ''
        } elseif ($key.Key -eq 'Enter') {
            $text = $text.Trim()

            if (& $Page.Ask.Check $text) {
                $State.Text = $text

                return 'next'
            }

            $problem = $Page.Ask.Problem
        } elseif (-not [char]::IsControl($key.KeyChar)) {
            $text += $key.KeyChar
            $problem = ''
        }
    }
}

# Turn fields into dotted lines. Repeated labels are left out, and long values wrap.
function Format-Fields {
    param([object[]]$Fields, [int]$Width)

    $labelWidth = 14
    $valueWidth = [Math]::Max(1, $Width - $labelWidth - 3)
    $previous = $null

    foreach ($field in $Fields) {
        $label = ''.PadRight($labelWidth)

        if ($field.Label -ne $previous) {
            $label = "$($field.Label.ToUpperInvariant()) ".PadRight($labelWidth, '.')
        }

        $previous = $field.Label
        $value = Format-Case (Format-Home $field.Value) $field.Exact

        while ($value.Length -gt $valueWidth) {
            # Break after a folder or a space if there is one.
            $length = $value.LastIndexOfAny('\/ '.ToCharArray(), $valueWidth - 1) + 1

            if ($length -lt 1) {
                $length = $valueWidth
            }

            "  $label $($value.Substring(0, $length))"

            $value = $value.Substring($length)
            $label = ''.PadRight($labelWidth)
        }

        "  $label $value"
    }
}

# List what will change, then ask. Removals start on Cancel.
function Read-Confirmation {
    param([string]$Title, [object[]]$Fields, [string]$Accept, [bool]$Accepted, [string]$Back = 'BACK')

    $page = @{
        Title = $Title
        Focus = -1
        Scroll = 0
        Hints = "LEFT/RIGHT PICK   ENTER CONFIRM   ESC $Back"
    }

    # Keys typed ahead on an earlier page must not approve this one.
    Clear-Keys

    while ($true) {
        $page.Body = @(Format-Fields $Fields ([Math]::Min($LineWidth, [Console]::WindowWidth - 4)))
        $page.Prompt = Format-Buttons $Accept $Accepted
        Show-Screen $page

        switch -Regex (Wait-Key) {
            '^LeftArrow$' { $Accepted = $true }
            '^RightArrow$' { $Accepted = $false }
            '^Tab$' { $Accepted = -not $Accepted }
            '^UpArrow$' { $page.Scroll-- }
            '^DownArrow$' { $page.Scroll++ }

            '^Enter$' {
                if ($Accepted) {
                    return 'apply'
                }

                return 'cancel'
            }

            '^Escape$' { return 'back' }
            '^(Q|Quit)$' { return 'quit' }
        }
    }
}

function Format-Buttons {
    param([string]$Accept, [bool]$Accepted)

    $accept = $Accept.ToUpperInvariant()

    if ($Accepted) {
        return (Format-Color Selected " > $accept ") + (Format-Color Bright '  [CANCEL]')
    }

    return (Format-Color Bright "  [$accept] ") + (Format-Color Selected ' > CANCEL ')
}

# Ask for everything, then return "install", "remove", or nothing when the user backed out.
#
# Plan keys:
#   Title          shown on the first and last page
#   Update         label for changing an existing setup
#   Remove         label for removing it
#   CanRemove      offer removal first
#   Pages          functions that take the answers and return a page, or nothing to skip it
#   Review         function that takes the answers and returns the fields to confirm
#   Accept         label of the button on the last page, "Install" by default
#   Direct         install right after the last page, without Review
#   RemovePages    Pages and Review for removal
#   RemoveReview
#   Mode           "menu" shows every page, "review" only the last one, and "yes" none
#   Operation      "install" or "remove"
#   Answers        filled in from the pages
function Invoke-Wizard {
    param([hashtable]$Plan)

    if ($Plan.Mode -eq 'yes') {
        return $Plan.Operation
    }

    Assert-Menu
    Open-Screen

    $states = @{}
    $step = 0
    $direction = 1
    $action = 'back'
    $askOperation = $Plan.Mode -eq 'menu' -and $Plan.CanRemove -and $Plan.Operation -eq 'install'

    while ($step -ge 0) {
        $pages = @(Get-WizardPages $Plan $askOperation | Where-Object { $_ })

        if ($step -eq $pages.Count) {
            if ($Plan.Direct -and $Plan.Mode -eq 'menu' -and $Plan.Operation -eq 'install') {
                $action = 'apply'
                break
            }

            $action = Read-WizardReview $Plan

            if ($action -ne 'back' -or $Plan.Mode -eq 'review') {
                break
            }

            $step--
            $direction = -1

            continue
        }

        $page = & $pages[$step] $Plan.Answers

        if (-not $page) {
            $step += $direction

            continue
        }

        # Install and remove pages can share a name but keep separate checkmarks.
        $key = "$($Plan.Operation)/$($page.Name)"

        if ($page.Name -eq 'Operation') {
            $key = $page.Name
        }

        if (-not $states[$key]) {
            $states[$key] = @{ Index = [int]$page.Index; Checked = @($page.Checked | Where-Object { $_ }) }
        }

        $state = $states[$key]
        $action = Read-List $page $state

        if ($action -eq 'next' -and $page.Ask -and $page.Items[$state.Index].Name -eq '*ask') {
            $action = Read-Answer $page $state

            # Escape returns to the list instead of the page before it.
            if ($action -eq 'back') {
                continue
            }
        }

        switch ($action) {
            'switch' {
                & $page.Switch.Action $Plan.Answers
            }

            'next' {
                Save-WizardAnswer $Plan $page $state
                $step++
                $direction = 1
            }

            'back' {
                $step--
                $direction = -1
            }
        }

        if ($action -eq 'quit') {
            break
        }
    }

    if ($action -eq 'apply') {
        Close-Screen

        return $Plan.Operation
    }

    if ($Menu) {
        $Menu.Result = $action
    } else {
        Close-Screen
    }
}

function Get-WizardPages {
    param([hashtable]$Plan, [bool]$AskOperation)

    if ($Plan.Mode -eq 'review') {
        return
    }

    if ($AskOperation) {
        {
            New-Page Operation $Plan.Title ([ordered]@{
                install = $Plan.Update
                remove = $Plan.Remove
            })
        }
    }

    if ($Plan.Operation -eq 'remove') {
        $Plan.RemovePages
    } else {
        $Plan.Pages
    }
}

function Save-WizardAnswer {
    param([hashtable]$Plan, [hashtable]$Page, [hashtable]$State)

    $selected = $Page.Items[$State.Index].Name

    if ($Page.Name -eq 'Operation') {
        $Plan.Operation = $selected
    } elseif ($Page.Multiple) {
        # Keep the order of the list, whatever order the boxes were checked in.
        $Plan.Answers[$Page.Name] = @($Page.Items | ForEach-Object { $_.Name } | Where-Object { $_ -in $State.Checked })
    } elseif ($Page.Ask -and $selected -eq '*ask') {
        $Plan.Answers[$Page.Name] = $State.Text
    } else {
        $Plan.Answers[$Page.Name] = $selected
    }
}

function Read-WizardReview {
    param([hashtable]$Plan)

    $back = if ($Plan.Mode -eq 'review') { 'CANCEL' } else { 'BACK' }

    if ($Plan.Operation -eq 'remove') {
        $fields = @(& $Plan.RemoveReview $Plan.Answers)

        return Read-Confirmation $Plan.Remove $fields 'Remove' $false $back
    }

    $fields = @(& $Plan.Review $Plan.Answers)

    $accept = if ($Plan.Accept) { $Plan.Accept } else { 'Install' }

    return Read-Confirmation $Plan.Title $fields $accept $true $back
}
