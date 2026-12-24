[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)]
    [ValidateSet('arm', 'complete', 'cancel', 'status', 'heartbeat', 'watchdog')]
    [string]$Action,
    [string]$SessionId = '',
    [ValidateRange(1, 120)][int]$GraceMinutes = 10,
    [ValidateRange(5, 240)][int]$FallbackMinutes = 25,
    [ValidateRange(30, 1440)][int]$HardLimitMinutes = 360,
    [ValidateSet('pulse', 'start', 'end')][string]$Phase = 'pulse',
    [string]$ToolId = '',
    [string]$TurnId = '',
    [string]$Reason = '',
    [switch]$DryRun,
    [switch]$NoWatchdog,
    [switch]$Force
)

$ErrorActionPreference = 'Stop'
$BasePath = $PSScriptRoot
$StatePath = Join-Path $BasePath 'state.json'
$LogPath = Join-Path $BasePath 'night-shutdown.log'
$ActivityPath = Join-Path $BasePath 'activity.json'
$script:CountdownNotice = $null
$ScriptPath = $MyInvocation.MyCommand.Path
$MutexName = 'Local\CodexNightShutdownRelease-v2'
$NightStartHour = 0
$NightEndHour = 8

function Write-NightLog {
    param([string]$Message)
    $line = '{0} {1}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff zzz'), $Message
    Add-Content -LiteralPath $LogPath -Value $line -Encoding UTF8
}

function Invoke-WithStateLock {
    param([scriptblock]$ScriptBlock)
    $mutex = New-Object System.Threading.Mutex($false, $MutexName)
    $locked = $false
    try {
        $locked = $mutex.WaitOne(10000)
        if (-not $locked) { throw 'Timed out waiting for the sleep-custody state lock.' }
        & $ScriptBlock
    }
    finally {
        if ($locked) { [void]$mutex.ReleaseMutex() }
        $mutex.Dispose()
    }
}

function Get-StateUnsafe {
    if (-not (Test-Path -LiteralPath $StatePath)) { return $null }
    try {
        return Get-Content -Raw -LiteralPath $StatePath | ConvertFrom-Json
    }
    catch {
        Write-NightLog "state-read-error error=$($_.Exception.Message)"
        return $null
    }
}

function Save-StateUnsafe {
    param([Parameter(Mandatory = $true)]$State)
    $tempPath = "$StatePath.tmp"
    $State | ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $tempPath -Encoding UTF8
    Move-Item -Force -LiteralPath $tempPath -Destination $StatePath
}

function Test-NightWindow {
    param([datetime]$At = (Get-Date))
    return ($At.Hour -ge $NightStartHour -and $At.Hour -lt $NightEndHour)
}

function Test-SessionMatch {
    param($State, [string]$CandidateSessionId)
    if ([string]$State.SessionId -eq '*') { return $true }
    if ([string]::IsNullOrWhiteSpace([string]$State.SessionId)) { return $true }
    if ([string]::IsNullOrWhiteSpace($CandidateSessionId)) { return $false }
    return ([string]$State.SessionId -eq $CandidateSessionId)
}

function Get-ProcessAlive {
    param([int]$ProcessId)
    if ($ProcessId -le 0) { return $false }
    return [bool](Get-Process -Id $ProcessId -ErrorAction SilentlyContinue)
}

