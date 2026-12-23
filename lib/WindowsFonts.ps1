function Get-UserFontDirectory {
    param([switch]$Inspect)

    if (-not $Inspect -and ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or [Environment]::OSVersion.Version.Build -lt 17763)) {
        throw 'Per-user fonts require Windows 10 version 1809 or newer.'
    }
    if (-not $env:LOCALAPPDATA -and $Inspect) { return }
    return Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'
}

function Open-UserFontRegistry {
    param([switch]$ReadOnly, [switch]$Create)

    $key = 'Software\Microsoft\Windows NT\CurrentVersion\Fonts'
    $user = [Microsoft.Win32.Registry]::CurrentUser
    if ($ReadOnly -and -not $user) { return }
    if ($Create) { return $user.CreateSubKey($key) }
    return $user.OpenSubKey($key, -not $ReadOnly)
}

function Get-FontRegistrations {
    $values = @{}
    $key = Open-UserFontRegistry -ReadOnly
    if ($key) {
        try {
            foreach ($name in $key.GetValueNames()) {
                $values[$name] = @{
                    Kind = [string]$key.GetValueKind($name)
                    Path = $key.GetValue($name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
                }
            }
        } finally { $key.Dispose() }
    }
    return $values
}

function Get-FontInventory {
    param([string]$Directory, [string[]]$Ids = $FontCatalog.Keys, $Terminal)

    $values = Get-FontRegistrations
    $result = @{ Directory = $Directory; Families = @{}; Styles = @(); Values = $values; CanRemove = $false }
    foreach ($id in $Ids) {
        $faces = @(Get-ManagedFields $Terminal Fonts $id)
        $stats = @{ Count = 0; Removable = 0; Protected = 0; Faces = $faces }
        foreach ($name in Get-FontFileNames $id) {
            if (-not $Directory) { continue }
            $path = Join-Path $Directory $name
            $style = @{ Id = $id; Path = $path }
            $result.Styles += $style
            try { $target = Get-TrackedTarget $path Font }
            catch {
                $stats.Protected++
                $style.Problem = "$_"
                continue
            }
            $style.Target = $target
            $record = $target.Record
            $registered = @($values.Keys | Where-Object { $values[$_].Path -eq $path })
            if (-not $target.File.Id -and -not $registered.Count) { continue }
            $valid = $target.File.Id -and (-not $record -or $target.Exact)
            if ($valid -and $registered.Count -and -not $target.Exact) {
                try {
                    $names = Read-FontNameTable $path
                    $format = if ($name.EndsWith('.otf')) { 'OpenType' } else { 'TrueType' }
                    $valid = $names.Family -ceq $FontCatalog[$id].Face -and "$($names.FullName) ($format)" -in $registered
                } catch { $valid = $false }
            }
            if ($valid -and $registered.Count) { $stats.Count++ }
            if (($target.Exact -or -not $target.File.Id) -and $record.Name) {
                $style.Name = $record.Name
                $registration = $values[$record.Name]
                $style.Unregister = $record.Register -and $record.Name -cin $registered -and
                    $registration.Kind -eq 'String' -and $registration.Path -ceq $path
                $shared = @($registered | Where-Object { $_ -cne $record.Name -or ($record.Register -and -not $style.Unregister) })
                $style.RemoveFile = $target.Exact -and $record.Copy -and -not $shared.Count
                $style.Removable = $style.Unregister -or $style.RemoveFile
            }
            if ($style.Removable) { $stats.Removable++ }
            if (($target.File.Id -and -not $style.RemoveFile) -or ($registered.Count -and -not $style.Unregister)) {
                $stats.Protected++
            }
        }
        $stats.Eligible = $stats.Removable -or $faces.Count
        if ($stats.Eligible) { $result.CanRemove = $true }
        $result.Families[$id] = $stats
    }
    return $result
}

function Set-FontRegistration {
    param($Key, [string]$Name, [string]$Path, [switch]$Remove, [switch]$Rollback)

    $value = $Key.GetValue($Name, $null, [Microsoft.Win32.RegistryValueOptions]::DoNotExpandEnvironmentNames)
    if ($Remove) {
        if ($value -cne $Path -or $Key.GetValueKind($Name) -ne [Microsoft.Win32.RegistryValueKind]::String) {
            throw "Changed registration: $Name"
        }
        $Key.DeleteValue($Name, $true)
    } else {
        if ($null -ne $value) { throw "Registration already exists: $Name" }
        $Key.SetValue($Name, $Path, [Microsoft.Win32.RegistryValueKind]::String)
    }
    if (-not $Rollback) {
        $transaction.Undo.Add(@{ Registration = $Name; Path = $Path; Added = -not $Remove })
    }
}

function Undo-FontRegistration {
    param($Step)

    $key = Open-UserFontRegistry
    try { Set-FontRegistration $key $Step.Registration $Step.Path -Remove:$Step.Added -Rollback }
    finally { if ($key) { $key.Dispose() } }
}

function Install-FontSelection {
    param($Inventory, [string[]]$Ids)

    $work = Join-Path ([IO.Path]::GetTempPath()) ('dotfiles-fonts-' + [guid]::NewGuid())
    [void][IO.Directory]::CreateDirectory($work)
    try {
        $changes = @(foreach ($id in $Ids) {
            foreach ($file in Get-FontFile $id $work) {
                $path = Join-Path $Inventory.Directory ([IO.Path]::GetFileName($file.Source))
                $style = $Inventory.Styles | Where-Object { $_.Id -eq $id -and $_.Path -eq $path }
                if (-not $style.Target) { throw "Unexpected or protected style: $path" }
                $target = $style.Target
                $existing = $Inventory.Values[$file.Name]
                if ($existing -and ($existing.Kind -ne 'String' -or $existing.Path -ne $path)) {
                    throw "Already registered elsewhere: $($file.Name)."
                }
                if ($target.File.Id -and $target.File.Hash -cne (Get-FileHash -LiteralPath $file.Source -Algorithm SHA256).Hash) {
                    throw "Refusing to replace a different font at $path."
                }
                if ($target.File.Id -and $existing) { continue }
                @{
                    Target = $target; Name = $file.Name; Source = $file.Source
                    Copy = -not $target.File.Id; Register = -not $existing
                    KeepRegistration = $style.Unregister -and $style.Name -ceq $file.Name
                }
            }
        })
        if (-not $changes.Count) { return }
        $values = Get-FontRegistrations
        foreach ($change in $changes) {
            Assert-FileState $change.Target.File
            if (-not (Test-SettingValue $values[$change.Name] $Inventory.Values[$change.Name])) {
                throw "Registration changed during setup: $($change.Name)"
            }
        }
        $key = Open-UserFontRegistry -Create
        try {
            foreach ($change in $changes) {
                $target = $change.Target
                $record = @{
                    Name = $change.Name
                    Copy = $change.Copy -or ($target.Exact -and $target.Record.Copy)
                    Register = $change.Register -or $change.KeepRegistration
                }
                if ($change.Copy) {
                    Save-TrackedTarget $target $record -Bytes ([IO.File]::ReadAllBytes($change.Source))
                } else {
                    Save-TrackedTarget $target $record
                }
                if ($change.Register) { Set-FontRegistration $key $change.Name $target.Path }
                $target.Path
            }
        } finally { $key.Dispose() }
    } finally {
        Remove-Item -LiteralPath $work -Recurse -Force
    }
}

function Remove-FontSelection {
    param($Inventory, [object[]]$Styles)

    $values = Get-FontRegistrations
    $key = if ($Styles.Unregister -contains $true) { Open-UserFontRegistry }
    try {
        foreach ($style in $Styles) {
            if (-not (Test-SettingValue $values[$style.Name] $Inventory.Values[$style.Name])) {
                throw "Registration changed after review: $($style.Name)"
            }
            if ($style.RemoveFile -and @($values.Keys | Where-Object {
                $_ -cne $style.Name -and $values[$_].Path -eq $style.Path
            }).Count) { throw "Font is now shared: $($style.Path)" }
            if ($style.Unregister) { Set-FontRegistration $key $style.Name $style.Path -Remove }
            Save-TrackedTarget $style.Target $null -Delete:$style.RemoveFile
        }
    } finally { if ($key) { $key.Dispose() } }
}

function Invoke-FontRefresh {
    param([string[]]$Paths)

    try {
        if (-not ('Dotfiles.Fonts' -as [type])) {
            Add-Type -Namespace Dotfiles -Name Fonts -MemberDefinition @'
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)]
public static extern int AddFontResourceEx(string path, uint flags, IntPtr reserved);

[DllImport("user32.dll", CharSet = CharSet.Unicode)]
public static extern IntPtr SendMessageTimeout(IntPtr window, uint message, UIntPtr wParam,
    IntPtr lParam, uint flags, uint timeout, IntPtr result);
'@
        }

        $failed = 0
        foreach ($path in $Paths) {
            if (-not [Dotfiles.Fonts]::AddFontResourceEx($path, 0, [IntPtr]::Zero)) {
                $failed++
            }
        }

        # Broadcast WM_FONTCHANGE with SMTO_ABORTIFHUNG so an unresponsive window can be skipped.
        $sent = [Dotfiles.Fonts]::SendMessageTimeout(
            [IntPtr]0xffff, 0x001D, [UIntPtr]::Zero, [IntPtr]::Zero, 2, 1000, [IntPtr]::Zero
        )
        if ($failed -or $sent -eq [IntPtr]::Zero) {
            throw 'Windows could not refresh all fonts in this session.'
        }
    } catch {
        Write-Caution "Fonts are registered. $($_.Exception.Message) Sign out and back in if needed."
    }
}
