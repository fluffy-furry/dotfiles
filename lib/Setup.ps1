# Missing menu options and JSON members are normal, even under a strict caller.
Set-StrictMode -Off
. (Join-Path $PSScriptRoot 'Cli.ps1')
. (Join-Path $PSScriptRoot 'Menu.ps1')
. (Join-Path $PSScriptRoot 'Changes.ps1')
. (Join-Path $PSScriptRoot 'Settings.ps1')

$script:PresetNames = [ordered]@{
    frappe    = "Frapp$([char]0xE9)"
    latte     = 'Latte'
    macchiato = 'Macchiato'
    mocha     = 'Mocha'
}

function ConvertTo-PowerShellLiteral {
    param([string]$Text)

    $escaped = [Management.Automation.Language.CodeGeneration]::EscapeSingleQuotedStringContent($Text)
    return "'$escaped'"
}

function Resolve-FilePath {
    param([string]$Path)

    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Get-TerminalSettingsPaths {
    if (-not $env:LOCALAPPDATA) {
        return
    }

    foreach ($relative in @(
        'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json',
        'Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState\settings.json',
        'Microsoft\Windows Terminal\settings.json'
    )) {
        Join-Path $env:LOCALAPPDATA $relative
    }
}

function Resolve-TerminalSettingsPath {
    param([string]$Path, [switch]$Optional)

    if ($Path) {
        return Resolve-FilePath $Path
    }

    foreach ($candidate in Get-TerminalSettingsPaths) {
        if (Test-Path -LiteralPath $candidate -PathType Leaf) {
            return $candidate
        }
    }

    if (-not $Optional) {
        throw 'Windows Terminal settings were not found. Open Windows Terminal once, or supply -SettingsPath.'
    }
}

# Windows PowerShell returns custom objects, not editable dictionaries. Preserve nested arrays, even singletons.
function ConvertTo-SettingsValue {
    param($Value)

    if ($Value -is [array]) {
        $items = [object[]]::new($Value.Length)
        for ($i = 0; $i -lt $Value.Length; $i++) {
            $items[$i] = ConvertTo-SettingsValue $Value[$i]
        }
        return ,$items
    }

    if ($Value -is [Management.Automation.PSCustomObject]) {
        $object = [Collections.Specialized.OrderedDictionary]::new([StringComparer]::Ordinal)
        foreach ($property in $Value.PSObject.Properties) {
            $object[$property.Name] = ConvertTo-SettingsValue $property.Value
        }
        return $object
    }

    return $Value
}

function ConvertFrom-SettingsJson {
    param([string]$Text)

    # Windows Terminal and VS Code accept comments and trailing commas. Never strip text inside strings.
    $string = '"(?:[^"\\]|\\.)*"'
    $comments = $string + '|//[^\r\n]*|/\*[\s\S]*?\*/'
    $trailingCommas = $string + '|,(?=\s*[}\]])'

    foreach ($pattern in @($comments, $trailingCommas)) {
        $Text = [regex]::Replace($Text, $pattern, [Text.RegularExpressions.MatchEvaluator]{
            param($match)
            if ($match.Value.StartsWith('"')) { return $match.Value }
            return ' '
        })
    }

    if ($Text -notmatch '^\s*\{') {
        throw 'Expected a JSON object at the root.'
    }

    if ($PSVersionTable.PSVersion.Major -ge 7) {
        # A VS Code file may define both *.c and *.C, which cannot coexist on a PSObject.
        $options = @{ AsHashtable = $true; Depth = 100 }
        if ($PSVersionTable.PSVersion -ge [version]'7.5') {
            $options.DateKind = 'String'
        }
        return ConvertFrom-Json -InputObject $Text @options
    }

    $data = ConvertFrom-Json -InputObject $Text
    return ConvertTo-SettingsValue $data
}

function Read-Settings {
    param([string]$Path)

    try {
        $text = [IO.File]::ReadAllText((Resolve-FilePath $Path), [Text.UTF8Encoding]::new($false, $true))
        return ConvertFrom-SettingsJson $text
    } catch {
        throw "Cannot read settings in ${Path}: $($_.Exception.Message)"
    }
}

function Save-RemoteFile {
    param([string]$Uri, [string]$Path, [int]$Timeout = 60)

    $protocol = [Net.ServicePointManager]::SecurityProtocol
    try {
        if ($PSVersionTable.PSEdition -eq 'Desktop') {
            [Net.ServicePointManager]::SecurityProtocol = $protocol -bor [Net.SecurityProtocolType]::Tls12
        }
        Invoke-WebRequest -UseBasicParsing -Uri $Uri -TimeoutSec $Timeout -OutFile $Path
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $protocol
    }
}

function Get-RemoteSettings {
    param([string]$Uri)

    $temporary = [IO.Path]::GetTempFileName()
    try {
        Save-RemoteFile $Uri $temporary
        return Read-Settings $temporary
    } finally {
        [IO.File]::Delete($temporary)
    }
}

function Invoke-CheckedCommand {
    param([string]$Command, [string[]]$Arguments)

    $global:LASTEXITCODE = 0
    & $Command @Arguments
    if ($global:LASTEXITCODE -ne 0) {
        throw "$Command failed with exit code $global:LASTEXITCODE."
    }
}
