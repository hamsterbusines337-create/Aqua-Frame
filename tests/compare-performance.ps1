# Run in an unlocked Windows desktop with Aqua Frame closed.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Baseline,
    [Parameter(Mandatory)][string]$Candidate,
    [ValidateRange(1, 10)][int]$Repeats = 3,
    [string]$Report = 'aqua-performance.json',
    [string]$Python = 'python'
)
$ErrorActionPreference = 'Stop'
if (!(Get-Command $Python -ErrorAction SilentlyContinue)) { throw 'Python is required for the local test fixture.' }
if (Get-Process AquaFrame -ErrorAction SilentlyContinue) { throw 'Close Aqua Frame before comparing builds.' }
$executables = @{
    baseline = (Resolve-Path -LiteralPath (Join-Path $Baseline 'AquaFrame.exe')).Path
    candidate = (Resolve-Path -LiteralPath (Join-Path $Candidate 'AquaFrame.exe')).Path
}
if ($executables.baseline -eq $executables.candidate) { throw 'Supply two different runtime folders.' }

Add-Type -AssemblyName System.Windows.Forms
Add-Type @'
using System;
using System.Runtime.InteropServices;

public static class AquaTimingWindow {
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindow(string type, string title);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr FindWindowEx(IntPtr window, IntPtr after, string type, string title);
    [DllImport("user32.dll", CharSet=CharSet.Unicode)] public static extern IntPtr SendMessageTimeout(
        IntPtr window, uint msg, IntPtr w, string text, uint flags, uint timeout, out IntPtr result);
    [DllImport("user32.dll")] public static extern bool PostMessage(IntPtr window, uint msg, IntPtr w, IntPtr l);
    [DllImport("user32.dll")] public static extern bool IsWindowVisible(IntPtr window);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr window, out uint pid);
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr window, IntPtr after, int x, int y, int width, int height, uint flags);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr window);
    [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
'@
[void][AquaTimingWindow]::SetProcessDPIAware()
$zero = [IntPtr]::Zero

function Get-Usage([int]$rootProcess) {
    # Both Aqua builds use the same bootstrap name for all CEF processes.
    $tree = @(Get-CimInstance Win32_Process -Filter "Name='AquaFrame.exe'")
    $ids = [Collections.Generic.HashSet[int]]::new()
    [void]$ids.Add($rootProcess)
    do {
        $count = $ids.Count
        foreach ($entry in $tree) {
            if ($ids.Contains([int]$entry.ParentProcessId)) { [void]$ids.Add([int]$entry.ProcessId) }
        }
    } while ($count -ne $ids.Count)
    $processes = @(Get-Process -Id @($ids) -ErrorAction SilentlyContinue)
    [pscustomobject]@{
        cpu = ($processes | Measure-Object CPU -Sum).Sum
        working_mib = ($processes | Measure-Object WorkingSet64 -Sum).Sum / 1MB
        private_mib = ($processes | Measure-Object PrivateMemorySize64 -Sum).Sum / 1MB
        processes = $processes.Count
    }
}

function Wait-Result([string]$label, [string]$load) {
    $deadline = [DateTime]::UtcNow.AddSeconds(30)
    do {
        if (Test-Path -LiteralPath $log) {
            $result = Get-Content -LiteralPath $log | ConvertFrom-Json |
                Where-Object { $_.engine -eq $label -and $_.workload -eq $load } | Select-Object -Last 1
            if ($result) {
                if ($result.hidden -or $result.samples -lt 50) {
                    throw "Invalid foreground sample for $label / $load."
                }
                return $result
            }
        }
        Start-Sleep -Milliseconds 100
    } while ([DateTime]::UtcNow -lt $deadline)
    throw "Timed out waiting for page timing for $label / $load."
}

function Invoke-Sample([string]$variant, [int]$run) {
    $exe = $executables[$variant]
    $label = "$variant-$run"
    $window = $zero
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $process = Start-Process -FilePath $exe -WorkingDirectory (Split-Path $exe) -PassThru
    try {
        $deadline = [DateTime]::UtcNow.AddSeconds(30)
        do {
            if ($process.HasExited) { throw "Aqua Frame exited early ($($process.ExitCode))." }
            $window = [AquaTimingWindow]::FindWindow('AquaFrame.Main', 'Aqua Frame')
            if ($window -ne $zero -and [AquaTimingWindow]::IsWindowVisible($window)) {
                [uint32]$owner = 0
                [void][AquaTimingWindow]::GetWindowThreadProcessId($window, [ref]$owner)
                if ($owner -eq $process.Id) { break }
            }
            $window = $zero
            Start-Sleep -Milliseconds 20
        } while ([DateTime]::UtcNow -lt $deadline)
        $startupMs = $timer.Elapsed.TotalMilliseconds
        if ($window -eq $zero) { throw 'No visible Aqua Frame window.' }
        $screen = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
        if (![AquaTimingWindow]::SetWindowPos($window, [IntPtr](-1), $screen.Left+20, $screen.Top+20,
            [Math]::Min(984, $screen.Width-40), [Math]::Min(690, $screen.Height-40), 64)) {
            throw 'Unable to position the browser window.'
        }
        [void][AquaTimingWindow]::SetForegroundWindow($window)
        Start-Sleep -Seconds 2
        $clock = [Diagnostics.Stopwatch]::StartNew()
        $before = Get-Usage $process.Id
        Start-Sleep -Seconds 3
        $after = Get-Usage $process.Id
        $cpu = 100 * [Math]::Max(0, $after.cpu - $before.cpu) /
            ([Environment]::ProcessorCount * $clock.Elapsed.TotalSeconds)

        $edit = [AquaTimingWindow]::FindWindowEx($window, $zero, 'Edit', $null)
        if ($edit -eq $zero) { throw 'Aqua Frame address bar is unavailable.' }
        $samples = @{}
        foreach ($load in 'idle','jank') {
            $address = "http://127.0.0.1:$port/frames?engine=$label&load=$load"
            $result = $zero
            if ([AquaTimingWindow]::SendMessageTimeout($edit, 0x000c, $zero, $address, 2, 5000, [ref]$result) -eq $zero -or
                $result -eq $zero -or ![AquaTimingWindow]::PostMessage($edit, 0x0100, [IntPtr]13, $zero)) {
                throw 'Unable to navigate to the loopback fixture.'
            }
            $samples[$load] = Wait-Result $label $load
        }
        if ($samples.jank.p99_ms -lt 60 -or $samples.jank.p99_ms -lt $samples.idle.p99_ms + 15) {
            throw "The $variant sample did not detect the synthetic stalls."
        }
        [pscustomobject]@{ build = $variant; trial = $run; visible_window_ms = $startupMs
            idle_cpu_pct = $cpu; working_mib = $after.working_mib; private_mib = $after.private_mib
            processes = $after.processes; idle = $samples.idle; jank = $samples.jank }
        [void][AquaTimingWindow]::PostMessage($window, 0x0010, $zero, $zero)
        if (!$process.WaitForExit(15000) -or $process.ExitCode -ne 0) {
            throw "The $variant browser did not shut down cleanly."
        }
    } finally {
        if (!$process.HasExited) { & taskkill.exe /F /T /PID $process.Id | Out-Null }
        $process.Dispose()
    }
}

$temp = New-Item -ItemType Directory -Path (Join-Path ([IO.Path]::GetTempPath()) ('aqua-perf-' + [Guid]::NewGuid()))
$portFile = Join-Path $temp.FullName 'port.txt'
$log = Join-Path $temp.FullName 'frames.jsonl'
$fixture = Join-Path $PSScriptRoot 'performance-fixture.py'
$server = $null
try {
    $server = Start-Process $Python -ArgumentList @("`"$fixture`"", "`"$portFile`"", "`"$log`"") -WindowStyle Hidden -PassThru
    $deadline = [DateTime]::UtcNow.AddSeconds(10)
    while (!(Test-Path -LiteralPath $portFile)) {
        if ($server.HasExited -or [DateTime]::UtcNow -gt $deadline) { throw 'Python fixture did not start.' }
        Start-Sleep -Milliseconds 50
    }
    $port = [int](Get-Content -LiteralPath $portFile -Raw)
    $results = @(for ($i = 1; $i -le $Repeats; $i++) {
        $order = if ($i % 2) { 'baseline','candidate' } else { 'candidate','baseline' }
        foreach ($variant in $order) { Invoke-Sample $variant $i }
    })
    $controllers = @(Get-CimInstance Win32_VideoController | Select-Object Name, DriverVersion, CurrentRefreshRate)
    $payload = [pscustomobject]@{
        windows = [Environment]::OSVersion.VersionString
        cpu = @(Get-CimInstance Win32_Processor | Select-Object -ExpandProperty Name)
        video = $controllers
        binaries_sha256 = @{
            baseline = (Get-FileHash (Join-Path (Split-Path $executables.baseline) 'AquaFrame.dll')).Hash
            candidate = (Get-FileHash (Join-Path (Split-Path $executables.candidate) 'AquaFrame.dll')).Hash
        }
        trials = $results
    }
    $payload | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $Report -Encoding utf8
    $results | Format-Table Build,Trial,Visible_window_ms,Idle_cpu_pct,Working_mib,Private_mib
} finally {
    if ($server) {
        if (!$server.HasExited) { Stop-Process -Id $server.Id; $server.WaitForExit() }
        $server.Dispose()
    }
    Remove-Item -LiteralPath $temp.FullName -Recurse -Force
}
