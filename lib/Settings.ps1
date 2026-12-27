# Edits to Windows Terminal and VS Code settings. Each changed field remembers its old value,
# so removal can put it back and still leave later edits alone.

# The Store version, the preview, and the one without an installer.
$script:TerminalFiles = [ordered]@{
    'Windows Terminal settings' = 'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json'
    'Terminal Preview settings' = 'Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState\settings.json'
    'Portable Terminal settings' = 'Microsoft\Windows Terminal\settings.json'
}

# Menus show the name, because these paths are longer than a line.
function Open-Settings {
    param([string]$Path, [string]$Name = $Path)

    $exists = [IO.File]::Exists($Path)
    $record = Read-Record $Path Settings

    return @{
        Name = $Name
        Path = $Path
        Root = if ($exists) { Read-JsonFile $Path } else { [ordered]@{} }
        Fields = @($record.Fields | Where-Object { $_ })
        Created = -not $exists -or $record.Created
        Changed = $false
    }
}

function Open-TerminalSettings {
    param([string]$Path)

    if ($Path) {
        $file = Get-FullPath $Path

        if (-not [IO.File]::Exists($file)) {
            throw "Not found: $file"
        }

        return Open-Settings $file
    }

    foreach ($name in $TerminalFiles.Keys) {
        $file = Join-Path $env:LOCALAPPDATA $TerminalFiles[$name]

        if ([IO.File]::Exists($file)) {
            Open-Settings $file $name
        }
    }
}

# Find a Terminal profile by "guid:..." or "name:...", since its position can change.
function Find-TerminalProfile {
    param([hashtable]$Settings, [string]$Row)

    $key, $value = $Row -split ':', 2
    $found = @($Settings.Root.profiles.list | Where-Object { $_.$key -eq $value })

    if ($found.Count -eq 1) {
        return $found[0]
    }
}

function Get-TerminalRow {
    param($TerminalProfile)

    if ($TerminalProfile.guid) {
        return "guid:$($TerminalProfile.guid)"
    }

    return "name:$($TerminalProfile.name)"
}

# Follow a path such as "profiles/defaults/font" to the object that holds its last key.
function Get-SettingSlot {
    param([hashtable]$Settings, [string]$Path, [string]$Row, [switch]$Create)

    $object = $Settings.Root

    if ($Row) {
        $object = Find-TerminalProfile $Settings $Row
    }

    $parts = $Path.Split('/')

    foreach ($key in $parts | Select-Object -SkipLast 1) {
        if ($Create -and $object -is [Collections.IDictionary] -and $null -eq $object[$key]) {
            $object[$key] = [ordered]@{}
        }

        if ($object -isnot [Collections.IDictionary]) {
            break
        }

        $object = $object[$key]
    }

    if ($object -is [Collections.IDictionary]) {
        return @{ Object = $object; Key = $parts[-1] }
    }

    if ($Create) {
        throw "Unexpected layout at '$Path' in $($Settings.Path)."
    }
}

# True while a field still has the value it was set to. Named fields are entries in a list.
function Test-ManagedField {
    param([hashtable]$Settings, $Field)

    $slot = Get-SettingSlot $Settings $Field.Path $Field.Row

    if (-not $slot) {
        return $false
    }

    $value = $slot.Object[$slot.Key]

    if ($Field.Name) {
        $found = @($value | Where-Object { $_.name -eq $Field.Name })

        return $found.Count -eq 1 -and (Test-JsonEqual $found[0] $Field.After)
    }

    $exists = $slot.Object.Contains($slot.Key)

    if ($Field.Deleted) {
        return -not $exists
    }

    return $exists -and (Test-JsonEqual $value $Field.After)
}

function Get-ManagedFields {
    param([hashtable]$Settings, [string[]]$Owner)

    foreach ($field in $Settings.Fields) {
        if ($field.Owner -in $Owner -and (Test-ManagedField $Settings $field)) {
            $field
        }
    }
}

