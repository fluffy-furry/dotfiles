function Get-ActivePromptName {
    # Inspect the live function, not an inherited environment variable or a profile for the next shell.
    param([scriptblock]$Renderer = ${function:prompt})

    if (-not $renderer) { return 'None' }

    if ($renderer.Module) {
        switch ($renderer.Module.Name) {
            'starship'        { return 'Starship' }
            'oh-my-posh'      { return 'Oh My Posh' }
            'oh-my-posh-core' { return 'Oh My Posh' }
        }
    }

    $body = $renderer.Ast
    if ($body -is [Management.Automation.Language.FunctionDefinitionAst]) { $body = $body.Body }
    $commands = $body.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $false)
    foreach ($command in $commands) {
        $name = $command.GetCommandName()
        if ($name -in 'Get-PoshPrompt', 'Get-PoshStreamingPrompt' -or
            $command.CommandElements[0].Extent.Text -eq '$global:_ompPromptFunction') {
            return 'Oh My Posh'
        }
        if ($name -match '(^|[\\/])starship(\.exe)?$' -and $command.CommandElements.Count -gt 1 -and
            $command.CommandElements[1] -is [Management.Automation.Language.StringConstantExpressionAst] -and
            $command.CommandElements[1].Value -eq 'prompt') {
            return 'Starship'
        }
    }

    $stock = '"PS $($executionContext.SessionState.Path.CurrentLocation)$(''>'' * ($nestedPromptLevel + 1)) "'
    if ($body.EndBlock -and $body.EndBlock.Statements.Count -eq 1 -and
        $body.EndBlock.Statements[0].Extent.Text -eq $stock) {
        return 'PowerShell'
    }
    return 'Custom'
}

function Find-OtherShell {
    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        $candidates = @(
            "$env:ProgramFiles\PowerShell\7\pwsh.exe"
            "$env:LOCALAPPDATA\Programs\PowerShell\7\pwsh.exe"
            (Get-Command pwsh.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -ExpandProperty Source)
        )
    } elseif ($env:WINDIR) {
        $candidates = @(Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe')
    }

    foreach ($path in $candidates) {
        if ($path -and (Test-Path -LiteralPath $path -PathType Leaf)) { return $path }
    }
}

function Get-ProfilePage {
    if ($env:OS -ne 'Windows_NT') { return }
    $documents = [Environment]::GetFolderPath('MyDocuments')
    if (-not $documents -or -not (Find-OtherShell)) { return }

    if ($PSVersionTable.PSEdition -eq 'Desktop') {
        $current = 'Windows PowerShell 5.1'
        $other = 'PowerShell 7'
        $folder = 'PowerShell'
    } else {
        $current = 'PowerShell 7'
        $other = 'Windows PowerShell 5.1'
        $folder = 'WindowsPowerShell'
    }

    $choices = [ordered]@{}
    $choices[$PROFILE] = "$current (current shell)"
    $choices[(Join-Path $documents "$folder\Microsoft.PowerShell_profile.ps1")] = $other
    New-MenuPage -Name Profile -Title 'Target profile' -Choices $choices
}

function Find-PromptProgram {
    param([string]$Name)

    $command = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($command) {
        $call = if ($Name -eq 'starship') { '&starship' } else { $Name }
        return @{ Path = $command.Source; Call = $call }
    }

    # A new WinGet installation may not be on PATH, even in the next session.
    $candidates = @(
        "$env:LOCALAPPDATA\Microsoft\WinGet\Links\$Name.exe",
        "$env:LOCALAPPDATA\Programs\$Name\bin\$Name.exe",
        "$env:ProgramFiles\$Name\bin\$Name.exe"
    )
    foreach ($path in $candidates) {
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            return @{ Path = $path; Call = '& ' + (ConvertTo-PowerShellLiteral $path) }
        }
    }
}

function Install-PromptProgram {
    param([string]$Name, [string]$Package, [switch]$UserScope)

    $winget = Get-Command winget.exe -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $winget) {
        throw "WinGet was not found. Install $Name, then rerun this script."
    }

    $arguments = @('install', '--id', $Package, '--exact', '--source', 'winget')
    if ($UserScope) {
        $arguments += @('--scope', 'user')
    }

    Write-Step "Installing $Name with WinGet"
    Invoke-CheckedCommand $winget.Source $arguments
}

