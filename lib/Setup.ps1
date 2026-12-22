. (Join-Path $PSScriptRoot 'Cli.ps1')
. (Join-Path $PSScriptRoot 'Menu.ps1')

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
        if ((Test-Path -LiteralPath $candidate) -or (Test-Path -LiteralPath "$candidate.dotfiles.bak")) {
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

function Get-SettingsObject {
    param([Collections.IDictionary]$Object, [string]$Name)

    if ($null -eq $Object) {
        throw "Cannot set '$Name' on an invalid settings object."
    }
    if ($null -eq $Object[$Name]) {
        $Object[$Name] = @{}
    }
    if ($Object[$Name] -isnot [Collections.IDictionary]) {
        throw "Settings property '$Name' must be an object."
    }

    return $Object[$Name]
}

function Set-TerminalFont {
    param([Collections.IDictionary]$Settings, [string]$Face)

    $profiles = Get-SettingsObject $Settings 'profiles'
    $defaults = Get-SettingsObject $profiles 'defaults'
    if ($null -ne $profiles['list'] -and $profiles['list'] -isnot [array]) {
        throw "Settings property 'profiles.list' must be an array."
    }

    $font = Get-SettingsObject $defaults 'font'
    $font['face'] = $Face
    foreach ($entry in $profiles['list']) {
        $font = Get-SettingsObject $entry 'font'
        $font['face'] = $Face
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

function Write-AtomicFile {
    param([string]$Path, [AllowEmptyCollection()][byte[]]$Bytes)

    $absolutePath = Resolve-FilePath $Path
    $directory = [IO.Path]::GetDirectoryName($absolutePath)
    [void][IO.Directory]::CreateDirectory($directory)
    $temporary = Join-Path $directory ([IO.Path]::GetRandomFileName())

    try {
        [IO.File]::WriteAllBytes($temporary, $Bytes)
        if ([IO.File]::Exists($absolutePath)) {
            [IO.File]::Replace($temporary, $absolutePath, [Management.Automation.Language.NullString]::Value)
        } else {
            [IO.File]::Move($temporary, $absolutePath)
        }
    } finally {
        if ([IO.File]::Exists($temporary)) {
            [IO.File]::Delete($temporary)
        }
    }
}

function Write-AtomicText {
    param([string]$Path, [AllowEmptyString()][string]$Content)

    Write-AtomicFile $Path ([Text.UTF8Encoding]::new($false).GetBytes($Content))
}

function Save-OriginalFile {
    param([string]$Path, [switch]$AllowMissing)

    $Path = Resolve-FilePath $Path
    $backup = "$Path.dotfiles.bak"
    $missing = "$Path.dotfiles.absent"

    foreach ($snapshot in @($backup, $missing)) {
        if ((Test-Path -LiteralPath $snapshot) -and -not (Test-Path -LiteralPath $snapshot -PathType Leaf)) {
            throw "Snapshot path is not a file: $snapshot"
        }
    }

    if ((Test-Path -LiteralPath $backup) -or (Test-Path -LiteralPath $missing)) {
        return
    }

    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        [IO.File]::Copy($Path, $backup, $false)
        Write-Detail "Saved original configuration: $backup"
    } elseif ($AllowMissing -and -not (Test-Path -LiteralPath $Path)) {
        Write-AtomicText $missing ''
    } else {
        throw "Cannot back up missing or invalid file: $Path"
    }
}

function Restore-OriginalFile {
    param([string]$Path)

    $Path = Resolve-FilePath $Path
    $backup = "$Path.dotfiles.bak"
    $missing = "$Path.dotfiles.absent"

    if (Test-Path -LiteralPath $backup -PathType Leaf) {
        Write-AtomicFile $Path ([IO.File]::ReadAllBytes($backup))
    } elseif (Test-Path -LiteralPath $missing -PathType Leaf) {
        if (Test-Path -LiteralPath $Path -PathType Leaf) {
            Remove-Item -LiteralPath $Path
        }
    } else {
        throw "No original configuration snapshot exists for $Path."
    }

    Write-Detail "Restored $Path"
}

function Invoke-CheckedCommand {
    param([string]$Command, [string[]]$Arguments)

    $global:LASTEXITCODE = 0
    & $Command @Arguments
    if ($global:LASTEXITCODE -ne 0) {
        throw "$Command failed with exit code $global:LASTEXITCODE."
    }
}