function Test-CodexWorkProcess {
    try {
        $processes = @(Get-CimInstance Win32_Process | Select-Object ProcessId, ParentProcessId, Name, CommandLine)
        $codexRoots = @($processes | Where-Object { $_.Name -eq 'codex.exe' } | ForEach-Object { [int]$_.ProcessId })
        if ($codexRoots.Count -eq 0) { return $false }

        $descendants = New-Object 'System.Collections.Generic.HashSet[int]'
        foreach ($rootId in $codexRoots) { [void]$descendants.Add($rootId) }
        $changed = $true
        while ($changed) {
            $changed = $false
            foreach ($process in $processes) {
                if ($descendants.Contains([int]$process.ParentProcessId) -and -not $descendants.Contains([int]$process.ProcessId)) {
                    [void]$descendants.Add([int]$process.ProcessId)
                    $changed = $true
                }
            }
        }

        $busyNames = @('powershell.exe', 'pwsh.exe', 'python.exe', 'pythonw.exe', 'git.exe', 'cmd.exe', 'msbuild.exe', 'dotnet.exe', 'java.exe')
        $busy = $processes | Where-Object {
            if ([int]$_.ProcessId -eq $PID) { return $false }
            if (-not $descendants.Contains([int]$_.ProcessId) -or $_.Name -notin $busyNames) { return $false }
            $command = [string]$_.CommandLine
            if ($command -match '(?i)NightShutdown\.ps1.*-Action\s+watchdog') { return $false }
            return $true
        }
        return [bool]($busy | Select-Object -First 1)
    }
    catch {
        Write-NightLog "process-check-error error=$($_.Exception.Message)"
        return $true
    }
}

function Start-WatchdogProcess {
    $result = @{ Pid = 0 }
    Invoke-WithStateLock {
        $state = Get-StateUnsafe
        if ($null -eq $state -or $state.Status -ne 'armed' -or $state.DryRun) { return }
        if (Get-ProcessAlive -ProcessId ([int]$state.WatchdogPid)) {
            $result.Pid = [int]$state.WatchdogPid
            return
        }
        $arguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass',
            '-File', ('"{0}"' -f $ScriptPath), '-Action', 'watchdog')
        $process = Start-Process -FilePath 'powershell.exe' -ArgumentList $arguments -WindowStyle Hidden -PassThru
        $state.WatchdogPid = $process.Id
        Save-StateUnsafe -State $state
        $result.Pid = $process.Id
        Write-NightLog "watchdog-started pid=$($process.Id)"
    } | Out-Null
    return $result.Pid
}

function Get-CodexOwner {
    $processes = @(Get-CimInstance Win32_Process | Select-Object ProcessId, ParentProcessId, Name)
    $id = $PID
    while ($id -gt 0) {
        $process = $processes | Where-Object ProcessId -eq $id | Select-Object -First 1
        if ($null -eq $process) { break }
        if ($process.Name -eq 'codex.exe') {
            $owner = Get-Process -Id $id -ErrorAction Stop
            return [pscustomobject]@{ Pid = $id; StartedUtc = $owner.StartTime.ToUniversalTime().ToString('o') }
        }
        $id = [int]$process.ParentProcessId
    }
    return [pscustomobject]@{ Pid = 0; StartedUtc = '' }
}

function Get-ActiveTurnsUnsafe {
    if (-not (Test-Path -LiteralPath $ActivityPath)) { return }
    $activity = Get-Content -Raw -LiteralPath $ActivityPath | ConvertFrom-Json
    if ($null -eq $activity -or $null -eq $activity.PSObject.Properties['Turns']) {
        throw 'Invalid Codex activity state.'
    }
    foreach ($turn in @($activity.Turns)) {
        if ($null -eq $turn) { continue }
        if ([int]$turn.OwnerPid -gt 0) {
            $owner = Get-Process -Id ([int]$turn.OwnerPid) -ErrorAction SilentlyContinue
            if ($null -eq $owner) { continue }
            try {
                if ($owner.StartTime.ToUniversalTime().ToString('o') -ne [string]$turn.OwnerStartedUtc) { continue }
            }
            catch {
                # An unreadable owner must not be treated as idle.
            }
        }
        $turn
    }
}

