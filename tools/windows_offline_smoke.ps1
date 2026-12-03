param(
    [Parameter(Mandatory = $true)]
    [string]$InstallPath
)

$ErrorActionPreference = "Stop"
$install = (Resolve-Path $InstallPath).Path
$gameExe = Join-Path $install "RoadRageTrip.exe"
$serverExe = Join-Path $install "server/RoadRageServer.exe"
foreach ($required in @($gameExe, (Join-Path $install "RoadRageTrip.pck"), $serverExe)) {
    if (-not (Test-Path $required -PathType Leaf)) { throw "installed offline smoke asset is missing: $required" }
}

$runId = [Guid]::NewGuid().ToString("N")
$tempRoot = if ($env:RUNNER_TEMP) { $env:RUNNER_TEMP } else { $env:TEMP }
$runRoot = Join-Path $tempRoot "roadrage-offline-smoke-$runId"
$appData = Join-Path $runRoot "appdata"
$localAppData = Join-Path $runRoot "localappdata"
New-Item -ItemType Directory -Force $appData, $localAppData | Out-Null
$serverOutPath = Join-Path $runRoot "server.stdout.log"
$serverErrPath = Join-Path $runRoot "server.stderr.log"
$gameOutPath = Join-Path $runRoot "game.stdout.log"
$gameErrPath = Join-Path $runRoot "game.stderr.log"
$gameLogPath = Join-Path $runRoot "godot.log"

function ConvertTo-Win32Argument([string]$Value) {
    if ($Value.Length -gt 0 -and $Value -notmatch '[\s"]') { return $Value }
    $builder = New-Object System.Text.StringBuilder
    [void]$builder.Append('"')
    $slashes = 0
    foreach ($character in $Value.ToCharArray()) {
        if ($character -eq '\') {
            $slashes++
        } elseif ($character -eq '"') {
            [void]$builder.Append(('\' * (2 * $slashes + 1)))
            [void]$builder.Append('"')
            $slashes = 0
        } else {
            if ($slashes -gt 0) { [void]$builder.Append(('\' * $slashes)) }
            [void]$builder.Append($character)
            $slashes = 0
        }
    }
    if ($slashes -gt 0) { [void]$builder.Append(('\' * (2 * $slashes))) }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function Start-CapturedProcess(
    [string]$Path,
    [string[]]$Arguments,
    [string]$WorkingDirectory,
    [string]$StdoutPath,
    [string]$StderrPath
) {
    $startInfo = New-Object System.Diagnostics.ProcessStartInfo
    $startInfo.FileName = $Path
    $startInfo.Arguments = (($Arguments | ForEach-Object { ConvertTo-Win32Argument $_ }) -join ' ')
    $startInfo.WorkingDirectory = $WorkingDirectory
    $startInfo.UseShellExecute = $false
    $startInfo.CreateNoWindow = $true
    $startInfo.RedirectStandardOutput = $true
    $startInfo.RedirectStandardError = $true
    $startInfo.EnvironmentVariables["APPDATA"] = $appData
    $startInfo.EnvironmentVariables["LOCALAPPDATA"] = $localAppData
    $process = New-Object System.Diagnostics.Process
    $process.StartInfo = $startInfo
    if (-not $process.Start()) { throw "failed to start $Path" }
    return [PSCustomObject]@{
        Process = $process
        StdoutTask = $process.StandardOutput.ReadToEndAsync()
        StderrTask = $process.StandardError.ReadToEndAsync()
        StdoutPath = $StdoutPath
        StderrPath = $StderrPath
    }
}

function Save-CapturedOutput($Child) {
    [System.IO.File]::WriteAllText($Child.StdoutPath, $Child.StdoutTask.GetAwaiter().GetResult())
    [System.IO.File]::WriteAllText($Child.StderrPath, $Child.StderrTask.GetAwaiter().GetResult())
}

function Stop-OwnedProcess($Child) {
    if ($null -eq $Child -or $Child.Process.HasExited) { return }
    # Kill only this smoke's process tree, never every game or server process by name.
    & (Join-Path $env:SystemRoot "System32/taskkill.exe") /F /T /PID $Child.Process.Id | Out-Null
    $Child.Process.WaitForExit()
    Save-CapturedOutput $Child
}

$server = $null
$game = $null
$listener = [System.Net.Sockets.TcpListener]::new([System.Net.IPAddress]::Loopback, 0)
try {
    $listener.Start()
    $port = $listener.LocalEndpoint.Port
    $listener.Stop()

    $server = Start-CapturedProcess $serverExe @(
        "--use-sample", "--no-historical-weather", "--no-train-timetable",
        "--port", "$port", "--tick-rate", "30"
    ) $install $serverOutPath $serverErrPath

    $ready = $false
    $serverDeadline = [DateTime]::UtcNow.AddSeconds(90)
    while ([DateTime]::UtcNow -lt $serverDeadline) {
        if ($server.Process.HasExited) {
            Save-CapturedOutput $server
            throw "bundled sample server exited before listening (exit $($server.Process.ExitCode)); see $serverErrPath"
        }
        $client = New-Object System.Net.Sockets.TcpClient
        try {
            $client.Connect("127.0.0.1", $port)
            $ready = $true
            break
        } catch {
            Start-Sleep -Milliseconds 250
        } finally {
            $client.Dispose()
        }
    }
    if (-not $ready) { throw "bundled sample server did not listen within 90 seconds; see $serverErrPath" }

    $game = Start-CapturedProcess $gameExe @(
        "--headless", "--rendering-method", "forward_plus", "--rendering-driver", "vulkan", "--log-file", $gameLogPath,
        "--", "--port", "$port", "--selftest"
    ) $install $gameOutPath $gameErrPath
    if (-not $game.Process.WaitForExit(60000)) {
        Stop-OwnedProcess $game
        throw "installed game timed out waiting for offline server selftest; see $gameLogPath"
    }
    Save-CapturedOutput $game
    if ($game.Process.ExitCode -ne 0) { throw "installed game exited $($game.Process.ExitCode); see $gameLogPath and $gameErrPath" }

    $output = (Get-Content $gameOutPath -Raw) + "`n" + (Get-Content $gameLogPath -Raw -ErrorAction SilentlyContinue)
    $match = [Regex]::Match($output, 'SELFTEST\s+(\{[^\r\n]+\})')
    if (-not $match.Success) { throw "installed game produced no SELFTEST report; see $gameLogPath and $gameOutPath" }
    $report = $match.Groups[1].Value | ConvertFrom-Json
    if (-not $report.ok -or $report.states -le 0 -or $report.map_chunks -le 0) {
        throw "installed game did not receive usable sample state: $($match.Groups[1].Value)"
    }
    Write-Output "offline_installed_server_connection: PASS states=$($report.states) chunks=$($report.map_chunks) driven_m=$($report.driven_m)"
} finally {
    Stop-OwnedProcess $game
    Stop-OwnedProcess $server
    if ($listener) { $listener.Stop() }
    # Logs remain available to CI; remove only this run's isolated user/cache data.
    Remove-Item -LiteralPath $appData, $localAppData -Recurse -Force -ErrorAction SilentlyContinue
}
