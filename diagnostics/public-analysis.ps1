. (Join-Path $PSScriptRoot 'browser-integration.ps1') -HelpersOnly

$sites = [ordered]@{
    chess = 'https://www.chess.com/analysis'
    lichess = 'https://lichess.org/analysis'
}
$results = @()
foreach ($site in $sites.GetEnumerator()) {
    $status = try {
        [int](Invoke-WebRequest -Uri $site.Value -TimeoutSec 12 -SkipHttpErrorCheck).StatusCode
    } catch { 0 }
    Write-Host "$($site.Key) public analysis HTTP response $status"
    if ($status -ne 200) { continue }
    foreach ($variant in 'baseline','runtime') {
        $exe = Join-Path $PWD "$variant/AquaFrame.exe"
        $process = Start-Process $exe -WorkingDirectory (Split-Path $exe) -PassThru
        $main = $zero
        try {
            $main = Window-For 'AquaFrame.Main' 'Aqua Frame' 30
            if ($main -eq $zero) { throw 'No browser window.' }
            Position $main
            [void][AquaWindowUi]::SetForegroundWindow($main)
            Open-Address $main $site.Value
            Start-Sleep -Seconds 7
            if ($site.Key -eq 'chess') {
                Click-At $main 661 124
                Start-Sleep -Milliseconds 700
            }
            Screenshot $main "analysis-$($site.Key)-$variant.png"
            [Windows.Forms.SendKeys]::SendWait('^+m')
            if ($site.Key -eq 'chess') {
                # Drag the e2 pawn back to its original square in analysis mode.
                Start-Sleep -Milliseconds 650
                $origin = New-Object AquaWindowUi+Point
                $origin.X = 358
                $origin.Y = 500
                if (![AquaWindowUi]::ClientToScreen($main, [ref]$origin)) { throw 'Board origin unavailable.' }
                [void][AquaWindowUi]::SetCursorPos($origin.X, $origin.Y)
                [AquaWindowUi]::mouse_event(2, 0, 0, 0, [UIntPtr]::Zero)
                try {
                    $clock = [Diagnostics.Stopwatch]::StartNew()
                    while ($clock.Elapsed.TotalSeconds -lt 4) {
                        $swing = [int](85 * [Math]::Abs([Math]::Sin(2 * $clock.Elapsed.TotalSeconds)))
                        [void][AquaWindowUi]::SetCursorPos($origin.X, ($origin.Y - $swing))
                        Start-Sleep -Milliseconds 12
                    }
                    [void][AquaWindowUi]::SetCursorPos($origin.X, $origin.Y)
                } finally {
                    [AquaWindowUi]::mouse_event(4, 0, 0, 0, [UIntPtr]::Zero)
                }
            }
            $report = Window-For '#32770' 'Aqua Performance' 18
            if ($report -eq $zero) { throw 'No Aqua Performance dialog.' }
            $summary = [AquaWindowUi]::DialogText($report)
            Write-Host "$variant $($site.Key)"
            Write-Host $summary
            Screenshot $report "analysis-metrics-$($site.Key)-$variant.png"
            $results += [pscustomobject]@{ site = $site.Key; build = $variant;
                workload = if ($site.Key -eq 'chess') { 'foreground, drag pawn without making a move' } else { 'foreground, idle analysis screen' }; report = $summary }
            [void][AquaWindowUi]::SetForegroundWindow($report)
            [Windows.Forms.SendKeys]::SendWait('{ENTER}')
        } finally {
            if (!$process.HasExited -and $main -ne $zero) {
                [void][AquaWindowUi]::PostMessage($main, 0x0010, $zero, $zero)
            }
            if (!$process.WaitForExit(15000)) { & taskkill.exe /F /T /PID $process.Id | Out-Null }
        }
    }
}
ConvertTo-Json -InputObject $results -Depth 3 | Set-Content analysis-results.json -Encoding utf8
