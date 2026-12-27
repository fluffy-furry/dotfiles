# Downloads with a progress bar that works the same in both editions of PowerShell.

function Format-Megabytes {
    param([long]$Bytes)

    return ($Bytes / 1MB).ToString('0.0', [Globalization.CultureInfo]::InvariantCulture)
}

function Show-Download {
    param([string]$Name, [long]$Received, [long]$Total)

    $label = "  [$Name] ".ToUpperInvariant()

    if ($Total -le 0) {
        Write-Progressing "$label$(Format-Megabytes $Received) MB"

        return
    }

    $percent = [Math]::Floor(100 * $Received / $Total)
    $stats = ' {0,3}%  {1}/{2} MB' -f $percent, (Format-Megabytes $Received), (Format-Megabytes $Total)
    $width = (Get-LineWidth) + 2 - $label.Length - $stats.Length

    if ($width -lt 8) {
        Write-Progressing "$label$stats"

        return
    }

    $filled = [int][Math]::Floor($width * $Received / $Total)
    Write-Progressing ($label + '|' * $filled + '.' * ($width - $filled) + $stats)
}

function Copy-Download {
    param([string]$Name, [string]$Url, [string]$Path)

    $request = [Net.WebRequest]::Create($Url)
    $request.UserAgent = 'dotfiles'
    $request.Timeout = 30000
    $request.ReadWriteTimeout = 30000

    $response = $null
    $file = $null

    try {
        $response = $request.GetResponse()
        $stream = $response.GetResponseStream()
        $file = [IO.File]::Create($Path)

        $buffer = [byte[]]::new(65536)
        $total = $response.ContentLength
        $timer = [Diagnostics.Stopwatch]::StartNew()
        $drawn = -1000

        while (($count = $stream.Read($buffer, 0, $buffer.Length)) -gt 0) {
            $file.Write($buffer, 0, $count)

            if ($Name -and (Test-Terminal) -and $timer.ElapsedMilliseconds - $drawn -ge 80) {
                $drawn = $timer.ElapsedMilliseconds
                Show-Download $Name $file.Length $total
            }
        }

        if ($total -gt 0 -and $file.Length -ne $total) {
            throw 'The connection was cut off.'
        }
    } finally {
        if ($file) {
            $file.Dispose()
        }

        if ($response) {
            $response.Dispose()
        }

        if ($Name) {
            Clear-Progress
        }
    }
}

# Try three times. Without a name, nothing is shown.
function Save-Download {
    param([string]$Url, [string]$Path, [string]$Name)

    $protocols = [Net.ServicePointManager]::SecurityProtocol

    try {
        # Windows PowerShell may still start with TLS 1.0, which GitHub refuses.
        if ($PSVersionTable.PSEdition -eq 'Desktop') {
            [Net.ServicePointManager]::SecurityProtocol = $protocols -bor [Net.SecurityProtocolType]::Tls12
        }

        for ($attempt = 1; $attempt -le 3; $attempt++) {
            try {
                Copy-Download $Name $Url $Path
                break
            } catch {
                if ($attempt -eq 3) {
                    throw "Could not download $(Split-Path $Url -Leaf). $($_.Exception.GetBaseException().Message)"
                }

                Start-Sleep -Seconds $attempt
            }
        }
    } finally {
        [Net.ServicePointManager]::SecurityProtocol = $protocols
    }

    if ($Name) {
        Write-Step $Name "$(Format-Megabytes ([IO.FileInfo]::new($Path).Length)) MB"
    }
}

function Read-Download {
    param([string]$Url)

    $path = [IO.Path]::GetTempFileName()

    try {
        Save-Download $Url $path

        # The comma keeps the bytes in one piece.
        return , [IO.File]::ReadAllBytes($path)
    } finally {
        [IO.File]::Delete($path)
    }
}
