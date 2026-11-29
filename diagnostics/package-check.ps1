. (Join-Path $PSScriptRoot 'browser-integration.ps1') -HelpersOnly
$bundle = Join-Path $PWD 'package'
$target = Join-Path $env:RUNNER_TEMP 'AquaFrameInstalled'
$portable = Join-Path $env:RUNNER_TEMP 'AquaFramePortable'
$installer = Join-Path $bundle 'AquaFrame-Setup.exe'
$archive = Join-Path $bundle 'AquaFrame-Portable.zip'
$expected = Get-Content (Join-Path $bundle 'SHA256SUMS.txt')

foreach ($file in $installer, $archive) {
    $hash = (Get-FileHash -LiteralPath $file).Hash.ToLowerInvariant()
    $line = "$hash *$(Split-Path $file -Leaf)"
    if ($line -notin $expected) { throw "Hash mismatch for $file." }
}
$setup = Start-Process $installer -PassThru -ArgumentList @(
    '/VERYSILENT','/SUPPRESSMSGBOXES','/NORESTART', "/DIR=`"$target`"")
if (!$setup.WaitForExit(90000) -or $setup.ExitCode -ne 0) { throw 'Aqua Frame installation failed.' }
Expand-Archive -LiteralPath $archive -DestinationPath $portable
icacls $portable /grant '*S-1-15-2-2:(OI)(CI)(RX)'
if ($LASTEXITCODE -ne 0) { throw 'Could not grant the CEF sandbox read access to portable files.' }
foreach ($runtime in $target, $portable) {
    $exe = Join-Path $runtime 'AquaFrame.exe'
    $process = Start-Process $exe -WorkingDirectory $runtime -PassThru
    try {
        $window = Window-For 'AquaFrame.Main' 'Aqua Frame' 30
        if ($window -eq $zero) { throw "No browser window from $runtime." }
        $deadline = [DateTime]::UtcNow.AddSeconds(10)
        do {
            $renderer = Get-CimInstance Win32_Process -Filter "ParentProcessId=$($process.Id)" |
                Where-Object CommandLine -match '(?:^|\s)--type=renderer(?:\s|$)'
            if ($renderer) { break }
            Start-Sleep -Milliseconds 300
        } while ([DateTime]::UtcNow -lt $deadline)
        if (!$renderer) { throw "No Chromium renderer from $runtime." }
        [void][AquaWindowUi]::PostMessage($window, 0x0010, $zero, $zero)
        if (!$process.WaitForExit(15000) -or $process.ExitCode -ne 0) {
            throw "Browser did not shut down successfully from $runtime."
        }
        Write-Host "Verified runtime and renderer from $runtime."
    } finally {
        if (!$process.HasExited) { & taskkill.exe /F /T /PID $process.Id | Out-Null }
    }
}
