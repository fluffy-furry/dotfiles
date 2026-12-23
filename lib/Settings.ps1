# Terminal and editors are shared documents. Record changed fields, not a restore point.
# A Terminal profile is addressed by its GUID or unique name, never its array position.
function Open-SettingsDocument {
    param([string]$Path)

    $target = Get-TrackedTarget $Path 'Settings'
    $root = if ($target.File.Id) { Read-Settings $target.Path } else { [ordered]@{} }
    $document = @{
        Target = $target; Root = $root; Created = -not $target.File.Id
        Fields = @(); Parents = @(); Changed = $false
    }
    if ($target.Owned) {
        $document.Created = $target.Record.Created
        $document.Fields = $target.Record.Fields
        $document.Parents = $target.Record.Parents
    }
    return $document
}

function Test-SettingValue {
    param($Actual, $Expected)

    if ($null -eq $Actual -or $null -eq $Expected) { return $null -eq $Actual -and $null -eq $Expected }
    $left = ConvertTo-Json -InputObject $Actual -Depth 100 -Compress
    $right = ConvertTo-Json -InputObject $Expected -Depth 100 -Compress
    return $left -ceq $right
}

function Find-TerminalProfile {
    param($Document, [string]$Row)

    $key, $value = $Row -split ':', 2
    if ($Document.Root['profiles'] -isnot [Collections.IDictionary]) { return }
    $list = $Document.Root['profiles']['list']
    if ($list -isnot [array]) { return }
    $matching = @($list | Where-Object { $_ -is [Collections.IDictionary] -and $_[$key] -eq $value })
    if ($matching.Count -eq 1) { return $matching[0] }
}

function Get-SettingLocation {
    param($Document, [string]$Path, [string]$Row, [switch]$Create)

    $object = $Document.Root
    if ($Row) {
        if ($object['profiles'] -isnot [Collections.IDictionary]) { return }
        $object = Find-TerminalProfile $Document $Row
        if ($null -eq $object) { return }
    }

    $parts = $Path.Split('/')
    for ($i = 0; $i -lt $parts.Length - 1; $i++) {
        $key = $parts[$i]
        if ($Create -and $null -eq $object[$key]) {
            $Document.Parents += @{ Path = $parts[0..$i] -join '/'; Row = $Row; WasNull = $object.Contains($key) }
            $object[$key] = [ordered]@{}
        }
        if ($object[$key] -isnot [Collections.IDictionary]) { return }
        $object = $object[$key]
    }
    return @{ Object = $object; Key = $parts[-1] }
}

function Get-SettingsList {
    param($Document, [string]$Path)

    $slot = Get-SettingLocation $Document $Path -Create
    if (-not $slot) { throw "Invalid settings path '$Path'." }
    if ($null -eq $slot.Object[$slot.Key]) {
        $Document.Parents += @{ Path = $Path; WasNull = $slot.Object.Contains($slot.Key) }
        $slot.Object[$slot.Key] = @()
    }
    if ($slot.Object[$slot.Key] -isnot [array]) { throw "Settings property '$Path' must be an array." }
    return $slot
}

function Test-ManagedField {
    param($Document, $Field)

    $slot = Get-SettingLocation $Document $Field.Path $Field.Row
    if (-not $slot) { return $false }
    $actual = $slot.Object[$slot.Key]
    if ($Field.Name) {
        if ($actual -isnot [array]) { return $false }
        $matching = @($actual | Where-Object { $_.name -eq $Field.Name })
        return $matching.Count -eq 1 -and (Test-SettingValue $matching[0] $Field.After)
    }
    if ($Field.Deleted) { return -not $slot.Object.Contains($slot.Key) }
    return $slot.Object.Contains($slot.Key) -and (Test-SettingValue $actual $Field.After)
}

function Get-ManagedFields {
    param($Document, [string]$Owner, [string[]]$Group)

    foreach ($field in $Document.Fields) {
        if ($field.Owner -eq $Owner -and (-not $Group -or $field.Group -in $Group) -and
            (Test-ManagedField $Document $field)) {
            $field
        }
    }
}

function Set-ManagedField {
    param($Document, [string]$Owner, [string]$Path, $Value, [string]$Row, [string]$Group, [switch]$Delete)

    $slot = Get-SettingLocation $Document $Path $Row -Create
    if (-not $slot) { throw "Invalid or ambiguous settings path '$Path' ($Row)." }
    $field = @{
        Owner = $Owner; Group = $Group; Path = $Path; Row = $Row
        Existed = $slot.Object.Contains($slot.Key); Before = $slot.Object[$slot.Key]
        Deleted = $Delete.IsPresent; After = $Value
    }
    if (Test-ManagedField $Document $field) { return }

    # Reconfiguration keeps the original value only while our previous edit is still live.
    $Document.Fields = @(foreach ($old in $Document.Fields) {
        if ($old.Path -ceq $Path -and $old.Row -eq $Row) {
            if (Test-ManagedField $Document $old) {
                $field.Existed = $old.Existed
                $field.Before = $old.Before
            }
        } else { $old }
    })
    if ($Delete) {
        $slot.Object.Remove($slot.Key)
    } else {
        $slot.Object[$slot.Key] = $Value
    }
    $Document.Fields += $field
    $Document.Changed = $true
}

