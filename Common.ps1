[Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)

function Write-TerminalMessage {
    param(
        [string]$Prefix,
        [string]$Message,
        [ValidateSet('Default', 'Cyan', 'Green', 'Yellow', 'Red')]
        [string]$Color = 'Default',
        [switch]$StandardError
    )

    $redirected = if ($StandardError) { [Console]::IsErrorRedirected } else { [Console]::IsOutputRedirected }
    $forceColor = -not [string]::IsNullOrEmpty($env:DOTFILES_COLOR)
    $disableColor = $null -ne $env:NO_COLOR -or -not [string]::IsNullOrEmpty($env:DOTFILES_NO_COLOR)
    $useColor = -not $disableColor -and ($forceColor -or (-not $redirected -and $env:TERM -ne 'dumb'))
    $stream = if ($StandardError) { [Console]::Error } else { [Console]::Out }
    if ($useColor -and ($Host.UI.SupportsVirtualTerminal -or $forceColor)) {
        $escape = [char]27
        $style = @{ Default = '1'; Cyan = '1;36'; Green = '1;32'; Yellow = '1;33'; Red = '1;31' }[$Color]
        $stream.WriteLine("${escape}[${style}m$Prefix${escape}[0m $Message")
    } elseif ($useColor -and $Color -ne 'Default') {
        $originalColor = [Console]::ForegroundColor
        try {
            [Console]::ForegroundColor = [ConsoleColor]$Color
            $stream.Write($Prefix)
        } finally {
            [Console]::ForegroundColor = $originalColor
        }
        $stream.WriteLine(" $Message")
    } else {
        $stream.WriteLine("$Prefix $Message")
    }
}

function Write-Step {
    param([string]$Message, [switch]$StandardError)
    Write-TerminalMessage -Prefix '==>' -Message $Message -Color Cyan -StandardError:$StandardError
}

function Write-Detail {
    param([string]$Message, [switch]$StandardError)
    $stream = if ($StandardError) { [Console]::Error } else { [Console]::Out }
    foreach ($line in ($Message -split '\r\n|\n|\r')) {
        if ($line.Length) { $stream.WriteLine("    $line") } else { $stream.WriteLine() }
    }
}

function Write-ReviewField {
    param([string]$Label, [string]$Value)
    [Console]::Error.WriteLine(('    {0,-11}  {1}' -f $Label, $Value))
}

function Write-Usage {
    param([string]$Synopsis, [string]$Description, [System.Collections.IDictionary]$Options)
    $width = 0
    foreach ($option in $Options.Keys) { $width = [Math]::Max($width, $option.Length) }
    [Console]::Out.WriteLine("Usage: $Synopsis")
    [Console]::Out.WriteLine()
    [Console]::Out.WriteLine($Description)
    [Console]::Out.WriteLine()
    [Console]::Out.WriteLine('Options:')
    foreach ($option in $Options.Keys) {
        [Console]::Out.WriteLine("  $($option.PadRight($width))  $($Options[$option])")
    }
}

function Write-Summary {
    param([string]$Message)
    Write-TerminalMessage -Prefix '    Finished' -Message $Message -Color Green
}

function Write-Outcome {
    param([string]$Status, [string]$Message, [switch]$StandardError)
    Write-TerminalMessage -Prefix "    $Status" -Message $Message -StandardError:$StandardError
}

function Write-Caution {
    param([string]$Message)
    Write-TerminalMessage -Prefix 'warning:' -Message $Message -Color Yellow -StandardError
}

function Write-Failure {
    param([string]$Message)
    Write-TerminalMessage -Prefix 'error:' -Message $Message -Color Red -StandardError
}

function Assert-PromptTerminal {
    param([string]$Hint)
    if ([Console]::IsInputRedirected -or [Console]::IsErrorRedirected -or -not [Environment]::UserInteractive) {
        throw "Interactive prompts need terminal stdin and stderr. $Hint"
    }
}

