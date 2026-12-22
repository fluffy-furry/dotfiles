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
    } else {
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
    param([string]$Path, [string]$Loader)

    # A 5.1 parser cannot validate a 7.x profile. Only load this library in the other shell.
    if ($script:Menu -and $script:Menu.Answers.Profile -and $Path -ne $PROFILE) {
        $shell = Find-OtherShell
        if (-not $shell) { throw 'The selected PowerShell installation is no longer available.' }

        $update = & $shell -NoLogo -NoProfile -NonInteractive -Command {
            param($library, $target, $command)
            $ErrorActionPreference = 'Stop'
            try {
                . $library
                Get-PromptUpdate $target $command
            } catch {
                [pscustomobject]@{ Failure = $_.Exception.Message }
            }
        } -Args $PSCommandPath, $Path, $Loader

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
    $loaders = @($ast.EndBlock.Statements | Where-Object {
        $_.Extent.Text -match "^$posh\s+init\s+(?:pwsh|powershell)(?:\s+--config\s+'(?:[^']|'')*')?\s*\|\s*Invoke-Expression$" -or
        $_.Extent.Text -match "^Invoke-Expression\s*\(\s*$starship\s+init\s+powershell(?:\s*\|\s*Out-String)?\s*\)$"
    })

    $initializers = $ast.FindAll({
        param($node)
        $node -is [Management.Automation.Language.CommandAst] -and
            $node.GetCommandName() -match '(^|[\\/])(oh-my-posh|starship)(\.exe)?$' -and
            $node.CommandElements.Count -gt 1 -and $node.CommandElements[1].Value -eq 'init'
    }, $true)

    if ($initializers.Count -ne $loaders.Count) {
        throw "Custom prompt initialization found in $Path. Review it before changing prompts."
    }

    $updated = $text
    if ($loaders.Count) {
        for ($i = $loaders.Count - 1; $i -ge 0; $i--) {
            $span = $loaders[$i].Extent
            $updated = $updated.Remove($span.StartOffset, $span.EndOffset - $span.StartOffset)
        }
        $updated = $updated.Insert($loaders[0].Extent.StartOffset, $Loader)
    } else {
        $newline = if ($text.Contains("`r`n")) { "`r`n" } elseif ($text.Contains("`n")) { "`n" } else { [Environment]::NewLine }
        if ($text.Length -and -not $text.EndsWith("`n")) {
            $updated += $newline
        }
        $updated += $Loader + $newline
    }

    $null = [Management.Automation.Language.Parser]::ParseInput($updated, [ref]$null, [ref]$errors)
    if ($errors.Count) {
        throw "The proposed loader would make $Path invalid. No profile changes were written."
    }

    # A BOM keeps non-ASCII paths readable by Windows PowerShell 5.1.
    if ($encoding.CodePage -eq 65001 -and $updated -match '[^\x00-\x7F]') {
        $encoding = [Text.UTF8Encoding]::new($true)
    }

    # Byte arrays, unlike an Encoding object, survive PowerShell's cross-process serialization.
    return [pscustomobject]@{
        Path = $Path
        Original = $text
        Changed = $updated -cne $text
        Bytes = [byte[]]($encoding.GetPreamble() + $encoding.GetBytes($updated))
    }
}

function Save-PromptUpdate {
    param($Update)

    $path = $Update.Path
    $current = if ([IO.File]::Exists($path)) { [IO.File]::ReadAllText($path) } else { '' }
    if ($current -cne $Update.Original) {
        throw "The profile changed during setup. Rerun to update $path."
    }

    Save-OriginalFile $path -AllowMissing
    if ($Update.Changed) {
        Write-AtomicFile $path $Update.Bytes
        Write-Status 'Update PowerShell profile'
    } else {
        Write-Status 'PowerShell profile' 'current' Info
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

function Restore-PromptProfile {
    param([string]$Path, [string]$TerminalPath, [switch]$Yes)

    Write-Field 'Profile' $Path -StandardError
    if ($TerminalPath) {
        Write-Field 'Terminal' $TerminalPath -StandardError
        Write-Caution 'The shared Terminal snapshot can also undo scheme and shell changes.'
    }
    if (Test-Path -LiteralPath "$Path.dotfiles.absent" -PathType Leaf) {
        Write-Caution 'No profile existed at first setup. Restoring removes the current profile.'
    }
    Write-Caution 'Restoring the original snapshots reverts later edits, including prompt switches.'

    if (-not (Confirm-SettingsChange -Yes:$Yes)) {
        return
    }

    Restore-OriginalFile $Path
    if ($TerminalPath) {
        Restore-OriginalFile $TerminalPath
    }
    Write-Summary 'Original configuration restored'
    Write-Detail 'Installed programs, fonts and downloaded themes remain available.'
}
