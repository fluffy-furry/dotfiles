$sfRelease = 'https://github.com/fluffy-flufff/SF-Mono-Nerd-Font/releases/download/v18.0d1e1-3.5.1'
$nerdRelease = 'https://github.com/ryanoasis/nerd-fonts/releases/download/v3.5.1'

$script:FontCatalog = [ordered]@{
    'sf-mono' = @{
        Label = 'SF Mono Nerd Font'
        Face = 'SF Mono Nerd Font'
        Uri = "$sfRelease/SFMonoNerdFont.tar.xz"
        Sha256 = '8ac7af44827ff758571518dc883b1b58809079f2f54d14956ea6f43a8018a050'
        Pattern = 'SFMonoNerdFont-*.otf'
        Styles = 12
    }

    'sf-mono-terminal' = @{
        Label = 'SF Mono Terminal Nerd Font'
        Face = 'SF Mono Terminal Nerd Font'
        Uri = "$sfRelease/SFMonoTerminalNerdFont.tar.xz"
        Sha256 = '6ece67c2c097843ec196547c420093b6ba8cd62acd75c293a23cf8a4dae8eeb6'
        Pattern = 'SFMonoTerminalNerdFont-*.ttf'
        Styles = 12
    }

    'jetbrains-mono' = @{
        Label = 'JetBrains Mono Nerd Font'
        Face = 'JetBrainsMono Nerd Font'
        Uri = "$nerdRelease/JetBrainsMono.tar.xz"
        Sha256 = '04d5e8f903693f9dd13e16f867e994834e681eb3c72c0d337a770dcda09010cf'
        Pattern = 'JetBrainsMonoNerdFont-*.ttf'
        Styles = 16
    }

    'cascadia-mono' = @{
        Label = 'Cascadia Mono Nerd Font'
        Face = 'CaskaydiaMono Nerd Font Mono'
        Uri = "$nerdRelease/CascadiaMono.tar.xz"
        Sha256 = 'e4fe0248bbe2558e907d26b55ed287403972f946239a4ea3f7a8afd3365ad6ba'
        Pattern = 'CaskaydiaMonoNerdFontMono-*.ttf'
        Styles = 12
    }
}

function Get-FontFileNames {
    param([string]$Id)

    $styles = @('Regular', 'Italic', 'Bold', 'BoldItalic', 'Light', 'LightItalic', 'SemiBold', 'SemiBoldItalic')
    switch ($Id) {
        'jetbrains-mono' { $styles += 'Medium', 'MediumItalic', 'ExtraBold', 'ExtraBoldItalic', 'ExtraLight', 'ExtraLightItalic', 'Thin', 'ThinItalic' }
        'cascadia-mono' { $styles += 'ExtraLight', 'ExtraLightItalic', 'SemiLight', 'SemiLightItalic' }
        default { $styles += 'Medium', 'MediumItalic', 'Heavy', 'HeavyItalic' }
    }
    foreach ($style in $styles) { $FontCatalog[$Id].Pattern.Replace('*', $style) }
}

function Resolve-FontSelection {
    param([string[]]$Font)

    $names = @(($Font -split '[,;]') | ForEach-Object { $_.Trim().ToLowerInvariant() } | Select-Object -Unique)
    if ($names.Count -eq 1 -and $names[0] -eq 'all') {
        return $FontCatalog.Keys
    }

    if (-not $names.Count -or @($names | Where-Object { -not $FontCatalog.Contains($_) }).Count) {
        throw "Unknown font selection '$($Font -join ', ')'. Use -List for font IDs or -Font all."
    }
    return $names
}

function New-FontMenu {
    param($Inventory, [switch]$Remove)

    $choices = [ordered]@{}
    foreach ($id in $FontCatalog.Keys) {
        if (-not $Remove -or $Inventory.Families[$id].Eligible) { $choices[$id] = $FontCatalog[$id].Label }
    }
    $title = if ($Remove) { 'Remove Nerd Fonts' } else { 'Nerd Fonts' }
    $families = New-MenuPage -Name Fonts -Title $title -Choices $choices -Multiple
    foreach ($item in $families.Items) {
        $stats = $Inventory.Families[$item.Name]
        $item.Detail = if ($Remove) { "$($stats.Removable) removable" } else { "$($stats.Count)/$($FontCatalog[$item.Name].Styles) styles" }
        if ($Remove -and $stats.Faces) { $item.Detail += ' + face' }
        if ($stats.Protected) { $item.Detail += "  $($stats.Protected) protected" }
    }
    if ($Remove) { return $families }

    $terminal = New-MenuPage -Name Terminal -Title 'Windows Terminal font'

    $terminal.Refresh = {
        param($page, $answers)

        # Keep the face by ID when the list shrinks. Never silently select a different face.
        $previous = if ($page.Items.Count) { $page.Items[$page.Index].Name }
        $page.Items = @(
            @{ Name = 'leave'; Title = 'Leave settings alone' }
            foreach ($id in $answers.Fonts) {
                @{ Name = $id; Title = $FontCatalog[$id].Face }
            }
        )
        $page.Index = [Math]::Max(0, [array]::IndexOf($page.Items.Name, $previous))
    }

    return $families, $terminal
}