function Get-PromptUpdate {
    param([string]$Path, [string]$Loader, $Undo, [switch]$OtherShell)

    # A 5.1 parser cannot validate a 7.x profile. Only load this library in the other shell.
    if ($OtherShell) {
        $shell = Find-OtherShell
        if (-not $shell) { throw 'The selected PowerShell installation is no longer available.' }

        $update = & $shell -NoLogo -NoProfile -NonInteractive -Command {
            param($library, $target, $command, $remove)
            $ErrorActionPreference = 'Stop'
            try {
                . $library
                Get-PromptUpdate $target $command $remove
            } catch {
                [pscustomobject]@{ Failure = $_.Exception.Message }
            }
        } -Args $PSCommandPath, $Path, $Loader, $Undo

        if ($update.Failure) { throw $update.Failure }
        if ($LASTEXITCODE -ne 0 -or $update.Path -cne $Path) {
            throw "The selected shell could not validate $Path. No profile changes were written."
        }
        return $update
    }

    $encoding = [Text.UTF8Encoding]::new($false, $true)
    $text = ''
    if (Test-Path -LiteralPath $Path) {
        $reader = [IO.StreamReader]::new($Path, $encoding, $true)
        try {
            $text = $reader.ReadToEnd()
            $encoding = $reader.CurrentEncoding
        } finally {
            $reader.Dispose()
        }
    }

    # Only replace complete top-level commands, not examples in strings, comments or functions.
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseInput($text, [ref]$null, [ref]$errors)
    if ($errors.Count) {
        throw "Cannot safely edit ${Path}: $($errors[0].Message)"
    }

    $quotedPath = "&\s*'(?:[^']|'')*[\\/]"
    $posh = "(?:oh-my-posh(?:\.exe)?|${quotedPath}oh-my-posh\.exe')"
    $starship = "(?:&?\s*starship(?:\.exe)?|${quotedPath}starship\.exe')"
    $poshPattern = "^$posh\s+init\s+(?:pwsh|powershell)(?:\s+--config\s+'(?:[^']|'')*')?\s*\|\s*Invoke-Expression$"
    $starshipPattern = "^Invoke-Expression\s*\(\s*$starship\s+init\s+powershell(?:\s*\|\s*Out-String)?\s*\)$"
    $loaders = @($ast.EndBlock.Statements | Where-Object {
        $_.Extent.Text -match $poshPattern -or $_.Extent.Text -match $starshipPattern
    })

    $initializers = $ast.FindAll({
        param($node)
        $node -is [Management.Automation.Language.CommandAst] -and
            $node.GetCommandName() -match '(^|[\\/])(oh-my-posh|starship)(\.exe)?$' -and
            $node.CommandElements.Count -gt 1 -and $node.CommandElements[1].Value -eq 'init'
    }, $true)

    if ($initializers.Count -ne $loaders.Count -or $loaders.Count -gt 1) {
        throw "Custom or ambiguous prompt initialization in $Path. Review it before changing prompts."
    }
    $span = if ($loaders.Count) { $loaders[0].Extent }
    $current = [string]$span.Text
    $owner = if ($current -match $starshipPattern) { 'Starship' } elseif ($current) { 'OhMyPosh' }
    if (-not $Loader -and -not $Undo) {
        return [pscustomobject]@{ Path = $Path; Loader = $current; Owner = $owner }
    }

    $updated = $text
    $placement = 'replaced'
    if ($Undo) {
        if (-not $current -or $current -cne $Undo.Loader) { throw "Prompt loader changed in $Path." }
        $previous = [string]$Undo.Previous
        if ($previous -and $previous -notmatch $poshPattern -and $previous -notmatch $starshipPattern) {
            throw 'Invalid original loader record.'
        }
        $start = $span.StartOffset
        $end = $span.EndOffset
        if (-not $previous) {
            $suffix = $text.Substring($end)
            if ($suffix -match '^\r?\n') { $end += $Matches[0].Length }
            if ($Undo.Placement -eq 'joined' -and $end -eq $text.Length -and $text.Substring(0, $start) -match '\r?\n\z') {
                $start -= $Matches[0].Length
            }
        }
        $updated = $text.Remove($start, $end - $start).Insert($start, $previous)
    } elseif ($span) {
        $updated = $text.Remove($span.StartOffset, $span.EndOffset - $span.StartOffset).Insert($span.StartOffset, $Loader)
    } else {
        $placement = if ([IO.File]::Exists($Path)) { 'appended' } else { 'created' }
        $newline = if ($text.Contains("`r`n")) { "`r`n" } elseif ($text.Contains("`n")) { "`n" } else { [Environment]::NewLine }
        if ($text.Length -and -not $text.EndsWith("`n")) {
            $placement = 'joined'
            $updated += $newline
        }
        $updated += $Loader + $newline
    }

    $null = [Management.Automation.Language.Parser]::ParseInput($updated, [ref]$null, [ref]$errors)
    if ($errors.Count) {
        throw "The proposed loader would make $Path invalid. No profile changes were written."
    }

    # A BOM keeps non-ASCII paths readable by Windows PowerShell 5.1.
    $addedBom = $false
    if ($encoding.CodePage -eq 65001) {
        if ($Undo.AddedBom) {
            $encoding = [Text.UTF8Encoding]::new($false)
        } elseif (-not $Undo -and $updated -match '[^\x00-\x7F]' -and -not $encoding.GetPreamble().Length) {
            $encoding = [Text.UTF8Encoding]::new($true)
            $addedBom = $true
        }
    }

    # Byte arrays, unlike an Encoding object, survive PowerShell's cross-process serialization.
    return [pscustomobject]@{
        Path = $Path; Previous = $current; Placement = $placement; AddedBom = $addedBom
        Delete = $Undo.Placement -eq 'created' -and -not $updated.Length
        Changed = $updated -cne $text
        Bytes = [byte[]]($encoding.GetPreamble() + $encoding.GetBytes($updated))
    }
}

