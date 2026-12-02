# Techloq Uninstaller

Focused elevated WPF app containing only the Techloq inventory, guarded full one-reboot uninstall, standalone live cleanup recovery, and result/log review workflows from EndpointLabManager v3.5.4.

## Safety model
- Inventory first.
- Full uninstall creates an exact tpd.sys hash-deny policy and verified SYSTEM startup cleanup task.
- Cleanup occurs only after post-reboot Code Integrity event 3077 plus stopped/absent tpd verification.
- Failed verification preserves the policy, state, and task for recovery.
- Standalone cleanup only performs validated artifact cleanup and never deploys a new policy, creates a task, or reboots.
- Exact uninstall registration/cache, certificate, extensions, Start Menu, known firewall values, validated transient firewall rules, and positively identified mia temporary directories are handled using the v3.5.4 checks.

Upload the complete folder, including `.github`, to a new GitHub repository. A push to `main` automatically validates PowerShell (including the generated child cleanup), publishes a self-contained x64 EXE, and uploads it as an Actions artifact.

Version 1.0.2 intentionally skips transient `TechloqFilterSetup` firewall-rule deletion because the discovered rule can be stale or installer-owned. Cleanup continues through every remaining artifact and reports final Remaining/Unknown results after all checks. Inventory now treats missing firewall registry values and optional uninstall properties as NotFound instead of StrictMode errors.
