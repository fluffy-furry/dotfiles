# A receipt is scoped to one independently resolved target. It never supplies a path to edit.
$localData = if ($env:LOCALAPPDATA) { $env:LOCALAPPDATA } else { Join-Path $HOME '.local/share' }
$script:StateDirectory = Join-Path $localData 'dotfiles/records'

function Get-Digest {
    param($Value)

    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        if ($Value -is [string]) { $Value = [Text.Encoding]::UTF8.GetBytes($Value) }
        return [BitConverter]::ToString($sha.ComputeHash($Value)).Replace('-', '')
    } finally {
        $sha.Dispose()
    }
}

function Assert-PlainPath {
    param([string]$Path)

    # Check the parents too, including junctions and dangling symbolic links.
    for ($part = $Path; $part; $part = [IO.Path]::GetDirectoryName($part)) {
        try {
            $attributes = [IO.File]::GetAttributes($part)
        } catch [IO.FileNotFoundException], [IO.DirectoryNotFoundException] {
            continue
        }
        if ($attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Protected linked path: $part"
        }
    }
}

function Get-FileIdentity {
    param([IO.FileStream]$Stream)

    # File IDs survive edits, unlike timestamps. A byte-identical replacement is not ours.
    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) {
        if (-not ('Dotfiles.FileId' -as [type])) {
            Add-Type -Namespace Dotfiles -Name FileId -MemberDefinition @'
[DllImport("kernel32.dll", SetLastError = true)]
public static extern bool GetFileInformationByHandle(
    Microsoft.Win32.SafeHandles.SafeFileHandle file, [Out] uint[] info);
'@
        }
        $info = [uint32[]]::new(13)
        if (-not [Dotfiles.FileId]::GetFileInformationByHandle($Stream.SafeFileHandle, $info) -or
            $info[10] -ne 1 -or ($info[11] -eq 0 -and $info[12] -eq 0)) {
            throw "Protected hard link or unknown file identity: $($Stream.Name)"
        }
        return $info[7, 11, 12] -join ':'
    }

    $stat = (Get-Item -LiteralPath $Stream.Name -Force).UnixStat
    if ($stat.HardlinkCount -ne 1 -or $stat.ItemType -ne 'File') { throw "Protected file: $($Stream.Name)" }
    return "$($stat.DeviceId):$($stat.Inode)"
}

function Get-FileState {
    param([string]$Path)

    Assert-PlainPath $Path
    if ([IO.Directory]::Exists($Path)) { throw "Expected a file: $Path" }
    if (-not [IO.File]::Exists($Path)) { return @{ Path = $Path; Stamp = 'missing' } }

    $stream = [IO.File]::OpenRead($Path)
    try {
        $id = Get-FileIdentity $stream
        $hash = Get-Digest $stream
        return @{ Path = $Path; Id = $id; Hash = $hash; Stamp = "$id $hash" }
    } finally {
        $stream.Dispose()
    }
}