function Read-TerminalAnswer {
    param([string]$Prompt)
    [Console]::Error.Write("    $Prompt")
    $answer = [System.Text.StringBuilder]::new()
    while ($true) {
        $key = [Console]::ReadKey($true)
        if ($key.Key -eq [ConsoleKey]::Enter) {
            [Console]::Error.WriteLine()
            return $answer.ToString()
        }
        if (($key.Modifiers -band [ConsoleModifiers]::Control) -and $key.Key -in @('D', 'Z')) {
            [Console]::Error.WriteLine()
            throw 'Input ended before the prompt was answered. No changes were applied.'
        }
        if ($key.Key -eq [ConsoleKey]::Backspace) {
            if ($answer.Length) {
                $answer.Length--
                [Console]::Error.Write("`b `b")
            }
        } elseif ([int]$key.KeyChar -ge 32 -and [int]$key.KeyChar -le 126) {
            [void]$answer.Append($key.KeyChar)
            [Console]::Error.Write($key.KeyChar)
        }
    }
}

function Read-MenuChoice {
    param([string]$Title, [ValidateCount(1, 9)][string[]]$Options)

    Assert-PromptTerminal 'Supply an explicit preset with -Flavor to skip selection.'
    Write-Step $Title -StandardError
    for ($index = 0; $index -lt $Options.Count; $index++) {
        Write-Detail "$($index + 1)) $($Options[$index])" -StandardError
    }
    Write-Detail 'q) Quit' -StandardError
    [Console]::Error.WriteLine()

    while ($true) {
        $answer = Read-TerminalAnswer 'Choice (then Enter): '
        if ($answer -eq 'q') {
            Write-Outcome 'Cancelled' 'No settings changed.' -StandardError
            return
        }
        if ($answer -cmatch '^[1-9]$' -and [int]$answer -le $Options.Count) {
            return ([int]$answer - 1)
        }
        Write-Caution 'Enter one of the listed choices.'
    }
}

function Confirm-SettingsChange {
    param([switch]$Yes)

    if ($Yes) { return $true }
    Assert-PromptTerminal 'Use -Yes to apply without prompting.'
    # The menu and confirmation use the same console key queue, with no line buffer.
    while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) }
    [Console]::Error.WriteLine()

    while ($true) {
        $answer = Read-TerminalAnswer 'Apply changes? [y/N] '
        if ($answer -in @('y', 'yes')) { return $true }
        if ($answer -in @('', 'n', 'no')) {
            Write-Outcome 'Cancelled' 'No settings changed.' -StandardError
            return $false
        }
        Write-Caution 'Enter y or n.'
    }
}

function Assert-PowerShellVersion {
    if ($PSVersionTable.PSVersion.Major -lt 7) {
        throw 'PowerShell 7 or newer is required. Run this script using pwsh.'
    }
}

