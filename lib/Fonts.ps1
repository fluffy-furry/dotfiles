# The fonts on offer, and how to unpack and check them.

. (Join-Path $PSScriptRoot 'Packages.ps1')
. (Join-Path $PSScriptRoot 'Download.ps1')

$sfMono = 'https://github.com/fluffy-flufff/SF-Mono-Nerd-Font/releases/download/v18.0d1e1-3.5.1'
$nerdFonts = 'https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1'

$weights = 'Regular', 'Italic', 'Bold', 'BoldItalic', 'Light', 'LightItalic', 'SemiBold', 'SemiBoldItalic'
$heavy = 'Medium', 'MediumItalic', 'Heavy', 'HeavyItalic'

# Face is the name Windows Terminal knows the font by.
$script:Fonts = [ordered]@{
    'jetbrains-mono' = @{
        Name = 'JetBrains Mono'
        Face = 'JetBrainsMono Nerd Font'
        Url = "$nerdFonts/JetBrainsMono.tar.xz"
        Sha256 = '04d5e8f903693f9dd13e16f867e994834e681eb3c72c0d337a770dcda09010cf'
        File = 'JetBrainsMonoNerdFont-{0}.ttf'
        Styles = $weights + @(
            'Medium', 'MediumItalic', 'ExtraBold', 'ExtraBoldItalic'
            'ExtraLight', 'ExtraLightItalic', 'Thin', 'ThinItalic'
        )
    }

    'cascadia-mono' = @{
        Name = 'Cascadia Mono'
        Face = 'CaskaydiaMono Nerd Font Mono'
        Url = "$nerdFonts/CascadiaMono.tar.xz"
        Sha256 = 'e4fe0248bbe2558e907d26b55ed287403972f946239a4ea3f7a8afd3365ad6ba'
        File = 'CaskaydiaMonoNerdFontMono-{0}.ttf'
        Styles = $weights + @('ExtraLight', 'ExtraLightItalic', 'SemiLight', 'SemiLightItalic')
    }

    'sf-mono' = @{
        Name = 'SF Mono'
        Face = 'SF Mono Nerd Font'
        Url = "$sfMono/SFMonoNerdFont.tar.xz"
        Sha256 = '8ac7af44827ff758571518dc883b1b58809079f2f54d14956ea6f43a8018a050'
        File = 'SFMonoNerdFont-{0}.otf'
        Styles = $weights + $heavy
    }

    'sf-mono-terminal' = @{
        Name = 'SF Mono Terminal'
        Face = 'SF Mono Terminal Nerd Font'
        Url = "$sfMono/SFMonoTerminalNerdFont.tar.xz"
        Sha256 = '6ece67c2c097843ec196547c420093b6ba8cd62acd75c293a23cf8a4dae8eeb6'
        File = 'SFMonoTerminalNerdFont-{0}.ttf'
        Styles = $weights + $heavy
    }
}

function Get-FontFiles {
    param([string]$Id)

    foreach ($style in $Fonts[$Id].Styles) {
        $Fonts[$Id].File -f $style
    }
}

# Turn "-Font a,b" or "-Font all" into a list of IDs.
function Resolve-FontIds {
    param([string[]]$Names)

    $ids = @($Names -split '[,;\s]+' | Where-Object { $_ } | ForEach-Object { $_.ToLowerInvariant() } | Select-Object -Unique)

    if ($ids -contains 'all') {
        return @($Fonts.Keys)
    }

    foreach ($id in $ids) {
        if (-not $Fonts.Contains($id)) {
            throw "Unknown font: $id. See -List."
        }
    }

    return $ids
}

# The archives use XZ. Windows has its own tar, but older versions of it cannot read them.
function Find-Unpacker {
    $tar = Join-Path $env:WINDIR 'System32/tar.exe'

    if ([IO.File]::Exists($tar) -and "$(& $tar --version)" -match 'liblzma') {
        return @{ Tool = 'tar'; Path = $tar }
    }

    foreach ($path in @(
        "$env:ProgramFiles\7-Zip\7z.exe"
        (Get-Command 7z.exe -CommandType Application -ErrorAction SilentlyContinue).Source
    )) {
        if ($path -and [IO.File]::Exists($path)) {
            return @{ Tool = '7-Zip'; Path = $path }
        }
    }
}

