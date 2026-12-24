$ErrorActionPreference = 'Stop'
$temp = New-Item -ItemType Directory -Path (Join-Path $env:TEMP ([guid]::NewGuid().ToString()))
foreach ($name in 'NightShutdown.ps1','CodexHook.ps1') {
    Copy-Item (Join-Path $PSScriptRoot $name) $temp.FullName
}
$controller = Join-Path $temp.FullName 'NightShutdown.ps1'
$hook = Join-Path $temp.FullName 'CodexHook.ps1'
function Invoke-TestAction {
    $output = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $controller @args
    if ($LASTEXITCODE) { throw 'Controller failed' }
    $output | ConvertFrom-Json
}
function Send-TestEvent($name) {
    @{session_id='demo';turn_id='one';hook_event_name=$name} | ConvertTo-Json -Compress |
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $hook
    if ($LASTEXITCODE) { throw 'Hook failed' }
}
$state = Invoke-TestAction -Action arm -SessionId demo -DryRun -NoWatchdog
if (!$state.DryRun -or $state.WatchdogPid -ne 0) { throw 'Expected simulation' }
Send-TestEvent UserPromptSubmit
if ((Invoke-TestAction -Action status).ActiveTurnCount -ne 1) { throw 'Missing turn' }
Send-TestEvent Stop
$status = Invoke-TestAction -Action status
if ($status.ActiveTurnCount -ne 0 -or $status.CompletionReason -ne 'task-complete') { throw 'Unexpected Stop state' }
if ((Invoke-TestAction -Action cancel).Status -ne 'cancelled') { throw 'Simulation cleanup failed' }
"PASS: simulated session in $temp"