function Update-ActiveTurnUnsafe {
    param([bool]$Stopped)
    if ([string]::IsNullOrWhiteSpace($SessionId)) { return }
    $turns = @(Get-ActiveTurnsUnsafe)
    $sameSession = @($turns | Where-Object SessionId -eq $SessionId)
    if ($Stopped) {
        $turns = @($turns | Where-Object {
            $_.SessionId -ne $SessionId -or
                ($TurnId -and $_.TurnId -and $_.TurnId -ne $TurnId)
        })
    }
    else {
        $existing = $sameSession | Select-Object -First 1
        if ($null -eq $existing -or ($TurnId -and $existing.TurnId -ne $TurnId)) {
            try { $owner = Get-CodexOwner }
            catch { $owner = [pscustomobject]@{ Pid = 0; StartedUtc = '' } }
            $turns = @($turns | Where-Object SessionId -ne $SessionId)
            $turns += [pscustomobject]@{
                SessionId = $SessionId; TurnId = $TurnId
                OwnerPid = $owner.Pid; OwnerStartedUtc = $owner.StartedUtc
            }
        }
    }
    $tempPath = "$ActivityPath.tmp"
    [pscustomobject]@{ Turns = @($turns) } | ConvertTo-Json -Depth 4 |
        Set-Content -LiteralPath $tempPath -Encoding UTF8
    Move-Item -LiteralPath $tempPath -Destination $ActivityPath -Force
}

function Get-CustodyDeadline {
    param($State)
    $armed = ([datetime]$State.ArmedAtUtc).ToLocalTime()
    $nightEnd = $armed.Date.AddHours($NightEndHour)
    if ($armed -ge $nightEnd) { $nightEnd = $nightEnd.AddDays(1) }
    $deadline = $armed.AddMinutes([int]$State.HardLimitMinutes)
    if ($nightEnd -lt $deadline) { $deadline = $nightEnd }
    return $deadline.ToUniversalTime()
}

function Cancel-StateUnsafe {
    param($State, [string]$CancelReason)

    $State.Status = 'cancelled'
    $State.CountdownStartedUtc = $null
    $State.ShutdownAtUtc = $null
    $State | Add-Member -NotePropertyName CancelledAtUtc -NotePropertyValue ([datetime]::UtcNow.ToString('o')) -Force
    $State | Add-Member -NotePropertyName CancelReason -NotePropertyValue $CancelReason -Force
    Save-StateUnsafe -State $State
    Write-NightLog "cancelled reason=$CancelReason"
}

function Reset-CountdownUnsafe {
    param($State, [string]$ActivityReason)
    $State.Status = 'armed'
    $State.LastActivityUtc = [datetime]::UtcNow.ToString('o')
    $State.CountdownStartedUtc = $null
    $State.ShutdownAtUtc = $null
    $State.CompletionReason = $ActivityReason
    Save-StateUnsafe -State $State
    Write-NightLog "countdown-cancelled reason=$ActivityReason"
}

function Show-CountdownWarning {
    param([int]$Minutes)
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    if ($null -eq $script:CountdownNotice) {
        $script:CountdownNotice = New-Object System.Windows.Forms.NotifyIcon
        $script:CountdownNotice.Icon = [System.Drawing.SystemIcons]::Information
        $script:CountdownNotice.Text = 'Codex sleep custody'
        $script:CountdownNotice.Visible = $true
    }
    $script:CountdownNotice.ShowBalloonTip(10000, 'Codex sleep custody',
        "PC will shut down in $Minutes minute(s). Move the mouse or type to cancel.",
        [System.Windows.Forms.ToolTipIcon]::Info)
}

function Invoke-SystemShutdown {
    # The watchdog owns the countdown. Windows receives the command only after
    # the final safety checks, with no forced application termination.
    & "$env:SystemRoot\System32\shutdown.exe" /s /t 0 /c 'Codex sleep custody finished.' 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "shutdown.exe failed with exit code $LASTEXITCODE" }
}

function Invoke-ScheduleShutdownUnsafe {
    param($State, [string]$ScheduleReason)
    $now = [datetime]::UtcNow
    $shutdownAt = $now.AddMinutes([int]$State.GraceMinutes)
    if (-not (Test-NightWindow) -or $shutdownAt -ge (Get-CustodyDeadline -State $State)) { return }
    if (@(Get-ActiveTurnsUnsafe).Count -gt 0 -or (Test-CodexWorkProcess)) { return }
    if (-not $State.DryRun) { Show-CountdownWarning -Minutes ([int]$State.GraceMinutes) }
    $State.Status = 'countdown'
    $State.CompletionReason = $ScheduleReason
    $State.CountdownStartedUtc = $now.ToString('o')
    $State.ShutdownAtUtc = $shutdownAt.ToString('o')
    Save-StateUnsafe -State $State
    Write-NightLog "countdown-started dryRun=$([bool]$State.DryRun) reason=$ScheduleReason atUtc=$($shutdownAt.ToString('o'))"
}

