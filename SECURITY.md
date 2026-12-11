# Security policy

## Reporting a vulnerability

Please report privately via GitHub's **Security → Report a vulnerability** tab on this repository (private vulnerability reporting), not as a public issue. You will get an acknowledgement, and fixes are released as normal commits/tags.

## What is sensitive in reports — please redact

passwall-sentinel runs as root and reads your full PassWall 2 configuration. Anything you paste from a router can contain credentials. Before attaching logs or configs, remove:

- node UUIDs, passwords, subscription URLs and tokens
- `/etc/config/passwall2` contents (especially `uuid`, `password`, `private-key` fields)
- `/etc/pwsentinel/backup_passwall2.uci` (same thing, by design)
- router IPs, MAC addresses, DDNS hostnames and anything identifying your network

SHA-256 of a redacted log is fine; the raw log usually is not needed to reproduce a bug.

## Scope notes for reporters

- The LuCI page renders node remarks from subscriptions as text (escaped). If you find an unescaped interpolation, that is a security bug — please report it privately.
- `health_auto_failover` and `failsafe_emergency_disable` are off by default on purpose: they can restart or disable PassWall 2. Reports that they do exactly that under their documented conditions are expected behaviour, not vulnerabilities.
- The installer copies files as root; only run it from a checkout you trust.
