---
name: night-shutdown
description: Manage one-shot Windows shutdown after Codex work, only on explicit user request. Also inspect or cancel custody.
---

Use Windows PowerShell with the absolute path to NightShutdown.ps1 beside this file.
Never arm for questions, examples, tests or a bare skill mention. Require an explicit request to shut down after this task, confirmed working activity hooks and no unrelated work at risk.

- Inspect with -Action status. Cancel promptly with -Action cancel and verify status.
- Before starting requested work, check for existing custody. Never replace it. Run -Action arm -SessionId '*' for the global quiet fallback. Verify DryRun is false and WatchdogAlive is true. Report the delay, expiry and cancellation command.
- The Stop hook records turn endings. Global mode waits for continuous idle even after Stop. If blocked, interrupted intentionally, awaiting input, or unable to verify success, cancel before ending the turn. On success check status and report it. Never call the OS power command directly.