function Get-TargetKey {
    param([string]$Path)

    if ([Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT) { $Path = $Path.ToUpperInvariant() }
    return Get-Digest $Path
}

function Get-TrackedTarget {
    param([string]$Path, [string]$Kind)

    $path = Resolve-FilePath $Path
    $key = Get-TargetKey $path
    $file = Get-FileState $path
    $filename = if ($Kind -eq 'Profile') { "profile-$key.json" } else { "$key.json" }
    $receipt = Get-FileState (Join-Path $script:StateDirectory $filename)
    $record = $null
    if ($receipt.Id) {
        $record = Read-Settings $receipt.Path
        if ($record.Version -ne 1 -or $record.Kind -cne $Kind -or $record.Key -cne $key -or
            $record.Id -notmatch '^\d+:\d+(:\d+)?$' -or $record.Hash -notmatch '^[0-9A-F]{64}$') {
            throw "Invalid or conflicting setup record for $path."
        }
    }

    return @{
        Path = $path; Key = $key; Kind = $Kind
        File = $file; Receipt = $receipt; Record = $record
        Owned = $null -ne $record -and $record.Id -ceq $file.Id
        Exact = $null -ne $record -and $record.Id -ceq $file.Id -and $record.Hash -ceq $file.Hash
    }
}

function Assert-FileState {
    param($Expected)

    if ((Get-FileState $Expected.Path).Stamp -cne $Expected.Stamp) {
        throw "Changed after review: $($Expected.Path). Please try again."
    }
}

function Assert-Targets {
    param([object[]]$Targets)

    $seen = @{}
    foreach ($target in $Targets) {
        if (-not $target) { continue }
        if ($seen[$target.Key]) { throw "Conflicting setup targets: $($target.Path)" }
        $seen[$target.Key] = $true
        Assert-FileState $target.File
        Assert-FileState $target.Receipt
    }
}

# Stage on the same volume. Replace keeps the displaced file so a racing writer cannot
# silently lose an edit. On removal these originals stay in a named recovery directory.
function Publish-File {
    param($Original, [byte[]]$Bytes, [switch]$Delete)

    $path = $Original.Path
    $directory = [IO.Path]::GetDirectoryName($path)
    $temporary = Join-Path $directory ([IO.Path]::GetRandomFileName())
    $saved = $null
    $staged = $null
    Assert-FileState $Original
    if ($Original.Id) {
        $backup = Join-Path $directory $transaction.Folder
        Assert-PlainPath $backup
        [void][IO.Directory]::CreateDirectory($backup)
        $saved = Join-Path $backup ([IO.Path]::GetFileName($path))
        if ([IO.File]::Exists($saved)) { throw "Recovery file already exists: $saved" }
    } elseif ($Delete) {
        return $Original
    } else {
        [void][IO.Directory]::CreateDirectory($directory)
    }

    try {
        if (-not $Delete) {
            $stream = [IO.File]::Open($temporary, 'CreateNew', 'Write', 'None')
            try { $stream.Write($Bytes, 0, $Bytes.Length) } finally { $stream.Dispose() }
            $staged = Get-FileState $temporary
            if ($staged.Hash -cne (Get-Digest $Bytes)) { throw "Staged file changed: $path" }
        }

        Assert-FileState $Original
        if ($Delete) {
            [IO.File]::Move($path, $saved)
        } elseif ($saved) {
            [IO.File]::Replace($temporary, $path, $saved)
        } else {
            [IO.File]::Move($temporary, $path)
        }

        $published = if ($Delete) { 'missing' } else { $staged.Stamp }
        $transaction.Undo.Add(@{ Path = $path; Published = $published; Saved = $saved; Original = $Original.Stamp })
        if ($saved -and (Get-FileState $saved).Stamp -cne $Original.Stamp) { throw "Changed during setup: $path" }
        $current = Get-FileState $path
        if ($current.Stamp -cne $published) { throw "Changed during setup: $path" }
        return $current
    } finally {
        if ($staged -and [IO.File]::Exists($temporary) -and (Get-FileState $temporary).Stamp -ceq $staged.Stamp) {
            [IO.File]::Delete($temporary)
        }
    }
}

function Save-TrackedTarget {
    param($Target, $Record, [byte[]]$Bytes, [switch]$Delete)

    Assert-FileState $Target.Receipt
    Assert-FileState $Target.File
    $file = $Target.File
    if ($Delete -or $PSBoundParameters.ContainsKey('Bytes')) {
        $file = Publish-File $file $Bytes -Delete:$Delete
    }

    if ($null -eq $Record) {
        $null = Publish-File $Target.Receipt -Delete
    } else {
        $Record.Version = 1
        $Record.Key = $Target.Key
        $Record.Kind = $Target.Kind
        $Record.Id = $file.Id
        $Record.Hash = $file.Hash
        $json = ConvertTo-Json -InputObject $Record -Depth 100 -Compress
        $null = Publish-File $Target.Receipt ([Text.Encoding]::UTF8.GetBytes($json))
    }
    Assert-FileState $file
}

function Undo-Publication {
    param($Step)

    if ($Step.Registration) {
        Undo-FontRegistration $Step
        return
    }
    if ((Get-FileState $Step.Path).Stamp -cne $Step.Published) { throw "Changed during rollback: $($Step.Path)" }
    if ($Step.Published -eq 'missing') {
        [IO.File]::Move($Step.Saved, $Step.Path)
    } elseif ($Step.Saved) {
        [IO.File]::Replace($Step.Saved, $Step.Path, [Management.Automation.Language.NullString]::Value)
    } else {
        [IO.File]::Delete($Step.Path)
    }
}

function Invoke-ChangeSet {
    param([object[]]$Targets, [scriptblock]$Apply, [switch]$Removing)

    Assert-PlainPath $script:StateDirectory
    [void][IO.Directory]::CreateDirectory($script:StateDirectory)
    $lockPath = Join-Path $script:StateDirectory 'writer.lock'
    Assert-PlainPath $lockPath
    $lock = [IO.File]::Open($lockPath, 'OpenOrCreate', 'ReadWrite', 'None')
    $transaction = @{ Folder = '.dotfiles-recovery-' + [guid]::NewGuid(); Undo = [Collections.Generic.List[object]]::new() }
    $committed = $false
    try {
        Assert-Targets $Targets
        & $Apply
        $committed = $true
    } finally {
        try {
            if (-not $committed) {
                for ($i = $transaction.Undo.Count - 1; $i -ge 0; $i--) {
                    $step = $transaction.Undo[$i]
                    try { Undo-Publication $step } catch { Write-Caution "Rollback: $_ $($step.Saved)" }
                }
            }
            $folders = @{}
            foreach ($step in $transaction.Undo) {
                if (-not $step.Saved) { continue }
                $folders[[IO.Path]::GetDirectoryName($step.Saved)] = $true
                if ($committed -and -not $Removing) {
                    try {
                        if ((Get-FileState $step.Saved).Stamp -ceq $step.Original) { [IO.File]::Delete($step.Saved) }
                    } catch { Write-Caution "Kept original: $($step.Saved)" }
                }
            }
            foreach ($folder in $folders.Keys) {
                try { [IO.Directory]::Delete($folder, $false) } catch { Write-Detail "Recovery: $folder" }
            }
        } finally {
            $lock.Dispose()
        }
    }
}
