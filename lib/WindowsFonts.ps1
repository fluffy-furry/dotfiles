function Get-UserFontDirectory {
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT -or [Environment]::OSVersion.Version.Build -lt 17763) {
        throw 'Per-user fonts require Windows 10 version 1809 or newer.'
    }

    return Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'
}

function Open-UserFontRegistry {
    return [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey('Software\Microsoft\Windows NT\CurrentVersion\Fonts')
}

function Install-UserFontSet {
    param([object[]]$Files, [string]$Directory)

    $registry = Open-UserFontRegistry
    $changes = @()
    $created = @()
    $registered = @()

    try {
        foreach ($file in $Files) {
            $path = Join-Path $Directory ([IO.Path]::GetFileName($file.Source))
            $existing = $registry.GetValue($file.Name)
            if ($null -ne $existing -and $existing -ne $path) {
                throw "Already registered elsewhere: $($file.Name) at $existing. No fonts were replaced."
            }

            $present = [IO.File]::Exists($path)
            if ($present) {
                $sourceHash = (Get-FileHash -LiteralPath $file.Source -Algorithm SHA256).Hash
                if ((Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash -ne $sourceHash) {
                    throw "Refusing to replace a different font at $path. Uninstall that version first."
                }
                if ($null -ne $existing) { continue }
            }

            $changes += @{
                Path = $path
                Name = $file.Name
                Source = $file.Source
                Copy = -not $present
                Register = $null -eq $existing
            }
        }

        if (-not $changes.Count) { return }
        [void][IO.Directory]::CreateDirectory($Directory)

        foreach ($change in $changes) {
            if ($change.Copy) {
                [IO.File]::Copy($change.Source, $change.Path, $false)
                $created += $change.Path
            }
            if ($change.Register) {
                $registry.SetValue($change.Name, $change.Path, [Microsoft.Win32.RegistryValueKind]::String)
                $registered += $change
            }
        }
    } catch {
        # A repair may reuse either half of an existing installation. Undo only our own writes.
        foreach ($change in $registered) {
            if ($registry.GetValue($change.Name) -eq $change.Path) {
                $registry.DeleteValue($change.Name, $false)
            }
        }
        foreach ($path in $created) {
            [IO.File]::Delete($path)
        }
        throw
    } finally {
        $registry.Dispose()
    }

    return $changes.Path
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