function Resolve-FilePath {
    param([string]$Path)
    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Resolve-TerminalSettingsPath {
    param([string]$Path, [switch]$Optional)

    if ($Path) { return Resolve-FilePath -Path $Path }
    foreach ($relativePath in @(
        'Packages\Microsoft.WindowsTerminal_8wekyb3d8bbwe\LocalState\settings.json',
        'Packages\Microsoft.WindowsTerminalPreview_8wekyb3d8bbwe\LocalState\settings.json',
        'Microsoft\Windows Terminal\settings.json'
    )) {
        $candidate = Join-Path $env:LOCALAPPDATA $relativePath
        if ((Test-Path -LiteralPath $candidate) -or (Test-Path -LiteralPath "$candidate.dotfiles.bak")) {
            return $candidate
        }
    }
    if (-not $Optional) {
        throw 'Windows Terminal settings were not found. Open Windows Terminal once, or supply -SettingsPath.'
    }
}

function Read-Settings {
    param([string]$Path)

    $settings = Get-Content -LiteralPath $Path -Raw | ConvertFrom-Json -AsHashtable -Depth 100
    if ($settings -isnot [System.Collections.IDictionary]) { throw "Expected a JSON object in $Path." }
    return $settings
}

function Get-SettingsObject {
    param([System.Collections.IDictionary]$Object, [string]$Name)

    if ($null -eq $Object) { throw "Cannot set '$Name' on an invalid settings object." }
    if ($null -eq $Object[$Name]) { $Object[$Name] = @{} }
    if ($Object[$Name] -isnot [System.Collections.IDictionary]) { throw "Settings property '$Name' must be an object." }
    return $Object[$Name]
}

function Write-AtomicFile {
    param([string]$Path, [AllowEmptyCollection()][byte[]]$Bytes)

    $absolutePath = Resolve-FilePath -Path $Path
    $directory = [System.IO.Path]::GetDirectoryName($absolutePath)
    [System.IO.Directory]::CreateDirectory($directory) | Out-Null
    $temporaryPath = Join-Path $directory ([System.IO.Path]::GetRandomFileName())
    try {
        [System.IO.File]::WriteAllBytes($temporaryPath, $Bytes)
        if ([System.IO.File]::Exists($absolutePath)) {
            [System.IO.File]::Replace($temporaryPath, $absolutePath, [System.Management.Automation.Language.NullString]::Value)
        } else {
            [System.IO.File]::Move($temporaryPath, $absolutePath)
        }
    } finally {
        if ([System.IO.File]::Exists($temporaryPath)) { [System.IO.File]::Delete($temporaryPath) }
    }
}

function Write-AtomicText {
    param([string]$Path, [AllowEmptyString()][string]$Content)
    Write-AtomicFile -Path $Path -Bytes ([System.Text.UTF8Encoding]::new($false).GetBytes($Content))
}

function Save-OriginalFile {
    param([string]$Path, [switch]$AllowMissing)

    $Path = Resolve-FilePath -Path $Path
    $backupPath = "$Path.dotfiles.bak"
    $missingPath = "$Path.dotfiles.absent"
    foreach ($snapshotPath in @($backupPath, $missingPath)) {
        if ((Test-Path -LiteralPath $snapshotPath) -and -not (Test-Path -LiteralPath $snapshotPath -PathType Leaf)) {
            throw "Snapshot path is not a file: $snapshotPath"
        }
    }
    if ((Test-Path -LiteralPath $backupPath) -or (Test-Path -LiteralPath $missingPath)) {
        Write-Detail 'Keeping the original configuration snapshot'
        return
    }
    if (Test-Path -LiteralPath $Path -PathType Leaf) {
        [System.IO.File]::Copy([System.IO.Path]::GetFullPath($Path), [System.IO.Path]::GetFullPath($backupPath), $false)
        Write-Detail "Saved original configuration: $backupPath"
    } elseif ($AllowMissing) {
        Write-AtomicText -Path $missingPath -Content ''
    } else {
        throw "Cannot back up missing file: $Path"
    }
}

function Restore-OriginalFile {
    param([string]$Path)

    $Path = Resolve-FilePath -Path $Path
    $backupPath = "$Path.dotfiles.bak"
    $missingPath = "$Path.dotfiles.absent"
    if (Test-Path -LiteralPath $backupPath -PathType Leaf) {
        Write-AtomicFile -Path $Path -Bytes ([System.IO.File]::ReadAllBytes([System.IO.Path]::GetFullPath($backupPath)))
    } elseif (Test-Path -LiteralPath $missingPath -PathType Leaf) {
        if (Test-Path -LiteralPath $Path -PathType Leaf) { Remove-Item -LiteralPath $Path }
    } else {
        throw "No original configuration snapshot exists for $Path."
    }
    Write-Detail "Restored $Path"
}

function Invoke-CheckedCommand {
    param([string]$Command, [string[]]$Arguments)

    $global:LASTEXITCODE = 0
    & $Command @Arguments
    if ($global:LASTEXITCODE -ne 0) { throw "$Command failed with exit code $global:LASTEXITCODE." }
}
