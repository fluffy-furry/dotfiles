# Read and edit JSON settings. Comments and formatting outside a changed value stay as they are.

$script:JsonString = '"(?:[^"\\]|\\.)*"'

# Windows PowerShell returns objects that cannot be edited, so turn them into dictionaries.
function ConvertTo-Dictionary {
    param($Value)

    if ($Value -is [array]) {
        $items = [object[]]::new($Value.Length)

        for ($i = 0; $i -lt $Value.Length; $i++) {
            $items[$i] = ConvertTo-Dictionary $Value[$i]
        }

        # The comma keeps a list with one item a list.
        return , $items
    }

    if ($Value -is [Management.Automation.PSCustomObject]) {
        $dictionary = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)

        foreach ($property in $Value.PSObject.Properties) {
            $dictionary[$property.Name] = ConvertTo-Dictionary $property.Value
        }

        return $dictionary
    }

    return $Value
}

# Windows Terminal and VS Code allow comments and trailing commas. PowerShell does not.
function Remove-JsonExtras {
    param([string]$Text)

    $comments = "$JsonString|//[^\r\n]*|/\*[\s\S]*?\*/"
    $trailingCommas = "$JsonString|,(?=\s*[}\]])"

    foreach ($pattern in $comments, $trailingCommas) {
        $Text = [regex]::Replace($Text, $pattern, [Text.RegularExpressions.MatchEvaluator] {
            param($match)

            if ($match.Value.StartsWith('"')) {
                return $match.Value
            }

            return ' '
        })
    }

    return $Text
}

function ConvertFrom-JsonText {
    param([string]$Text)

    $Text = Remove-JsonExtras $Text

    if ($Text -notmatch '^\s*\{') {
        throw 'This is not a JSON object.'
    }

    # Older versions lose the order of the keys when they return dictionaries.
    if ($PSVersionTable.PSVersion -lt [version]'7.3') {
        return ConvertTo-Dictionary (ConvertFrom-Json -InputObject $Text)
    }

    $options = @{ AsHashtable = $true; Depth = 100 }

    # Newer versions turn text that looks like a date into a date.
    if ($PSVersionTable.PSVersion -ge [version]'7.5') {
        $options.DateKind = 'String'
    }

    return ConvertFrom-Json -InputObject $Text @options
}

# Both editions of PowerShell format JSON in their own way, and the older one breaks some lists.
# Break is the line break and indentation in front of this value. Without it, the result is one line.
function ConvertTo-JsonText {
    param($Value, [string]$Break)

    if ($null -eq $Value) {
        return 'null'
    }

    $isObject = $Value -is [Collections.IDictionary]

    if (-not $isObject -and $Value -isnot [array]) {
        return ConvertTo-Json -InputObject $Value -Compress
    }

    $inner = if ($Break) { "$Break    " } else { '' }

    if ($isObject) {
        $open, $close = '{', '}'

        $items = @(foreach ($key in $Value.PSBase.Keys) {
            (ConvertTo-Json -InputObject ([string]$key) -Compress) + ': ' + (ConvertTo-JsonText $Value[$key] $inner)
        })
    } else {
        $open, $close = '[', ']'

        $items = @(foreach ($item in $Value) {
            ConvertTo-JsonText $item $inner
        })
    }

    if (-not $items.Count) {
        return $open + $close
    }

    $separator = if ($Break) { ",$inner" } else { ', ' }

    return $open + $inner + ($items -join $separator) + $Break + $close
}

function Read-JsonFile {
    param([string]$Path)

    try {
        $text = [IO.File]::ReadAllText($Path)

        # VS Code treats an empty file as one without settings.
        if (-not $text.Trim()) {
            return [ordered]@{}
        }

        return ConvertFrom-JsonText $text
    } catch {
        throw "Cannot read ${Path}: $($_.Exception.Message)"
    }
}

# Compare by value. The order of keys is ignored, because Windows Terminal rewrites it.
function Test-JsonEqual {
    param($Left, $Right)

    if ($Left -is [Collections.IDictionary] -and $Right -is [Collections.IDictionary]) {
        if ($Left.PSBase.Count -ne $Right.PSBase.Count) {
            return $false
        }

        foreach ($key in $Left.PSBase.Keys) {
            if (-not $Right.Contains($key) -or -not (Test-JsonEqual $Left[$key] $Right[$key])) {
                return $false
            }
        }

        return $true
    }

    if ($Left -is [array] -and $Right -is [array]) {
        if ($Left.Length -ne $Right.Length) {
            return $false
        }

        for ($i = 0; $i -lt $Left.Length; $i++) {
            if (-not (Test-JsonEqual $Left[$i] $Right[$i])) {
                return $false
            }
        }

        return $true
    }

    return (ConvertTo-JsonText $Left) -ceq (ConvertTo-JsonText $Right)
}