function Write-ProfileHint {
    param([string]$Path)

    if ($env:OS -eq 'Windows_NT' -and $Path -eq $PROFILE) {
        # A process-only override expires when this session closes.
        $policy = 'Restricted'
        foreach ($scope in @('MachinePolicy', 'UserPolicy', 'CurrentUser', 'LocalMachine')) {
            $setting = Get-ExecutionPolicy -Scope $scope
            if ($setting -ne 'Undefined') {
                $policy = $setting
                break
            }
        }
        if ($policy -in @('Restricted', 'AllSigned')) {
            Write-Caution "Execution policy ($policy) may block this profile in a new session."
            return
        }
    }

    Write-Detail 'Open a new session of the target shell to load your prompt.'
}

function Test-SharedPreset {
    param($Asset, $Target)

    # A different profile may still load the same preset. Never follow a path from a receipt.
    foreach ($file in Get-ChildItem -LiteralPath $script:StateDirectory -Filter 'profile-*.json' -File -Force) {
        if ($file.FullName -eq $Target.Receipt.Path) { continue }
        $null = Get-FileState $file.FullName
        if ((Read-Settings $file.FullName).Asset -eq $Asset.Key) { return $true }
    }
    return $false
}

function Get-PromptInventory {
    param(
        [string]$Owner, [string]$ProfilePath, [Collections.IDictionary]$Paths,
        [switch]$AllProfiles, [string]$TerminalPath
    )

    $info = @{ Owner = $Owner; Assets = [ordered]@{}; Profiles = [ordered]@{} }
    if ($Owner -eq 'Starship') {
        $info.Title = 'Starship'
        $info.Program = Find-PromptProgram 'starship'
    } else {
        $info.Title = 'Oh My Posh'
        $info.Program = Find-PromptProgram 'oh-my-posh'
    }
    foreach ($id in $Paths.Keys) {
        $asset = @{ Path = $Paths[$id]; State = 'absent' }
        try {
            $asset.Target = Get-TrackedTarget $asset.Path $Owner
            if ($asset.Target.Exact) { $asset.State = 'managed' }
            elseif ($asset.Target.File.Id -and $asset.Target.Record) { $asset.State = 'edited or replaced' }
            elseif ($asset.Target.File.Id) { $asset.State = 'personal' }
        } catch {
            $asset.State = 'protected'
            $asset.Problem = "$_"
        }
        $info.Assets[$id] = $asset
    }
    if ($TerminalPath) {
        try { $info.Terminal = Open-SettingsDocument $TerminalPath }
        catch { $info.TerminalProblem = "$_" }
    }

    if ($AllProfiles) { $info.ProfilePage = Get-ProfilePage }
    $choices = $info.ProfilePage.Items
    if (-not $choices) { $choices = @(@{ Name = $ProfilePath; Title = 'PowerShell' }) }
    foreach ($choice in $choices) {
        $path = Resolve-FilePath $choice.Name
        $item = @{ Path = $path; Title = $choice.Title; OtherShell = $AllProfiles -and $path -ne $PROFILE }
        try {
            $item.Target = Get-TrackedTarget $path Profile
            $item.Live = Get-PromptUpdate $path -OtherShell:($item.OtherShell -and -not $Status)
            $item.Managed = $item.Target.Owned -and $item.Live.Loader -and
                $item.Target.Record.Loader -ceq $item.Live.Loader -and $item.Target.Record.Owner -eq $item.Live.Owner
            $item.UndoLoader = $item.Managed -and $item.Live.Owner -eq $Owner
            if ($item.Target.Record -and $item.Target.File.Id -and -not $item.Managed) {
                $item.Problem = "Edited or replaced profile: $path"
            }
        } catch {
            $item.Problem = "$_"
        }

        $key = Get-TargetKey $path
        $item.Assets = @(foreach ($asset in $info.Assets.Values) {
            if ($asset.Target.Exact -and ($asset.Target.Record.Profile -eq $key -or
                ($item.UndoLoader -and $item.Target.Record.Asset -eq $asset.Target.Key)) -and
                -not (Test-SharedPreset $asset.Target $item.Target)) { $asset.Target }
        })
        $item.Fields = @(Get-ManagedFields $info.Terminal $Owner -Group $key)
        $item.CanRemove = $item.UndoLoader -or $item.Assets.Count -or $item.Fields.Count
        $info.Profiles[$path] = $item
    }
    return $info
}

