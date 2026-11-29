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
            Screenshot $main "analysis-$($site.Key)-$variant.png"
            [Windows.Forms.SendKeys]::SendWait('^+m')
            $report = Window-For '#32770' 'Aqua Performance' 18
            if ($report -eq $zero) { throw 'No Aqua Performance dialog.' }
            $summary = [AquaWindowUi]::DialogText($report)
            Write-Host "$variant $($site.Key)"
            Write-Host $summary
            Screenshot $report "analysis-metrics-$($site.Key)-$variant.png"
            $results += [pscustomobject]@{ site = $site.Key; build = $variant;
                workload = 'foreground, idle analysis screen'; report = $summary }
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
