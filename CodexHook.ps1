$ErrorActionPreference = 'Stop'
$Controller = "$PSScriptRoot\NightShutdown.ps1"
$LogPath = "$PSScriptRoot\night-shutdown.log"

function Write-HookError {
    param([string]$Message)
    Add-Content -LiteralPath $LogPath -Encoding UTF8 -Value ('{0} hook-error {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff zzz'), $Message)
}

function Invoke-Controller {
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $Controller @args | Out-Null
    if ($LASTEXITCODE -ne 0) { throw 'Night shutdown controller failed.' }
}

try {
    $reader = New-Object System.IO.StreamReader([Console]::OpenStandardInput(), [System.Text.Encoding]::UTF8, $true)
    try { $raw = $reader.ReadToEnd() } finally { $reader.Dispose() }
    if ([string]::IsNullOrWhiteSpace($raw)) { exit 0 }
    $event = $raw | ConvertFrom-Json
    $eventName = [string]$event.hook_event_name
    $sessionId = [string]$event.session_id
    $turnId = [string]$event.turn_id
    $toolName = [string]$event.tool_name
    $toolUseId = [string]$event.tool_use_id
    if ([string]::IsNullOrWhiteSpace($toolUseId)) { $toolUseId = "$turnId`:$toolName" }

    switch ($eventName) {
        'UserPromptSubmit' {
            Invoke-Controller -Action heartbeat -SessionId $sessionId -TurnId $turnId -Phase pulse

        }
        'PreToolUse' {
            Invoke-Controller -Action heartbeat -SessionId $sessionId -TurnId $turnId -Phase start -ToolId $toolUseId
        }
        'PostToolUse' {
            Invoke-Controller -Action heartbeat -SessionId $sessionId -TurnId $turnId -Phase end -ToolId $toolUseId
        }
        'Stop' {
            Invoke-Controller -Action complete -SessionId $sessionId -TurnId $turnId -Reason 'codex-stop-hook'
        }
    }
}
catch {
    Write-HookError -Message "$eventName failed: $($_.Exception.GetType().Name)"
    try { Invoke-Controller -Action cancel -Reason hook-error } catch { }
}
exit 0