function Invoke-Arm {
    $nowUtc = [datetime]::UtcNow
    $armResult = @{ State = $null }
    Invoke-WithStateLock {
        $state = Get-StateUnsafe
        if ($null -ne $state -and $state.Status -in @('armed', 'waiting-window', 'scheduling', 'countdown')) {
            if ($state.Version -eq 2 -and $nowUtc -lt (Get-CustodyDeadline -State $state) -and -not $Force) {
                $armResult.State = $state
                return
            }
            Cancel-StateUnsafe -State $state -CancelReason 'replaced-on-explicit-arm'
        }
        $state = [pscustomobject]@{
            Version = 2; Status = 'armed'; SessionId = $SessionId
            ArmedAtUtc = $nowUtc.ToString('o'); LastActivityUtc = $nowUtc.ToString('o')
            GraceMinutes = $GraceMinutes; FallbackMinutes = $FallbackMinutes; HardLimitMinutes = $HardLimitMinutes
            NightStartHour = $NightStartHour; NightEndHour = $NightEndHour
            DryRun = [bool]$DryRun; UserInputCancels = $true; WatchdogPid = 0
            CompletionReason = $null; CountdownStartedUtc = $null; ShutdownAtUtc = $null; Error = $null
            CancelledAtUtc = $null; CancelReason = $null
        }
        Save-StateUnsafe -State $state
        $armResult.State = $state
        Write-NightLog "armed session=$SessionId grace=$GraceMinutes fallback=$FallbackMinutes expiry=$((Get-CustodyDeadline -State $state).ToString('o')) dryRun=$DryRun"
    } | Out-Null
    if (-not $NoWatchdog -and -not $armResult.State.DryRun) { [void](Start-WatchdogProcess) }
    $armResult.State
}

function Invoke-Heartbeat {
    Invoke-WithStateLock {
        Update-ActiveTurnUnsafe -Stopped $false
        $state = Get-StateUnsafe
        if ($null -eq $state -or $state.Status -notin @('armed', 'waiting-window', 'scheduling', 'countdown')) { return }
        if ($state.Version -ne 2 -or [datetime]::UtcNow -ge (Get-CustodyDeadline -State $state)) {
            Cancel-StateUnsafe -State $state -CancelReason 'custody-expired'
            return
        }
        if ($state.Status -eq 'countdown') {
            Reset-CountdownUnsafe -State $state -ActivityReason 'codex-activity'
        }
        else {
            $state.LastActivityUtc = [datetime]::UtcNow.ToString('o')
            $state.CompletionReason = 'activity-resumed'
            Save-StateUnsafe -State $state
        }
    } | Out-Null
}

function Invoke-Complete {
    Invoke-WithStateLock {
        if ($Reason -eq 'codex-stop-hook') { Update-ActiveTurnUnsafe -Stopped $true }
        $state = Get-StateUnsafe
        if ($null -eq $state -or $state.Status -notin @('armed', 'waiting-window', 'scheduling', 'countdown')) { return }
        if ($state.Version -ne 2 -or [datetime]::UtcNow -ge (Get-CustodyDeadline -State $state)) {
            Cancel-StateUnsafe -State $state -CancelReason 'custody-expired'
            return
        }
        if ($state.Status -eq 'countdown') {
            Reset-CountdownUnsafe -State $state -ActivityReason 'codex-stop-observed'
        }
        $state.LastActivityUtc = [datetime]::UtcNow.ToString('o')
        if (Test-SessionMatch -State $state -CandidateSessionId $SessionId) {
            $state.CompletionReason = 'task-complete'
        }
        Save-StateUnsafe -State $state
    } | Out-Null
}

