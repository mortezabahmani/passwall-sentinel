# Contributing

Small project, plain rules. The code runs as root on a home router, so changes that touch PassWall 2 need extra care: a bad apply can take the whole LAN offline.

## Setup

```sh
git clone https://github.com/mortezabahmani/passwall-sentinel.git
cd passwall-sentinel
sh scripts/check.sh        # syntax + unit tests + defaults consistency
```

`check.sh` needs `sh`, `python3`, `node` and a Lua 5.1 interpreter (`lua` or `lua5.1`) for the unit tests. On Debian/Ubuntu: `sudo apt install lua5.1 nodejs python3`. There is no CI service wired up (and none is needed): run `check.sh` before pushing. The installer can also be dry-run into a staging root without touching the host:

```sh
PWS_INSTALL_ROOT=/tmp/rootfs sh install.sh
```

## Rules that matter here

- **Never restart PassWall 2 from a test you are connected through** without saying so in the PR. `apply`, `rollback` and failover all restart it (~40 s of dropped clients).
- Health sampling (`pwsentinel health`) is read-only and safe to run anywhere; benchmarks spawn ephemeral per-node SOCKS listeners on loopback and do not touch the active tunnel.
- Defaults live in `files/usr/share/pwsentinel/defaults.lua`. If you change one, change the shipped UCI file and the LuCI form default too — `check.sh` fails otherwise.
- BusyBox `sleep` on OpenWrt rejects fractional seconds (`sleep 0.2` errors). Use whole seconds.
- Keep the CLI surface stable: LuCI calls `start-*`/`*-status`, the log markers (`__BENCHMARK_COMPLETE__` etc.), state file names under `/var/run/pwsentinel/`, and health exit codes `0/2/3/4/75`.

## Releases

Cut locally, no GitHub Actions involved: bump `VERSION`, add the `CHANGELOG.md` entry, commit, then `sh scripts/release.sh`. It tags, builds `passwall-sentinel-<version>.tar.gz` + sha256 from the tag, and publishes the GitHub Release via `gh`.

## Commits

Imperative subject, wrap body at ~72 chars, say *why* — especially for behaviour changes around apply/failover/bypass. Bump `VERSION` and add a `CHANGELOG.md` entry for user-visible changes.

## Testing on a real router

1. Back up first: `cp -a /usr/share/pwsentinel /root/backup-$(date +%s)` (and `/etc/config/pwsentinel`).
2. Deploy with `scp`, syntax-check every Lua file with `loadfile` before restarting anything.
3. Smoke-test in this order: `pwsentinel version`, `pwsentinel status`, `pwsentinel health`. Only then consider benchmark/apply.
4. If something breaks: restore the backup files and reload rpcd. The snapshot taken by apply (`/etc/pwsentinel/backup_passwall2.uci`) is your PassWall 2 rollback.
