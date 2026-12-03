# Techloq Uninstaller 1.1.0

Focused elevated WPF app for inventory, guarded one-reboot uninstall, canonical cleanup, verification, and explicit recovery.

## Safe architecture
- `Techloq-Uninstall-Common.ps1` centralizes exact product fingerprints, safe registry-property access, state handling, and shared results.
- `Techloq-PostBoot-Cleanup-Recovery.ps1` is the single canonical cleanup implementation for both Cleanup Only and the SYSTEM startup task.
- The full uninstall copies the canonical cleanup and common module to `C:\Techloq-OneReboot`, parses them, records SHA-256 values in `State.json`, and schedules that exact staged file.
- No embedded `$child=@'...'@` cleanup copy remains.
- Explicit states include `PolicyPrepared`, `CleanupStaged`, `RebootRequired`, `BlockVerificationPending`, `CleanupPartial`, `FailedSafe`, `RemovalComplete`, and `RecoveryPolicyAndTaskRemoved`.
- `Recovery / Diagnose` reports exact PolicyId presence, task presence/state, `tpd` service output, recent Code Integrity 3077 evidence, and result files.
- `Remove policy + task` is a deliberate recovery action. It removes only the exact saved policy and cleanup task and performs no Techloq product cleanup.
- Cleanup remains fail-closed. Verification failure preserves recovery state instead of performing automatic rollback.
- Transient `TechloqFilterSetup` firewall-rule deletion and broad `mia*` temp enumeration remain skipped by design.
- Independent cleanup stages log progress and final Remaining/Unknown results.

Upload the complete folder, including `.github`, to the repository root. Pushes to `main` validate all five PowerShell files, validate the canonical-cleanup architecture, publish a self-contained x64 EXE, and upload it as a GitHub Actions artifact.

Version 1.1.2 fixes a real StrictMode runtime failure after service deletion. Cleanup now uses the shared safe uninstall-key helper, checks known firewall registry values through `PSObject.Properties[...]`, isolates each value in try/catch, suppresses `List.Add()` return values so verification JSON no longer contains interleaved null entries, and records the exact failing script line in failed-safe state/results.

Version 1.1.3 follows a 15-pass static/source review. It tightens service-absence verification, archives the previous verification JSON before regeneration, records exact-policy removal state, and makes CI reject unsafe optional-property enumeration or dynamic firewall property access.

Version 1.2.0 restores the required scheduled post-boot gate: Code Integrity event 3077 plus stopped/absent `tpd` must both be verified before product deletion. Manual Cleanup never removes the policy or task. Scheduled cleanup alone can remove them after successful verification. Certificate cleanup uses exact certificate paths instead of enumerating entire stores. WPF cleanup/recovery operations can be stopped or closed, diagnosis/removal has bounded CiTool waits, deploy no longer pipes an empty line into CiTool, and State.json is preserved for inventory verification after rollback commands.

Version 1.3.0 verifies exact policy absence with bounded `CiTool -lp` before removing the cleanup task, handles an already-absent policy, expands final verification to all exact cleanup targets, changes inventory to exact certificate paths, removes the obsolete `-CleanupOnly` entry point, and bounds full deployment by requiring exact event 3099 / Status 0x0 within 60 seconds before task registration or reboot.