function Invoke-Cancel {
    $result = @{ State = $null }
    Invoke-WithStateLock {
        $state = Get-StateUnsafe
        if ($null -eq $state) { return }
        $cancelReason = if ([string]::IsNullOrWhiteSpace($Reason)) { 'manual' } else { $Reason }
        Cancel-StateUnsafe -State $state -CancelReason $cancelReason
        $result.State = $state
    } | Out-Null
    $result.State
}

function Get-CurrentStatus {
    $result = @{ State = $null; ActiveTurns = 0 }
    Invoke-WithStateLock {
        $result.State = Get-StateUnsafe
        $result.ActiveTurns = @(Get-ActiveTurnsUnsafe).Count
    } | Out-Null
    $state = $result.State
    if ($null -eq $state) { return [pscustomobject]@{ Status = 'not-configured'; StatePath = $StatePath; ActiveTurnCount = $result.ActiveTurns } }
    $remaining = $null
    if ($state.ShutdownAtUtc) {
        $remaining = [Math]::Max(0, [int](([datetime]$state.ShutdownAtUtc).ToUniversalTime() - [datetime]::UtcNow).TotalSeconds)
    }
    return [pscustomobject]@{
        Status = $state.Status; SessionId = $state.SessionId; ArmedAtUtc = $state.ArmedAtUtc
        ExpiresAtUtc = (Get-CustodyDeadline -State $state).ToString('o')
        LastActivityUtc = $state.LastActivityUtc; ShutdownAtUtc = $state.ShutdownAtUtc; RemainingSeconds = $remaining
        GraceMinutes = $state.GraceMinutes; FallbackMinutes = $state.FallbackMinutes
        ActiveTurnCount = $result.ActiveTurns; WatchdogPid = $state.WatchdogPid
        WatchdogAlive = (Get-ProcessAlive -ProcessId ([int]$state.WatchdogPid)); InNightWindow = (Test-NightWindow)
        CodexWorkProcessBusy = (Test-CodexWorkProcess)
        DryRun = $state.DryRun; CompletionReason = $state.CompletionReason; CancelReason = $state.CancelReason
        StatePath = $StatePath; LogPath = $LogPath
    }
}