function Show-PromptStatus {
    param($Info)

    $enabled = @($Info.Profiles.Values | Where-Object { $_.Live.Owner -eq $Info.Owner })
    $assets = @($Info.Assets.Values | Where-Object { $_.State -ne 'absent' })
    $summary = 'Not installed'
    if ($Info.Program) { $summary = 'Binary only' }
    if ($assets.Count) { $summary = 'Preset only' }
    if ($enabled.Count) {
        $summary = if ($enabled.UndoLoader -contains $true) { 'Profile enabled' } else { 'Existing loader' }
        if (-not $Info.Program) { $summary += ', binary missing' }
    }
    if ($Info.Profiles.Values.Problem -or $assets.State -match 'personal|protected|edited') { $summary += ', protected' }
    $summary
    $binary = if ($Info.Program) { $Info.Program.Path } else { 'not found' }
    "  Binary: $binary"
    "  Active prompt: $(Get-ActivePromptName)"
    foreach ($item in $Info.Profiles.Values) {
        $state = if ($item.Problem) { 'protected' } elseif ($item.UndoLoader) { 'managed' }
            elseif ($item.Live.Owner) { "existing $($item.Live.Owner)" } else { 'absent' }
        "  Profile: $($item.Path) ($state)"
        if ($item.Fields.Count) { "  Terminal: $($item.Fields.Count) managed font fields" }
        if ($item.CanRemove) { "  Removable: $([int]$item.UndoLoader) loader, $($item.Assets.Count) presets" }
    }
    foreach ($asset in $Info.Assets.Values) {
        if ($asset.State -ne 'absent' -or $Info.Owner -eq 'Starship') { "  Config: $($asset.Path) ($($asset.State))" }
    }
}

