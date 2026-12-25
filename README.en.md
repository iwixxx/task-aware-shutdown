# Task-aware Shutdown for Windows

**English** · [简体中文](README.md)

Going to bed while Codex is still working? Ask it to shut down your PC once all observed tasks have finished. The tool waits for an idle period, starts a countdown you can cancel, then asks Windows to shut down.

A Codex skill and event hooks on Windows handle requests and track activity. If you already control Codex on this PC from your phone, you can send the request remotely. This project provides no remote access service of its own and cannot track progress in arbitrary applications.

**Shutdown affects the entire PC.** Save your files first. Leave the tool off if downloads, rendering jobs, training runs, or other unmonitored work are still running. By default, shutdown is allowed only from midnight through 07:59 local time.

## Install and test safely

1. Use Windows PowerShell 5.1 and a Codex client that supports command hooks. Place the repository in `~/.codex/skills/night-shutdown`, in a writable directory accessible only to your account. Check for an existing installation first to avoid overwriting it or running two copies.
2. Review the scripts, then run the simulation below from the repository directory. It writes mock state to a fresh temporary directory and uses `-DryRun -NoWatchdog` so no watchdog starts. After the test, you can remove the temporary directory shown in the output.

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\SmokeTest.ps1
~~~

3. Replace all four example paths in [hooks.example.json](hooks.example.json) with absolute paths. Keep the doubled backslashes required by JSON. Merge the four event commands into `hooks.json` in your Codex user configuration directory, preserving existing hooks. Trust only commands you have reviewed. Enable, approve, and reload hooks as required by your client.
4. **Leave shutdown disarmed.** Run an ordinary Codex task. From a separate terminal, use the status command below to verify that `ActiveTurnCount` rises during the task and returns to its previous value after `Stop`. Do not arm shutdown if events are missing, the count is wrong, or your client lacks hook support.

## Request or cancel shutdown

In a new task, explicitly request something like “$night-shutdown, finish and verify this work, then shut down once all Codex tasks are idle.” The skill uses global mode. Mentioning the skill name alone does not authorize shutdown.

From a separate PowerShell window in the installation directory, run the first command to check status or the second to revoke authorization immediately. After cancelling, check status again for `cancelled`. Once the request reaches Windows, cancellation may be too late.

~~~powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\NightShutdown.ps1 -Action status
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\NightShutdown.ps1 -Action cancel
~~~

## How completion is detected

- **Global mode** (`-SessionId '*'`) requires all observed turns to end, no monitored Codex child processes to remain, and 25 uninterrupted minutes of inactivity. A 10-minute countdown can then start if it fits within the local 00:00–07:59 window. Authorization expires after six hours or at the next 08:00, whichever comes first.
- **Session mode** accepts a specific session ID. A matching `Stop` or `complete` marks the task complete, allowing the countdown to start as soon as the system is idle. If the ID is omitted, any session can match. Without a completion signal, a 25-minute idle period serves as a fallback. A turn can stop after a failure or while awaiting confirmation. The tool cannot verify the outcome.
- **Countdown.** The watchdog checks roughly every five seconds and tries to prevent automatic sleep while running. New activity resets the timer. Keyboard or mouse input during the countdown revokes authorization. Tray notifications may be hidden. The script runs its own countdown and requests shutdown immediately at the end without forcing applications to close. Do not rely on a Windows countdown or notification to cancel.
- **Limits.** Only reported events and some descendants of `codex.exe` are visible. Background services may block shutdown indefinitely. Detached jobs and missing events may go unnoticed. Recovery after invalid state, watchdog exit, or a reboot is not guaranteed. Check `WatchdogAlive`, `DryRun`, and local logs. Cancel any previous authorization before deciding whether to rearm. Do not edit state files by hand.

## Disable or uninstall

Cancel shutdown and confirm that `WatchdogAlive` is `false`. Remove the four hook commands, reload Codex, then remove the tool directory. Keep `state.json`, `activity.json`, and logs private because they can contain session identifiers or paths. No system service or scheduled task is required.

The simulation covers the controller entry point, submission and stop events, status queries, and cancellation. Actual shutdown, native notifications, and hook compatibility across clients remain unverified.