function Expand-FontArchive {
    param([string]$Archive, [string]$Destination, [string]$Pattern)

    # Windows tar is bsdtar and detects XZ by its header. Some older builds lack the decoder.
    $candidates = Get-Command tar.exe -CommandType Application -ErrorAction SilentlyContinue
    foreach ($tar in $candidates) {
        try {
            Invoke-CheckedCommand $tar.Source @('-xf', $Archive, '-C', $Destination, $Pattern) | Out-Null
            return
        } catch {
            Write-Verbose "Cannot extract with $($tar.Source): $($_.Exception.Message)"
        }
    }

    $sevenZip = Get-Command 7z.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    $exe = if ($sevenZip) { $sevenZip.Source } else { Join-Path $env:ProgramFiles '7-Zip\7z.exe' }
    if (-not [IO.File]::Exists($exe)) {
        throw 'Cannot extract .tar.xz. Use Windows tar.exe with XZ support or install 7-Zip and retry.'
    }

    $folder = [IO.Path]::GetDirectoryName($Archive)
    $inner = Join-Path $folder ([IO.Path]::GetFileNameWithoutExtension($Archive))
    Invoke-CheckedCommand $exe @('e', '-y', "-o$folder", $Archive) | Out-Null
    # SF Mono stores its faces under ./ rather than at the root as seen by 7-Zip.
    Invoke-CheckedCommand $exe @('e', '-r', '-y', "-o$Destination", $inner, $Pattern) | Out-Null
}

function Read-FontUInt16 {
    param([IO.BinaryReader]$Reader)

    return 256 * $Reader.ReadByte() + $Reader.ReadByte()
}

function Read-FontNameTable {
    param([string]$Path)

    # Both OpenType and TrueType have a big-endian sfnt table directory. Windows uses
    # the full name (ID 4) for registration and the typographic family (ID 16) in Terminal.
    $reader = [IO.BinaryReader]::new([IO.File]::OpenRead($Path))
    try {
        $reader.BaseStream.Position = 4
        $tables = Read-FontUInt16 $reader
        $offset = 0
        for ($i = 0; $i -lt $tables; $i++) {
            $reader.BaseStream.Position = 12 + 16 * $i
            if ([Text.Encoding]::ASCII.GetString($reader.ReadBytes(4)) -eq 'name') {
                $reader.BaseStream.Position += 4
                $offset = [Net.IPAddress]::NetworkToHostOrder($reader.ReadInt32())
                break
            }
        }
        if (-not $offset) { throw "No name table in $Path." }

        $reader.BaseStream.Position = $offset + 2
        $records = Read-FontUInt16 $reader
        $strings = $offset + (Read-FontUInt16 $reader)
        $names = @{}

        for ($i = 0; $i -lt $records; $i++) {
            $reader.BaseStream.Position = $offset + 6 + 12 * $i
            if ((Read-FontUInt16 $reader) -ne 3) { continue }
            $reader.BaseStream.Position += 2
            if ((Read-FontUInt16 $reader) -ne 0x0409) { continue }

            $id = Read-FontUInt16 $reader
            if ($id -notin 4, 16) { continue }
            $length = Read-FontUInt16 $reader
            $reader.BaseStream.Position = $strings + (Read-FontUInt16 $reader)
            $names[$id] = [Text.Encoding]::BigEndianUnicode.GetString($reader.ReadBytes($length))
        }

        return @{ FullName = $names[4]; Family = $names[16] }
    } finally {
        $reader.Dispose()
    }
}

function Get-FontFile {
    param([string]$Id, [string]$Work)

    $family = $FontCatalog[$Id]
    $download = [IO.Directory]::CreateDirectory((Join-Path $Work "$Id-download"))
    $stage = [IO.Directory]::CreateDirectory((Join-Path $Work "$Id-stage"))
    $archive = Join-Path $download.FullName ([IO.Path]::GetFileName($family.Uri))

    Write-Step "Fetching $($family.Label)"
    $ProgressPreference = 'SilentlyContinue'
    Save-RemoteFile $family.Uri $archive -Timeout 180
    if ((Get-FileHash -LiteralPath $archive -Algorithm SHA256).Hash -ne $family.Sha256) {
        throw "SHA-256 mismatch for $($family.Label). The archive was not extracted."
    }

    Expand-FontArchive -Archive $archive -Destination $stage.FullName -Pattern $family.Pattern
    $files = @($stage.GetFiles($family.Pattern))
    if ($files.Count -ne $family.Styles -or -not ($files.Name -match '-Regular\.')) {
        throw "Incomplete set of fonts for $($family.Label)."
    }

    $seen = @{}
    foreach ($file in $files) {
        $names = Read-FontNameTable $file.FullName
        if ($names.Family -cne $family.Face -or -not $names.FullName -or $seen.ContainsKey($names.FullName)) {
            throw "Unexpected font family or duplicate style in $($file.Name)."
        }
        $seen[$names.FullName] = $true
        $format = if ($file.Extension -eq '.otf') { 'OpenType' } else { 'TrueType' }
        @{ Source = $file.FullName; Name = "$($names.FullName) ($format)" }
    }

    Write-Status $family.Face "$($files.Count) styles" Info
}
