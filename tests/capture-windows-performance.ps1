# Run on the same display while performing the same task in each browser.
[CmdletBinding()]
param(
    [Parameter(Mandatory)][int]$BrowserPid,
    [Parameter(Mandatory)][string]$Output,
    [ValidateRange(10, 180)][int]$Seconds = 30,
    [string]$PresentMon
)
$ErrorActionPreference = 'Stop'
$browser = Get-Process -Id $BrowserPid
if ($browser.ProcessName -notin 'AquaFrame', 'chrome') { throw 'Select the main Aqua Frame or Chrome process.' }
$root = Get-CimInstance Win32_Process -Filter "ProcessId=$BrowserPid"
if ($root.CommandLine -match '(?:^|\s)--type=') { throw 'Select the browser process without a --type argument.' }
if (Test-Path -LiteralPath $Output) { throw 'Choose a new output directory for this capture.' }
if ($PresentMon) { $PresentMon = (Resolve-Path -LiteralPath $PresentMon).Path }
$directory = (New-Item -ItemType Directory -Path $Output).FullName
$csv = Join-Path $directory 'presentmon.csv'
$name = $browser.ProcessName + '.exe'
$trace = $null
$seen = [Collections.Generic.HashSet[int]]::new()
$memoryClass = 'Win32_PerfFormattedData_GPUPerformanceCounters_GPUProcessMemory'
$engineClass = 'Win32_PerfFormattedData_GPUPerformanceCounters_GPUEngine'
$hasMemory = $null -ne (Get-CimClass -ClassName $memoryClass -ErrorAction SilentlyContinue)
$hasEngine = $null -ne (Get-CimClass -ClassName $engineClass -ErrorAction SilentlyContinue)
$os = Get-CimInstance Win32_OperatingSystem
$video = @(Get-CimInstance Win32_VideoController | Select-Object Name, DriverVersion, CurrentRefreshRate)

function Measure-Chain([object[]]$frames) {
    $culture = [Globalization.CultureInfo]::InvariantCulture
    $durations = @($frames | ForEach-Object {
        $value = 0.0
        if ([double]::TryParse($_.DisplayedTime, [Globalization.NumberStyles]::Float,
                              $culture, [ref]$value) -and $value -gt 0) { $value }
    } | Sort-Object)
    $n = $durations.Count
    if ($n -lt 3) { return }
    $lowCount = [int][Math]::Ceiling($n * .01)
    $lowSum = ($durations | Select-Object -Last $lowCount | Measure-Object -Sum).Sum
    $input = @($frames | ForEach-Object {
        $value = 0.0
        if ([double]::TryParse($_.MsClickToPhotonLatency, [Globalization.NumberStyles]::Float,
                              $culture, [ref]$value) -and $value -gt 0) { $value }
    } | Sort-Object)
    [pscustomobject]@{
        pid = [int]$frames[0].ProcessID
        swapchain = $frames[0].SwapChainAddress
        displayed_intervals = $n
        undisplayed_presents = @($frames | Where-Object DisplayedTime -eq 'NA').Count
        displayed_fps = 1000 * $n / ($durations | Measure-Object -Sum).Sum
        displayed_p95_ms = $durations[[int][Math]::Ceiling($n * .95) - 1]
        displayed_p99_ms = $durations[[int][Math]::Ceiling($n * .99) - 1]
        displayed_1pct_low_fps = if ($n -ge 100) { 1000 * $lowCount / $lowSum }
        click_samples = $input.Count
        click_to_display_p95_ms = if ($input.Count) { $input[[int][Math]::Ceiling($input.Count * .95) - 1] }
    }
}