function Add-TerminalPreset {
    param($Document, [string]$Group, [string]$Property, $Item)

    $slot = Get-SettingsList $Document $Property
    if ($slot.Object[$slot.Key] | Where-Object { $_.name -eq $Item.name }) { return $false }
    $slot.Object[$slot.Key] += $Item
    $Document.Fields = @($Document.Fields | Where-Object { $_.Path -ne $Property -or $_.Name -ne $Item.name })
    $Document.Fields += @{ Owner = 'Terminal'; Group = $Group; Path = $Property; Name = $Item.name; After = $Item }
    $Document.Changed = $true
    return $true
}

function Set-TerminalFont {
    param($Document, [string]$Face, [string]$Group, [string]$Owner = 'Fonts')

    Set-ManagedField $Document $Owner 'profiles/defaults/font/face' $Face -Group $Group
    $list = $Document.Root['profiles']['list']
    if ($null -ne $list -and $list -isnot [array]) { throw "Settings property 'profiles.list' must be an array." }
    foreach ($entry in $list) {
        if ($entry.guid) { $row = 'guid:' + $entry.guid }
        elseif ($entry.name) { $row = 'name:' + $entry.name }
        else { throw 'A Terminal profile has no GUID or name. Cannot safely identify it.' }
        Set-ManagedField $Document $Owner 'font/face' $Face -Row $row -Group $Group
    }
}

function Remove-ManagedFields {
    param($Document, [object[]]$Fields)

    foreach ($field in $Fields) {
        if (-not (Test-ManagedField $Document $field)) { throw 'Settings changed after review.' }
        $slot = Get-SettingLocation $Document $field.Path $field.Row
        if ($field.Name) {
            $slot.Object[$slot.Key] = @($slot.Object[$slot.Key] | Where-Object { $_.name -ne $field.Name })
        } elseif ($field.Existed) {
            $slot.Object[$slot.Key] = $field.Before
        } else {
            $slot.Object.Remove($slot.Key)
        }
        $Document.Changed = $true
    }
    $Document.Fields = @($Document.Fields | Where-Object { $_ -notin $Fields })

    # Prune only containers that setup created and which are still empty, inside out.
    for ($i = $Document.Parents.Count - 1; $i -ge 0; $i--) {
        $parent = $Document.Parents[$i]
        $related = $Fields | Where-Object {
            if ($parent.Seed) { return $_.Row -eq $parent.Seed }
            if (-not $parent.Row -and $_.Row) { return $parent.Path -in 'profiles', 'profiles/list' }
            [string]$parent.Row -eq [string]$_.Row -and ($_.Path -eq $parent.Path -or $_.Path.StartsWith($parent.Path + '/'))
        }
        if (-not $related) { continue }
        $slot = Get-SettingLocation $Document $parent.Path $parent.Row
        if (-not $slot) { continue }
        $value = $slot.Object[$slot.Key]
        if ($parent.Seed) {
            $entry = Find-TerminalProfile $Document $parent.Seed
            if (-not $entry -or $entry.Count -ne 2 -or $entry.name -cne 'PowerShell 7') { continue }
            $slot.Object[$slot.Key] = @($value | Where-Object { $_ -ne $entry })
        } elseif ($value -isnot [Collections.ICollection] -or $value.Count) {
            continue
        } elseif ($parent.WasNull) {
            $slot.Object[$slot.Key] = $null
        } else {
            $slot.Object.Remove($slot.Key)
        }
        $Document.Parents = @($Document.Parents | Where-Object { $_ -ne $parent })
    }
}

