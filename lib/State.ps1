# Remember which files these scripts wrote, so removal leaves your own files alone.

$script:BackupSuffix = '.dotfiles-backup'

# .NET resolves relative paths against the folder PowerShell was started in.
function Get-FullPath {
    param([string]$Path)

    return $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
}

function Get-StateFolder {
    $base = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $HOME '.local/share' }

    return Join-Path $base 'dotfiles/records'
}

function Get-Hash {
    param([byte[]]$Bytes)

    $sha = [Security.Cryptography.SHA256]::Create()

    try {
        return [BitConverter]::ToString($sha.ComputeHash($Bytes)).Replace('-', '')
    } finally {
        $sha.Dispose()
    }
}

function Get-RecordPath {
    param([string]$Path, [string]$Kind)

    # Windows paths ignore case.
    if ([IO.Path]::DirectorySeparatorChar -eq '\') {
        $Path = $Path.ToUpperInvariant()
    }

    $name = "$(Get-Hash ([Text.Encoding]::UTF8.GetBytes($Path))).json"

    if ($Kind -eq 'Profile') {
        $name = "profile-$name"
    }

    return Join-Path (Get-StateFolder) $name
}

function Read-Record {
    param([string]$Path, [string]$Kind)

    $file = Get-RecordPath $Path $Kind

    if (-not [IO.File]::Exists($file)) {
        return
    }

    $record = Read-JsonFile $file

    if ($record.Kind -eq $Kind) {
        return $record
    }
}

function Save-Record {
    param([string]$Path, [string]$Kind, [hashtable]$Record)

    $Record.Version = 1
    $Record.Kind = $Kind

    $file = Get-RecordPath $Path $Kind
    $null = [IO.Directory]::CreateDirectory((Split-Path $file))
    [IO.File]::WriteAllText($file, (ConvertTo-JsonText $Record))
}

function Remove-Record {
    param([string]$Path, [string]$Kind)

    [IO.File]::Delete((Get-RecordPath $Path $Kind))
}

# True while the file still has the contents it was created with.
function Test-CreatedFile {
    param([string]$Path, [string]$Kind)

    if (-not [IO.File]::Exists($Path)) {
        return $false
    }

    $record = Read-Record $Path $Kind

    return $record -and $record.Hash -eq (Get-Hash ([IO.File]::ReadAllBytes($Path)))
}

# Write a whole file. Your own version is kept next to it as a backup.
function Save-CreatedFile {
    param([string]$Path, [string]$Kind, [byte[]]$Bytes)

    if ([IO.File]::Exists($Path) -and -not (Test-CreatedFile $Path $Kind)) {
        [IO.File]::Copy($Path, "$Path$BackupSuffix", $true)
    }

    $null = [IO.Directory]::CreateDirectory((Split-Path $Path))
    [IO.File]::WriteAllBytes($Path, $Bytes)

    Save-Record $Path $Kind @{ Hash = Get-Hash $Bytes }
    Write-Step $Path
}

function Remove-CreatedFile {
    param([string]$Path, [string]$Kind)

    $backup = "$Path$BackupSuffix"

    [IO.File]::Delete($Path)
    Remove-Record $Path $Kind

    if ([IO.File]::Exists($backup)) {
        [IO.File]::Move($backup, $Path)
        Write-Step $Path 'restored'
    } else {
        Write-Step $Path 'deleted'
    }
}

# Read text along with its encoding, so saving does not change the rest of the file.
function Read-TextFile {
    param([string]$Path)

    if (-not [IO.File]::Exists($Path)) {
        return @{ Text = ''; Encoding = [Text.UTF8Encoding]::new($false) }
    }

    try {
        return Read-EncodedText $Path ([Text.UTF8Encoding]::new($false, $true))
    } catch [Text.DecoderFallbackException] {
        # Latin-1 maps every byte to one character, so an old code page survives the round trip.
        return Read-EncodedText $Path ([Text.Encoding]::GetEncoding(28591))
    }
}

function Read-EncodedText {
    param([string]$Path, [Text.Encoding]$Encoding)

    $reader = [IO.StreamReader]::new($Path, $Encoding, $true)

    try {
        $text = $reader.ReadToEnd()

        return @{ Text = $text; Encoding = $reader.CurrentEncoding }
    } finally {
        $reader.Dispose()
    }
}

function Save-TextFile {
    param([string]$Path, [hashtable]$File)

    $null = [IO.Directory]::CreateDirectory((Split-Path $Path))
    [IO.File]::WriteAllText($Path, $File.Text, $File.Encoding)
}