Write-Host 'Switch to the benchmark tab now. Capture starts in 5 seconds.'
Start-Sleep -Seconds 5
try {
    if ($PresentMon) {
        $trace = Start-Process -FilePath $PresentMon -ArgumentList @(
            '--process_name', $name, '--timed', $Seconds, '--terminate_after_timed',
            '--output_file', ("`"$csv`"")) -PassThru -WindowStyle Hidden
    }
    $timer = [Diagnostics.Stopwatch]::StartNew()
    $previousCpu = @{}
    $previousTime = 0.0
    $samples = @(while ($timer.Elapsed.TotalSeconds -lt $Seconds) {
        if ($browser.HasExited) { throw 'The browser closed during the capture.' }
        $tree = @(Get-CimInstance Win32_Process -Filter "Name='$name'")
        $ids = [Collections.Generic.HashSet[int]]::new()
        [void]$ids.Add($BrowserPid)
        do {
            $count = $ids.Count
            foreach ($entry in $tree) {
                if ($ids.Contains([int]$entry.ParentProcessId)) { [void]$ids.Add([int]$entry.ProcessId) }
            }
        } while ($count -ne $ids.Count)
        $seen.UnionWith($ids)
        $processes = @(Get-Process -Id @($ids) -ErrorAction SilentlyContinue)
        $time = $timer.Elapsed.TotalSeconds
        $currentCpu = @{}
        $cpuDelta = 0.0
        $paired = 0
        foreach ($child in $processes) {
            try {
                $key = "$($child.Id)/$($child.StartTime.Ticks)"
                if ($null -eq $child.CPU) { continue }
                $currentCpu[$key] = $child.CPU
                if ($previousCpu.ContainsKey($key)) {
                    $cpuDelta += [Math]::Max(0, $child.CPU - $previousCpu[$key])
                    $paired++
                }
            } catch [InvalidOperationException] { continue }
        }
        $cpuPercent = if ($paired -and $time -gt $previousTime) {
            100 * $cpuDelta / ([Environment]::ProcessorCount * ($time - $previousTime))
        }
        $previousCpu = $currentCpu
        $previousTime = $time
        $memory = @()
        $engines = @()
        if ($hasMemory) {
            $memory = @(Get-CimInstance -ClassName $memoryClass -ErrorAction SilentlyContinue | Where-Object {
                $_.Name -match '^pid_(\d+)_' -and $ids.Contains([int]$Matches[1])
            } | Select-Object Name, DedicatedUsage, SharedUsage)
        }
        if ($hasEngine) {
            $engines = @(Get-CimInstance -ClassName $engineClass -ErrorAction SilentlyContinue | Where-Object {
                $_.Name -match '^pid_(\d+)_' -and $ids.Contains([int]$Matches[1])
            } | Select-Object Name, UtilizationPercentage)
        }
        [pscustomobject]@{
            seconds = $time
            cpu_pct = $cpuPercent
            max_process_gpu_engine_pct = if ($engines.Count) {
                ($engines | Measure-Object UtilizationPercentage -Maximum).Maximum
            }
            dedicated_gpu_mib_sum = if ($memory.Count) {
                ($memory | Measure-Object DedicatedUsage -Sum).Sum / 1MB
            }
            working_mib = ($processes | Measure-Object WorkingSet64 -Sum).Sum / 1MB
            private_mib = ($processes | Measure-Object PrivateMemorySize64 -Sum).Sum / 1MB
            process_metrics = @($processes | Select-Object Id, CPU)
            gpu_memory = $memory
            gpu_engines = $engines
        }
        Start-Sleep -Milliseconds 1500
    })
    $samples | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $directory 'resources.json') -Encoding utf8
    $chains = @()
    if ($trace) {
        if (!$trace.WaitForExit(10000) -or $trace.ExitCode -ne 0 -or !(Test-Path -LiteralPath $csv)) {
            throw 'PresentMon could not collect display data. Resource samples were saved.'
        }
        $rows = @(Import-Csv -LiteralPath $csv | Where-Object {
            $_.ProcessID -match '^\d+$' -and $seen.Contains([int]$_.ProcessID)
        })
        if ($rows.Count -and $rows[0].PSObject.Properties['DisplayedTime']) {
            $chains = @(foreach ($group in ($rows | Group-Object ProcessID, SwapChainAddress)) {
                Measure-Chain $group.Group
            })
            $chains = @($chains | Sort-Object displayed_intervals -Descending)
        }
    }
    [pscustomobject]@{
        browser = $name; version = $browser.FileVersion; windows = $os.Caption
        logical_processors = [Environment]::ProcessorCount
        video = $video; windows_gpu_engine_counter = $hasEngine; windows_gpu_memory_counter = $hasMemory
        presentmon_swapchains = $chains
    } | ConvertTo-Json -Depth 5 | Set-Content (Join-Path $directory 'capture.json') -Encoding utf8
} finally {
    if ($trace) {
        if (!$trace.HasExited) { $trace.Kill() }
        $trace.Dispose()
    }
    $browser.Dispose()
}