# ConvertFrom-SettingsJson handles validation and values. Retain the source spans as
# well so a field change does not reformat unrelated JSONC or discard its comments.
function Read-SettingSpan {
    param($Cursor)

    if ($Cursor.Index -ge $Cursor.Tokens.Count) { throw 'Unexpected end of settings.' }
    $token = $Cursor.Tokens[$Cursor.Index++]
    $node = @{ Start = $token.Index; End = $token.Index + $token.Length }
    if ($token.Value -notin '{', '[') { return $node }

    $node.Children = [Collections.Generic.List[object]]::new()
    $names = [Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    while ($Cursor.Tokens[$Cursor.Index].Value -notin '}', ']') {
        $part = @{ Start = $Cursor.Tokens[$Cursor.Index].Index }
        if ($token.Value -eq '{') {
            $quoted = $Cursor.Tokens[$Cursor.Index].Value
            if (-not $quoted.StartsWith('"') -or $Cursor.Tokens[$Cursor.Index + 1].Value -ne ':') {
                throw 'Expected a quoted settings key.'
            }
            $Cursor.Index += 2
            $part.Key = $quoted.Substring(1, $quoted.Length - 2)
            if ($quoted.Contains('\')) { $part.Key = (ConvertFrom-Json -InputObject ('{"k":' + $quoted + '}')).k }
            if (-not $names.Add($part.Key)) { throw "Duplicate settings key: $($part.Key)" }
        }
        $part.Value = Read-SettingSpan $Cursor
        if ($Cursor.Tokens[$Cursor.Index].Value -eq ',') { $part.Comma = $Cursor.Tokens[$Cursor.Index++] }
        $node.Children.Add($part)
    }
    $node.End = $Cursor.Tokens[$Cursor.Index++].Index + 1
    return $node
}

function Update-SettingText {
    param([string]$Text, $Node, $Before, $After)

    $source = $Text.Substring($Node.Start, $Node.End - $Node.Start)
    if (Test-SettingValue $Before $After) { return $source }
    $object = $Before -is [Collections.IDictionary] -and $After -is [Collections.IDictionary]
    if (-not $object -and -not ($Before -is [array] -and $After -is [array])) {
        if ($null -eq $After) { return 'null' }
        return ConvertTo-Json -InputObject $After -Depth 100 -Compress
    }

    $result = [Text.StringBuilder]::new()
    [void]$result.Append($source[0])
    $at = $Node.Start + 1
    $separator = ''
    $oldIndex = $newIndex = 0
    foreach ($part in $Node.Children) {
        $prefix = $Text.Substring($at, $part.Start - $at)
        $at = $part.Value.End
        $suffix = ''
        if ($part.Comma) {
            $suffix = $Text.Substring($at, $part.Comma.Index - $at)
            $at = $part.Comma.Index + 1
        }
        if ($object) {
            $old = $Before[$part.Key]
            $new = $After[$part.Key]
            $keep = $After.Contains($part.Key)
        } else {
            # Our list edits only append, remove, or change fields in an identified row.
            $old = $Before[$oldIndex++]
            $new = $After[$newIndex]
            $keep = $newIndex -lt $After.Count -and (($old.guid -and $old.guid -eq $new.guid) -or
                ($old.name -and $old.name -eq $new.name) -or (Test-SettingValue $old $new))
            if ($keep) { $newIndex++ }
        }
        if ($keep) {
            $label = $Text.Substring($part.Start, $part.Value.Start - $part.Start)
            $value = Update-SettingText $Text $part.Value $old $new
            [void]$result.Append($separator + $prefix + $label + $value + $suffix)
            $separator = ','
        } elseif (($prefix + $suffix).Contains('/')) {
            [void]$result.Append($prefix + $suffix)
        }
    }
    $indent = if ($source -match '\r?\n[ \t]*') { $Matches[0] } else { ' ' }
    $add = if ($object) { $After.Keys | Where-Object { -not $Before.Contains($_) } }
        else { for ($i = $newIndex; $i -lt $After.Count; $i++) { $i } }
    foreach ($key in $add) {
        $label = if ($object) { (ConvertTo-Json -InputObject $key) + ': ' } else { '' }
        $value = if ($null -eq $After[$key]) { 'null' } else { ConvertTo-Json -InputObject $After[$key] -Depth 100 -Compress }
        [void]$result.Append($separator + $indent + $label + $value)
        $separator = ','
    }
    if ($Node.Children.Count -and $Node.Children[-1].Comma) { [void]$result.Append($separator) }
    return $result.ToString() + $Text.Substring($at, $Node.End - $at)
}

function Save-SettingsDocument {
    param($Document)

    if (-not $Document.Changed) { return }
    $record = $null
    $fields = @($Document.Fields | Where-Object { Test-ManagedField $Document $_ })
    if ($fields.Count) {
        $record = @{ Fields = $fields; Parents = $Document.Parents; Created = $Document.Created }
    }
    if ($Document.Created -and $Document.Target.Exact -and -not $Document.Root.Count -and -not $record) {
        Save-TrackedTarget $Document.Target $null -Delete
        return
    }

    $encoding = [Text.UTF8Encoding]::new($false, $true)
    if ($Document.Target.File.Id) {
        $reader = [IO.StreamReader]::new($Document.Target.Path, $encoding, $true)
        try {
            $text = $reader.ReadToEnd()
            $encoding = $reader.CurrentEncoding
        } finally { $reader.Dispose() }
        $before = ConvertFrom-SettingsJson $text
        $tokens = [regex]::Matches($text, '"(?:[^"\\]|\\.)*"|//[^\r\n]*|/\*[\s\S]*?\*/|[^\s"\[\]{},:/]+|[\[\]{},:]')
        $cursor = @{ Index = 0; Tokens = @($tokens | Where-Object { $_.Value[0] -ne '/' }) }
        $root = Read-SettingSpan $cursor
        $value = Update-SettingText $text $root $before $Document.Root
        $content = $text.Substring(0, $root.Start) + $value + $text.Substring($root.End)
        if (-not (Test-SettingValue (ConvertFrom-SettingsJson $content) $Document.Root)) {
            throw 'Could not preserve the surrounding settings. No changes were saved.'
        }
    } else {
        $content = ConvertTo-Json -InputObject $Document.Root -Depth 100
    }
    Save-TrackedTarget $Document.Target $record -Bytes ($encoding.GetPreamble() + $encoding.GetBytes($content))
}