# Find where a value starts and ends in the text, along with everything inside it.
function Read-JsonNode {
    param([hashtable]$Cursor)

    $token = $Cursor.Tokens[$Cursor.Index]
    $Cursor.Index++

    $node = @{ Start = $token.Index; End = $token.Index + $token.Length }

    if ($token.Value -notin '{', '[') {
        return $node
    }

    $node.Children = [Collections.Generic.List[object]]::new()

    while ($Cursor.Tokens[$Cursor.Index].Value -notin '}', ']') {
        $child = @{ Start = $Cursor.Tokens[$Cursor.Index].Index }

        if ($token.Value -eq '{') {
            $child.Key = (ConvertFrom-Json -InputObject "{`"key`":$($Cursor.Tokens[$Cursor.Index].Value)}").key

            # Skip the key and its colon.
            $Cursor.Index += 2
        }

        $child.Value = Read-JsonNode $Cursor

        if ($Cursor.Tokens[$Cursor.Index].Value -eq ',') {
            $child.Comma = $Cursor.Tokens[$Cursor.Index]
            $Cursor.Index++
        }

        $node.Children.Add($child)
    }

    $node.End = $Cursor.Tokens[$Cursor.Index].Index + 1
    $Cursor.Index++

    return $node
}

function Read-JsonTree {
    param([string]$Text)

    $tokens = [regex]::Matches($Text, "$JsonString|//[^\r\n]*|/\*[\s\S]*?\*/|[^\s`"\[\]{},:/]+|[\[\]{},:]")

    return Read-JsonNode @{
        Index = 0
        Tokens = @($tokens | Where-Object { $_.Value[0] -ne '/' })
    }
}

# Tell whether two list items are the same entry, even after its contents changed.
function Test-SameItem {
    param($Left, $Right)

    foreach ($key in 'guid', 'name') {
        if ($Left.$key) {
            return $Left.$key -eq $Right.$key
        }
    }

    return Test-JsonEqual $Left $Right
}

# Work out how to indent an entry added to an object or a list. Match the entries around it,
# or go one level deeper than the current line when there are none.
function Get-JsonBreaks {
    param([string]$Text, [hashtable]$Node)

    if ($Node.Children.Count) {
        $first = $Text.Substring($Node.Start, $Node.Children[0].Start - $Node.Start)

        if ($first -match '\r?\n[ \t]*$') {
            return @{ Item = $Matches[0]; End = '' }
        }

        return @{ Item = ''; End = '' }
    }

    if ($Text.Substring(0, $Node.Start) -match '(\r?\n[ \t]*)[^\r\n]*$') {
        return @{ Item = "$($Matches[1])    "; End = $Matches[1] }
    }

    return @{ Item = ''; End = '' }
}

# Return the text of one value after a change, reusing the original text around it.
function Update-JsonNode {
    param([string]$Text, [hashtable]$Node, $Before, $After, [string]$Break)

    $source = $Text.Substring($Node.Start, $Node.End - $Node.Start)

    if (Test-JsonEqual $Before $After) {
        return $source
    }

    $isObject = $Before -is [Collections.IDictionary] -and $After -is [Collections.IDictionary]
    $isList = $Before -is [array] -and $After -is [array]

    if (-not $isObject -and -not $isList) {
        return ConvertTo-JsonText $After $Break
    }

    $result = [Text.StringBuilder]::new()
    $null = $result.Append($source[0])

    $breaks = Get-JsonBreaks $Text $Node
    $position = $Node.Start + 1
    $separator = ''
    $oldIndex = 0
    $newIndex = 0

    foreach ($child in $Node.Children) {
        # The prefix holds the whitespace and comments in front of this child.
        $prefix = $Text.Substring($position, $child.Start - $position)
        $suffix = ''
        $position = $child.Value.End

        if ($child.Comma) {
            $suffix = $Text.Substring($position, $child.Comma.Index - $position)
            $position = $child.Comma.Index + 1
        }

        if ($isObject) {
            $old = $Before[$child.Key]
            $new = $After[$child.Key]
            $keep = $After.Contains($child.Key)
        } else {
            $old = $Before[$oldIndex]
            $new = $After[$newIndex]
            $keep = $newIndex -lt $After.Count -and (Test-SameItem $old $new)

            $oldIndex++
            $newIndex += [int]$keep
        }

        if ($keep) {
            $key = $Text.Substring($child.Start, $child.Value.Start - $child.Start)
            $value = Update-JsonNode $Text $child.Value $old $new $breaks.Item

            $null = $result.Append($separator + $prefix + $key + $value + $suffix)
            $separator = ','
        } elseif (($prefix + $suffix).Contains('/')) {
            # Keep the comments of a removed child.
            $null = $result.Append($prefix + $suffix)
        }
    }

    if ($isObject) {
        $added = @($After.PSBase.Keys | Where-Object { -not $Before.Contains($_) })
    } else {
        $added = @(for ($i = $newIndex; $i -lt $After.Count; $i++) { $i })
    }

    foreach ($key in $added) {
        $label = if ($isObject) { "$(ConvertTo-JsonText $key): " } else { '' }

        $space = if ($breaks.Item) { $breaks.Item } else { ' ' }

        $null = $result.Append($separator + $space + $label + (ConvertTo-JsonText $After[$key] $breaks.Item))
        $separator = ','
    }

    # Put a trailing comma back if there was one.
    if ($Node.Children.Count -and $Node.Children[-1].Comma) {
        $null = $result.Append($separator)
    }

    if ($added.Count) {
        $null = $result.Append($breaks.End)
    }

    return $result.ToString() + $Text.Substring($position, $Node.End - $position)
}

# Apply the difference between the file and the new settings to the file's own text.
function Update-JsonText {
    param([string]$Text, [Collections.IDictionary]$Settings)

    $before = ConvertFrom-JsonText $Text
    $root = Read-JsonTree $Text
    $body = Update-JsonNode $Text $root $before $Settings
    $result = $Text.Substring(0, $root.Start) + $body + $Text.Substring($root.End)

    # Read the result back, so a mistake here can never reach the settings file.
    if (-not (Test-JsonEqual (ConvertFrom-JsonText $result) $Settings)) {
        throw 'Could not edit the settings file. Nothing was changed.'
    }

    return $result
}
