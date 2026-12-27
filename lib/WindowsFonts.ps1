# Fonts of the current Windows user: a folder for the files and a registry key that lists them.

$script:FontKey = 'Software\Microsoft\Windows NT\CurrentVersion\Fonts'

function Get-FontFolder {
    return Join-Path $env:LOCALAPPDATA 'Microsoft\Windows\Fonts'
}

# Return the listed font files, keyed by name. Fonts for all users are read-only here.
function Read-FontRegistry {
    param([switch]$AllUsers)

    $root = if ($AllUsers) { [Microsoft.Win32.Registry]::LocalMachine } else { [Microsoft.Win32.Registry]::CurrentUser }
    $fonts = @{}
    $key = $root.OpenSubKey($FontKey)

    if (-not $key) {
        return $fonts
    }

    try {
        foreach ($name in $key.GetValueNames()) {
            $path = [string]$key.GetValue($name)

            # Fonts for all users are listed without a folder.
            if ($path -and -not [IO.Path]::IsPathRooted($path)) {
                $path = Join-Path $env:WINDIR "Fonts\$path"
            }

            $fonts[$name] = $path
        }
    } finally {
        $key.Dispose()
    }

    return $fonts
}

function Set-FontRegistry {
    param([string]$Name, [string]$Path)

    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($FontKey)

    try {
        $key.SetValue($Name, $Path)
    } finally {
        $key.Dispose()
    }
}

function Remove-FontRegistry {
    param([string]$Name)

    $key = [Microsoft.Win32.Registry]::CurrentUser.CreateSubKey($FontKey)

    try {
        $key.DeleteValue($Name, $false)
    } finally {
        $key.Dispose()
    }
}

function Import-FontApi {
    if ('Dotfiles.FontApi' -as [type]) {
        return
    }

    Add-Type -Namespace Dotfiles -Name FontApi -MemberDefinition @'
[DllImport("gdi32.dll", CharSet = CharSet.Unicode)]
public static extern int AddFontResourceEx(string path, uint flags, IntPtr reserved);

[DllImport("gdi32.dll", CharSet = CharSet.Unicode)]
public static extern bool RemoveFontResourceEx(string path, uint flags, IntPtr reserved);

[DllImport("user32.dll", CharSet = CharSet.Unicode)]
public static extern IntPtr SendMessageTimeout(
    IntPtr window, uint message, UIntPtr wParam, IntPtr lParam, uint flags, uint timeout, IntPtr result);
'@
}

# Make new fonts available without signing out.
function Enable-FontFiles {
    param([string[]]$Paths)

    Import-FontApi

    foreach ($path in $Paths) {
        $null = [Dotfiles.FontApi]::AddFontResourceEx($path, 0, [IntPtr]::Zero)
    }

    Send-FontChange
}

# Release the files, because Windows keeps loaded fonts locked.
function Disable-FontFiles {
    param([string[]]$Paths)

    Import-FontApi

    foreach ($path in $Paths) {
        $tries = 0

        # Every load has to be undone, so repeat until nothing is left.
        while ($tries -lt 20 -and [Dotfiles.FontApi]::RemoveFontResourceEx($path, 0, [IntPtr]::Zero)) {
            $tries++
        }
    }

    Send-FontChange
}

function Send-FontChange {
    $allWindows = [IntPtr]0xFFFF
    $fontChange = 0x001D
    $skipHungWindows = 2
    $milliseconds = 1000

    $null = [Dotfiles.FontApi]::SendMessageTimeout(
        $allWindows, $fontChange, [UIntPtr]::Zero, [IntPtr]::Zero, $skipHungWindows, $milliseconds, [IntPtr]::Zero
    )
}

# Compare the catalog with what is on this computer.
function Get-FontInventory {
    $folder = Get-FontFolder
    $userFonts = Read-FontRegistry
    $listed = @($userFonts.Values) + @((Read-FontRegistry -AllUsers).Values) | Where-Object { [IO.File]::Exists($_) }
    $listedFiles = @($listed | ForEach-Object { Split-Path $_ -Leaf })
    $inventory = [ordered]@{}

    foreach ($id in $Fonts.Keys) {
        $files = @(Get-FontFiles $id)
        $paths = @($files | ForEach-Object { Join-Path $folder $_ })

        $inventory[$id] = @{
            Installed = @($files | Where-Object { $_ -in $listedFiles }).Count
            Total = $files.Count

            # What removal would delete.
            Paths = @($paths | Where-Object { [IO.File]::Exists($_) })
            Names = @($userFonts.Keys | Where-Object { $userFonts[$_] -in $paths })
        }
    }

    return $inventory
}

function Install-FontPackage {
    param([object[]]$Files)

    $folder = Get-FontFolder
    $null = [IO.Directory]::CreateDirectory($folder)

    foreach ($file in $Files) {
        $path = Join-Path $folder $file.File

        # A font in use cannot be replaced, so leave it if it is the same one.
        if (-not (Test-SameFile $file.Source $path)) {
            try {
                [IO.File]::Copy($file.Source, $path, $true)
            } catch [IO.IOException], [UnauthorizedAccessException] {
                throw "$($file.File) is in use. Sign out and try again."
            }
        }

        Set-FontRegistry $file.Name $path
        $path
    }
}

function Test-SameFile {
    param([string]$Left, [string]$Right)

    if (-not [IO.File]::Exists($Right)) {
        return $false
    }

    return (Get-Hash ([IO.File]::ReadAllBytes($Left))) -eq (Get-Hash ([IO.File]::ReadAllBytes($Right)))
}

# Returns how many files Windows would not let go of.
function Remove-FontPackage {
    param([hashtable]$Entry)

    $locked = 0

    foreach ($name in $Entry.Names) {
        Remove-FontRegistry $name
    }

    foreach ($path in $Entry.Paths) {
        try {
            [IO.File]::Delete($path)
            Remove-Record $path Font
        } catch [IO.IOException], [UnauthorizedAccessException] {
            $locked++
        }
    }

    return $locked
}