function New-PromptPicker {
    param($Info, [object[]]$Pages)

    $profiles = [ordered]@{}
    foreach ($item in $Info.Profiles.Values) {
        if ($item.CanRemove) { $profiles[$item.Path] = $item.Title }
    }
    $undo = @(
        if ($profiles.Count -gt 1) { New-MenuPage UndoProfile 'Remove from profile' $profiles }
    )
    $configure = @(
        if ($Info.ProfilePage) { $Info.ProfilePage }
        $Pages
    )
    New-SetupPicker $Info.Title $configure $undo -CanRemove:($profiles.Count -gt 0) -InstallTitle "Configure $($Info.Title)"
}

function Get-PromptSelection {
    param($Info, $Picker)

    if ($Picker.Removing) {
        if ($Picker.Answers.UndoProfile) { return $Info.Profiles[$Picker.Answers.UndoProfile] }
        return $Info.Profiles.Values | Where-Object { $_.CanRemove } | Select-Object -First 1
    }
    if ($Picker.Answers.Profile) { return $Info.Profiles[$Picker.Answers.Profile] }
    return $Info.Profiles.Values | Select-Object -First 1
}

function Write-PromptRemoval {
    param($Info, $Selection)

    if ($Selection.UndoLoader) { Write-Field 'Undo loader' $Selection.Path }
    elseif ($Selection.Problem -or $Selection.Live.Loader) { Write-Field 'Keep profile' $Selection.Path }
    foreach ($asset in $Selection.Assets) { Write-Field 'Remove file' $asset.Path }
    if ($Selection.Fields.Count) { Write-Field 'Undo font' $Info.Terminal.Target.Path }
    Write-Field 'Keep' 'Programs, fonts, shared and edited files'
}

function Invoke-PromptRemoval {
    param($Info, $Selection)

    $checked = @(
        if ($Selection.UndoLoader) { $Selection.Target }
        $Selection.Assets
        if ($Selection.Fields.Count) { $Info.Terminal.Target }
    )
    Invoke-ChangeSet $checked {
        foreach ($asset in $Selection.Assets) {
            if (Test-SharedPreset $asset $Selection.Target) { throw "Preset now shared: $($asset.Path)" }
        }
        if ($Selection.UndoLoader) {
            $undo = Get-PromptUpdate $Selection.Path -Undo $Selection.Target.Record -OtherShell:$Selection.OtherShell
            Save-TrackedTarget $Selection.Target $null -Bytes $undo.Bytes -Delete:$undo.Delete
        }
        if ($Selection.Fields.Count) {
            Remove-ManagedFields $Info.Terminal $Selection.Fields
            Save-SettingsDocument $Info.Terminal
        }
        foreach ($asset in $Selection.Assets) { Save-TrackedTarget $asset $null -Delete }
    } -Removing
    Write-Summary "Removed $($Info.Title) setup"
}

function Save-PromptSetup {
    param($Info, $Selection, [string]$Loader, $Asset, [string]$Content)

    $target = $Selection.Target
    $update = Get-PromptUpdate $target.Path $Loader -OtherShell:$Selection.OtherShell
    if ($Content) {
        $bytes = [Text.Encoding]::UTF8.GetBytes($Content)
        if ($Asset.Target.File.Hash -cne (Get-Digest $bytes)) {
            if ($Asset.State -notin 'managed', 'absent') { throw "Protected config: $($Asset.Path)" }
            Save-TrackedTarget $Asset.Target @{ Profile = $target.Key } -Bytes $bytes
            Write-Status "Write $([IO.Path]::GetFileName($Asset.Path))"
        } else {
            Write-Status 'Prompt config' 'current' Info
        }
    }
    if (-not $update.Changed) {
        Write-Status 'PowerShell profile' 'current' Info
        return
    }

    # Switching prompts transfers the loader slot, not ownership of the whole profile.
    $origin = if ($Selection.Managed) { $target.Record } else { $update }
    $record = @{
        Owner = $Info.Owner; Loader = $Loader; Asset = Get-TargetKey $Asset.Path
        Previous = $origin.Previous; Placement = $origin.Placement; AddedBom = $origin.AddedBom -or $update.AddedBom
    }
    if ($record.Previous -ceq $Loader) { $record = $null }
    Save-TrackedTarget $target $record -Bytes $update.Bytes
    Write-Status 'Update PowerShell profile'
}