function Set-ManagedField {
    param([hashtable]$Settings, [string]$Owner, [string]$Path, $Value, [string]$Row)

    $slot = Get-SettingSlot $Settings $Path $Row -Create

    $field = @{
        Owner = $Owner
        Path = $Path
        Row = $Row
        Existed = $slot.Object.Contains($slot.Key)
        Before = $slot.Object[$slot.Key]
        After = $Value
    }

    if (Test-ManagedField $Settings $field) {
        return
    }

    $others = @(foreach ($old in $Settings.Fields) {
        if ($old.Path -cne $Path -or [string]$old.Row -ne $Row) {
            $old
        } elseif (Test-ManagedField $Settings $old) {
            # Changing our own value again must not lose the original one.
            $field.Existed = $old.Existed
            $field.Before = $old.Before
        }
    })

    $slot.Object[$slot.Key] = $Value
    $Settings.Fields = $others + $field
    $Settings.Changed = $true
}

# Add an entry to a list, unless one with the same name is already there.
function Add-ManagedItem {
    param([hashtable]$Settings, [string]$Owner, [string]$Path, $Item)

    $slot = Get-SettingSlot $Settings $Path -Create
    $list = @($slot.Object[$slot.Key] | Where-Object { $_ })

    if ($list | Where-Object { $_.name -eq $Item.name }) {
        return
    }

    $slot.Object[$slot.Key] = $list + $Item

    $others = @($Settings.Fields | Where-Object { $_.Path -ne $Path -or $_.Name -ne $Item.name })
    $Settings.Fields = $others + @{ Owner = $Owner; Path = $Path; Name = $Item.name; After = $Item }
    $Settings.Changed = $true
}

function Remove-ManagedFields {
    param([hashtable]$Settings, [object[]]$Fields)

    foreach ($field in $Fields) {
        $slot = Get-SettingSlot $Settings $field.Path $field.Row

        if ($field.Name) {
            $slot.Object[$slot.Key] = @($slot.Object[$slot.Key] | Where-Object { $_.name -ne $field.Name })
        } elseif ($field.Existed) {
            $slot.Object[$slot.Key] = $field.Before
        } else {
            $slot.Object.Remove($slot.Key)
        }

        Remove-EmptySettings $Settings $field.Path $field.Row
        $Settings.Changed = $true
    }

    $Settings.Fields = @($Settings.Fields | Where-Object { $_ -notin $Fields })
}

# Drop the objects and lists that a removal left empty, from the inside out.
function Remove-EmptySettings {
    param([hashtable]$Settings, [string]$Path, [string]$Row)

    while ($Path) {
        $slot = Get-SettingSlot $Settings $Path $Row

        if ($slot -and $slot.Object.Contains($slot.Key)) {
            $value = $slot.Object[$slot.Key]

            if ($value -isnot [Collections.ICollection] -or $value.PSBase.Count) {
                return
            }

            $slot.Object.Remove($slot.Key)
        }

        $Path = ($Path.Split('/') | Select-Object -SkipLast 1) -join '/'
    }
}

function Save-Settings {
    param([hashtable]$Settings)

    if (-not $Settings.Changed) {
        Write-Step $Settings.Name 'no change'

        return
    }

    $fields = @($Settings.Fields | Where-Object { Test-ManagedField $Settings $_ })

    if ($Settings.Created -and -not $Settings.Root.PSBase.Count) {
        [IO.File]::Delete($Settings.Path)
        Remove-Record $Settings.Path Settings
        Write-Step $Settings.Name 'deleted'

        return
    }

    $file = Read-TextFile $Settings.Path

    if ($file.Text.Trim()) {
        $file.Text = Update-JsonText $file.Text $Settings.Root
    } else {
        $file.Text = (ConvertTo-JsonText $Settings.Root ([Environment]::NewLine)) + [Environment]::NewLine
    }

    Save-TextFile $Settings.Path $file

    if ($fields.Count) {
        Save-Record $Settings.Path Settings @{ Fields = $fields; Created = [bool]$Settings.Created }
    } else {
        Remove-Record $Settings.Path Settings
    }

    Write-Step $Settings.Name
}

# Use one font in every Terminal profile. Profiles without a font of their own follow the defaults.
function Set-TerminalFont {
    param([hashtable]$Settings, [string]$Face)

    Set-ManagedField $Settings Fonts 'profiles/defaults/font/face' $Face

    foreach ($entry in $Settings.Root.profiles.list) {
        if ($entry.font.face) {
            Set-ManagedField $Settings Fonts 'font/face' $Face -Row (Get-TerminalRow $entry)
        }
    }
}