function Expand-FontArchive {
    param([hashtable]$Unpacker, [string]$Name, [string]$Archive, [string]$Folder, [string]$Pattern)

    if ($Unpacker.Tool -eq 'tar') {
        Invoke-Program $Name $Unpacker.Path @('-xf', $Archive, '-C', $Folder, "*$Pattern") -Silent

        return
    }

    # 7-Zip takes two passes: first the XZ layer, then the tar inside it.
    $inner = $Archive -replace '\.xz$', ''

    Invoke-Program $Name $Unpacker.Path @('e', '-y', "-o$(Split-Path $Archive)", $Archive) -Silent
    Invoke-Program $Name $Unpacker.Path @('e', '-y', '-r', "-o$Folder", $inner, $Pattern) -Silent
}

function Read-BigEndian {
    param([IO.BinaryReader]$Reader, [int]$Bytes)

    $value = 0

    for ($i = 0; $i -lt $Bytes; $i++) {
        $value = $value * 256 + $Reader.ReadByte()
    }

    return $value
}

# Find where the "name" table starts in a TrueType or OpenType file.
function Find-NameTable {
    param([IO.BinaryReader]$Reader)

    $Reader.BaseStream.Position = 4
    $tables = Read-BigEndian $Reader 2

    for ($i = 0; $i -lt $tables; $i++) {
        $Reader.BaseStream.Position = 12 + 16 * $i
        $tag = [Text.Encoding]::ASCII.GetString($Reader.ReadBytes(4))

        # Skip the checksum.
        $Reader.BaseStream.Position += 4

        if ($tag -eq 'name') {
            return Read-BigEndian $Reader 4
        }
    }

    throw 'This font has no name table.'
}

# Read the full name and the family of a font file.
function Read-FontName {
    param([string]$Path)

    $fullName = 4
    $family = 16
    $names = @{}
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))

    try {
        $table = Find-NameTable $reader

        # Skip the version.
        $reader.BaseStream.Position = $table + 2
        $count = Read-BigEndian $reader 2
        $strings = $table + (Read-BigEndian $reader 2)

        for ($i = 0; $i -lt $count; $i++) {
            $reader.BaseStream.Position = $table + 6 + 12 * $i

            $platform = Read-BigEndian $reader 2
            $null = Read-BigEndian $reader 2
            $language = Read-BigEndian $reader 2
            $id = Read-BigEndian $reader 2
            $length = Read-BigEndian $reader 2
            $offset = Read-BigEndian $reader 2

            # Only the US English names made for Windows.
            if ($platform -eq 3 -and $language -eq 0x0409 -and $id -in $fullName, $family) {
                $reader.BaseStream.Position = $strings + $offset
                $names[$id] = [Text.Encoding]::BigEndianUnicode.GetString($reader.ReadBytes($length))
            }
        }
    } finally {
        $reader.Dispose()
    }

    return @{ FullName = $names[$fullName]; Family = $names[$family] }
}

# Download, unpack and check one font. Returns its files and the names Windows lists them under.
function Get-FontPackage {
    param([string]$Id, [hashtable]$Unpacker, [string]$Work)

    $font = $Fonts[$Id]
    $folder = Join-Path $Work $Id
    $archive = Join-Path $Work "$Id.tar.xz"

    $null = [IO.Directory]::CreateDirectory($folder)
    Save-Download $font.Url $archive $font.Name

    if ((Get-Hash ([IO.File]::ReadAllBytes($archive))) -ne $font.Sha256) {
        throw "$($font.Name) checksum mismatch."
    }

    Expand-FontArchive $Unpacker $font.Name $archive $folder ($font.File -f '*')

    foreach ($file in Get-FontFiles $Id) {
        $source = Join-Path $folder $file

        if (-not [IO.File]::Exists($source)) {
            throw "$file is missing from the download."
        }

        $name = Read-FontName $source

        if ($name.Family -cne $font.Face) {
            throw "$file is not $($font.Face)."
        }

        $format = if ($file.EndsWith('.otf')) { 'OpenType' } else { 'TrueType' }

        @{ File = $file; Source = $source; Name = "$($name.FullName) ($format)" }
    }
}