function Initialize-NativeMethods {
    if ('CodexNightShutdown.NativeMethods' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
namespace CodexNightShutdown {
    public static class NativeMethods {
        [StructLayout(LayoutKind.Sequential)]
        public struct LASTINPUTINFO { public uint cbSize; public uint dwTime; }
        [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO plii);
        [DllImport("kernel32.dll")] public static extern uint SetThreadExecutionState(uint esFlags);
        [DllImport("kernel32.dll")] public static extern ulong GetTickCount64();
    }
}
'@
}

function Get-UserIdleSeconds {
    Initialize-NativeMethods
    $info = New-Object CodexNightShutdown.NativeMethods+LASTINPUTINFO
    $info.cbSize = [System.Runtime.InteropServices.Marshal]::SizeOf($info)
    if (-not [CodexNightShutdown.NativeMethods]::GetLastInputInfo([ref]$info)) { throw "Unable to determine user input idle time." }
    $nowLow = [uint32]([CodexNightShutdown.NativeMethods]::GetTickCount64() -band [uint64]4294967295)
    $elapsed = [uint32](([uint64]$nowLow + [uint64]4294967296 - [uint64]$info.dwTime) % [uint64]4294967296)
    return ([double]$elapsed / 1000.0)
}

function Set-KeepAwake {
    param([bool]$Enabled)
    Initialize-NativeMethods
    $flags = if ($Enabled) { [Convert]::ToUInt32('80000001', 16) } else { [Convert]::ToUInt32('80000000', 16) }
    [void][CodexNightShutdown.NativeMethods]::SetThreadExecutionState($flags)
}

function Invoke-WatchdogStep {
    param([int]$ExpectedWatchdogPid = 0)
    $result = @{ Continue = $false }
    Invoke-WithStateLock {
        $state = Get-StateUnsafe
        if ($null -eq $state -or $state.Status -notin @('armed', 'waiting-window', 'scheduling', 'countdown')) { return }
        if ($ExpectedWatchdogPid -gt 0 -and $state.WatchdogPid -ne $ExpectedWatchdogPid) { return }
        if ($state.Version -ne 2 -or [datetime]::UtcNow -ge (Get-CustodyDeadline -State $state)) {
            Cancel-StateUnsafe -State $state -CancelReason 'custody-expired'
            return
        }
        $result.Continue = $true
        $busy = @(Get-ActiveTurnsUnsafe).Count -gt 0 -or (Test-CodexWorkProcess)
        if ($state.Status -eq 'countdown') {
            $now = [datetime]::UtcNow
            $countdownAge = ($now - ([datetime]$state.CountdownStartedUtc).ToUniversalTime()).TotalSeconds
            if ($state.UserInputCancels -and (Get-UserIdleSeconds) -lt $countdownAge) {
                Cancel-StateUnsafe -State $state -CancelReason 'user-input'
                $result.Continue = $false
                return
            }
            if ($busy) {
                Reset-CountdownUnsafe -State $state -ActivityReason 'codex-activity'
                return
            }
            if (-not (Test-NightWindow)) {
                Cancel-StateUnsafe -State $state -CancelReason 'night-window-ended'
                $result.Continue = $false
                return
            }
            if ($now -ge ([datetime]$state.ShutdownAtUtc).ToUniversalTime()) {
                # Consume the one-shot authorization before performing the action.
                $state.Status = if ($state.DryRun) { 'dry-run-complete' } else { 'shutdown-requested' }
                Save-StateUnsafe -State $state
                if (-not $state.DryRun) { Invoke-SystemShutdown }
                Write-NightLog "countdown-complete dryRun=$($state.DryRun)"
                $result.Continue = $false
            }
            return
        }
        if ($busy) {
            $state.LastActivityUtc = [datetime]::UtcNow.ToString('o')
            Save-StateUnsafe -State $state
            return
        }
        $quietMinutes = ([datetime]::UtcNow - ([datetime]$state.LastActivityUtc).ToUniversalTime()).TotalMinutes
        $taskCompleted = $state.SessionId -ne '*' -and $state.CompletionReason -eq 'task-complete'
        if ($taskCompleted -or $quietMinutes -ge [int]$state.FallbackMinutes) {
            $why = if ($taskCompleted) { 'task-complete' } else { 'inactive-timeout' }
            Invoke-ScheduleShutdownUnsafe -State $state -ScheduleReason $why
        }
    } | Out-Null
    return $result.Continue
}

function Invoke-Watchdog {
    Write-NightLog "watchdog-loop-enter pid=$PID"
    try {
        while (Invoke-WatchdogStep -ExpectedWatchdogPid $PID) {
            Set-KeepAwake -Enabled $true
            Start-Sleep -Seconds 5
        }
    }
    catch {
        Write-NightLog "watchdog-error error=$($_.Exception.Message)"
        # An error cannot leave an OS shutdown timer running.
        Invoke-WithStateLock {
            $state = Get-StateUnsafe
            if ($null -ne $state -and $state.Status -in @('armed', 'countdown', 'shutdown-requested')) {
                $state.Status = 'error'
                $state.Error = 'Watchdog failed; custody stopped.'
                Save-StateUnsafe -State $state
            }
        } | Out-Null
        throw
    }
    finally {
        Set-KeepAwake -Enabled $false
        if ($null -ne $script:CountdownNotice) { $script:CountdownNotice.Dispose() }
        Write-NightLog "watchdog-loop-exit pid=$PID"
    }
}

if (-not (Test-Path -LiteralPath $BasePath)) { New-Item -ItemType Directory -Force -Path $BasePath | Out-Null }
switch ($Action) {
    'arm'       { Invoke-Arm | ConvertTo-Json -Depth 6 }
    'heartbeat' { Invoke-Heartbeat }
    'complete'  { Invoke-Complete }
    'cancel'    { Invoke-Cancel | ConvertTo-Json -Depth 6 }
    'status'    { Get-CurrentStatus | ConvertTo-Json -Depth 6 }
    'watchdog'  { Invoke-Watchdog }
}
