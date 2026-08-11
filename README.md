# Domain VPN Routing UI

## Supported architecture

This project adds one authenticated **VPN > Domain VPN** page to the existing Asuswrt-Merlin administration UI. It does not run another HTTP server, open another TCP port, restart ASUS `httpd`, or change the router's administration-server configuration.

The native path uses:

- `native/domain-vpn-ui.asp` as a custom `userN.asp` page;
- the firmware's authenticated `/start_apply.htm` endpoint;
- only the fixed service action `start_domainvpnui`;
- `/jffs/scripts/service-event` to dispatch only `start domainvpnui`;
- `www/cgi-bin/domain-vpn.cgi --native-event` as the shared backend; and
- `native.sh` for install, startup restoration, event dispatch, and removal.

The backend can modify only:

```text
/jffs/configs/domain_vpn_routing/policy_Blocked_domainlist
```

Apply invokes only:

```text
/jffs/scripts/domain_vpn_routing.sh querypolicy all
```

It never constructs a shell command, accepts a filesystem path, edits the routing script or cron, or changes generated VPN rules directly.

The page inherits the ASUS administration login and same-origin protections. Keep **Web Access from WAN** disabled so the administration UI, including this page, remains LAN-only.

## Files

```text
domain-vpn-ui/
├── README.md
├── native.sh
├── native-probe.sh
├── self-check.sh
├── native/
│   └── domain-vpn-ui.asp
└── www/
    └── cgi-bin/
        └── domain-vpn.cgi
```

The repository also retains the earlier standalone files (`install.sh`, `uninstall.sh`, `server.sh`, `router-probe.sh`, and `www/index.html`). That architecture is unsupported on the tested RT-AX68U firmware; see **Legacy standalone blocker** below.

## Safety behavior

- Domain input is normalized to lowercase and validated server-side.
- Domains must contain at least two labels and be at most 253 bytes.
- Labels are 1–63 bytes and contain only lowercase letters, digits, and interior hyphens.
- The final label must contain a letter.
- Duplicate domains are removed.
- Delete removes only an exact normalized line.
- The policy is limited to 65,535 bytes and 2,000 normalized domains.
- Policy changes use a PID-owned lock with stale-lock recovery.
- Replacement uses a temporary file beside the policy and an atomic `mv` on the same filesystem.
- Native requests use a one-time 64-character CSRF token rotated while holding the policy lock.
- State responses include the submitted 10–20 digit request ID so the page accepts only the matching result.
- The page renders domains with `textContent`, not `innerHTML`.
- Menu changes are serialized with `/tmp/addonwebui.lock` and preserve other add-ons' entries.
- Hook changes use exact marked blocks, shell syntax checks, `md5sum` concurrency checks, and rollback.
- Installation does not alter the policy content. Only an explicit Add or Remove action does.

Persistent installed files are limited to:

```text
/jffs/addons/domain-vpn-ui/native.sh
/jffs/addons/domain-vpn-ui/backend.sh
/jffs/addons/domain-vpn-ui/domain-vpn-ui.asp
/jffs/addons/domain-vpn-ui/page-slot
```

Runtime state is limited to the selected `userN.asp` page and title, `/ext/domain-vpn-ui/state.json`, `/var/run/domain-vpn-ui/native-token`, and the shared runtime menu copy.

## Local checks

Run these from the `domain-vpn-ui` directory in a POSIX shell, such as Git Bash:

```sh
set -e
sh -n native.sh
sh -n native-probe.sh
sh -n www/cgi-bin/domain-vpn.cgi
sh self-check.sh
sh www/cgi-bin/domain-vpn.cgi --native-self-check
sh native.sh self-check
```

Expected successful output includes:

```text
self-check: ok
native UI: CSRF validation failed
native self-check: ok
lifecycle self-check: ok
```

The CSRF failure line is intentional: the native self-check replays an expired one-time token and requires rejection.

## Read-only router probe

The current `native-probe.sh` must pass on the target router immediately before every installation. An earlier probe result is not sufficient after changing the bundle.

The probe is read-only. It checks:

- UID 0 and enabled writable JFFS scripts;
- Merlin's `am_addons` support;
- a safe `/www/user` target below `/tmp`;
- an unused `user1.asp` through `user20.asp` slot with no title collision;
- one supported VPN menu block with no Domain VPN conflict;
- a safe runtime menu and shared WebUI lock;
- `/start_apply.htm`, `amng_custom`, and custom-settings firmware support;
- `/sbin/rc` service-event dispatch support;
- executable, newline-terminated, shell-parseable, conflict-free hooks;
- an unused install prefix and custom-settings namespace;
- safe existing policy and routing-script files; and
- `md5sum`, `mount`, `umount`, `flock`, and `hexdump` (standalone or BusyBox applet).

Temporary files are allocated internally with `mkdir` and `/dev/urandom` hex suffixes; `mktemp` is not required because some firmware builds lack it.

The probe does not edit JFFS, hooks, settings, menus, the policy, routing rules, or cron.

## Upload and probe

The examples assume Windows OpenSSH, SSH port `22`, router address `192.168.50.1`, and account `admin`. Run the upload from the directory containing `domain-vpn-ui`:

```powershell
scp -O -P 22 -r .\domain-vpn-ui admin@192.168.50.1:/tmp/
```

`-O` forces legacy SCP because this router references a missing `/opt/libexec/sftp-server`. It does not change the router's SSH configuration.

Make only the required uploaded scripts executable, then run the read-only probe:

```powershell
ssh -p 22 admin@192.168.50.1 "chmod 700 /tmp/domain-vpn-ui/native.sh /tmp/domain-vpn-ui/native-probe.sh /tmp/domain-vpn-ui/www/cgi-bin/domain-vpn.cgi && sh /tmp/domain-vpn-ui/native-probe.sh"
```

Stop unless the final line is exactly:

```text
Result: native WebUI prerequisites passed.
```

A failed probe is the stopping point. Remove only the temporary upload; do not run an installer or uninstaller:

```powershell
ssh -p 22 admin@192.168.50.1 "rm -rf /tmp/domain-vpn-ui"
```

## Install

Before installation, record the routing-script and cron state:

```powershell
ssh -p 22 admin@192.168.50.1 "md5sum /jffs/scripts/domain_vpn_routing.sh > /tmp/domain-vpn-ui-routing.before && cru l > /tmp/domain-vpn-ui-cron.before 2>/dev/null"
```

Only after the current native probe passes, install with:

```powershell
ssh -p 22 admin@192.168.50.1 "/tmp/domain-vpn-ui/native.sh install --confirm"
```

The installer runs syntax and native backend checks again, reruns the probe, stages files on JFFS, registers and verifies the runtime page, then atomically updates `service-event` and `services-start`. If a later step fails, it restores any committed hook, menu, page, and installed-file changes. It never restarts `httpd`.

Successful output ends with:

```text
Installed and verified the native authenticated Domain VPN UI.
Open the router administration UI, then select VPN > Domain VPN.
The policy content, routing script, generated rules, and cron configuration were not modified.
```

## Use and verify

Sign in to the normal router administration UI from the LAN and open **VPN > Domain VPN**.

Verify:

1. **Reload** displays the current normalized policy.
2. **Add** converts `Example.COM` to `example.com` and does not duplicate it.
3. Invalid values such as `bad_domain`, URLs, and IP addresses are rejected.
4. **Remove** deletes only the selected exact domain after confirmation.
5. **Apply** asks for confirmation and invokes only the existing `querypolicy all` operation.

Inspect native registration and state over SSH:

```sh
cat /jffs/addons/domain-vpn-ui/page-slot
WEB_ROOT=$(readlink /www/user)
cat "$WEB_ROOT/domain-vpn-ui/state.json"
grep -F 'Domain VPN' /tmp/menuTree.js
grep -F 'domain-vpn-ui-native' /jffs/scripts/service-event /jffs/scripts/services-start
```

After UI testing, verify that the routing script and cron are unchanged:

```sh
ROUTING_AFTER=$(md5sum /jffs/scripts/domain_vpn_routing.sh)
ROUTING_BEFORE=$(cat /tmp/domain-vpn-ui-routing.before)
[ "$ROUTING_AFTER" = "$ROUTING_BEFORE" ] || echo 'ERROR: routing script changed'
cru l > /tmp/domain-vpn-ui-cron.after 2>/dev/null
CRON_BEFORE=$(md5sum /tmp/domain-vpn-ui-cron.before | awk '{print $1}')
CRON_AFTER=$(md5sum /tmp/domain-vpn-ui-cron.after | awk '{print $1}')
[ "$CRON_AFTER" = "$CRON_BEFORE" ] || echo 'ERROR: cron configuration changed'
```

The UI does not create a second schedule. The existing 15-minute Domain VPN Routing job remains responsible for its normal scheduled behavior.

At boot, the exact marked `services-start` block invokes `native.sh start`. This restores the page, state, and menu only; it does not apply policy or create routing rules.

## Uninstall

Run the installed lifecycle manager:

```sh
/jffs/addons/domain-vpn-ui/native.sh uninstall --confirm
```

The uninstaller removes only:

- its exact marked blocks from `service-event` and `services-start`;
- its exact VPN menu entry;
- its selected runtime page and title;
- its token and state files;
- all `domainvpnui_` custom-setting keys; and
- the four owned files under `/jffs/addons/domain-vpn-ui`.

It refuses ambiguous marker blocks, unexpected files, symlinks, or concurrent hook/settings changes. Rollback restores committed changes if later cleanup fails. The policy, routing script, generated VPN rules, cron jobs, unrelated hook content, unrelated menu entries, and unrelated settings are preserved.

Verify removal:

```sh
[ ! -e /jffs/addons/domain-vpn-ui ] || echo 'ERROR: add-on directory remains'
! grep -F 'domain-vpn-ui-native' /jffs/scripts/service-event /jffs/scripts/services-start
! grep -F 'Domain VPN' /tmp/menuTree.js
```

The temporary upload may then be removed:

```sh
rm -rf /tmp/domain-vpn-ui
```

## Legacy standalone blocker

The earlier standalone design requires a BusyBox `httpd` applet and `cksum`. ASUSWRT-Merlin RT-AX68U `3004.388.12_0` provides neither, and Entware is absent. `/usr/sbin/httpd` is the proprietary ASUS administration server and must never be restarted, repointed, or treated as arbitrary shell-CGI support.

Therefore `install.sh` is unsupported on this tested router. Do not install a package merely to satisfy it. Use the native authenticated workflow above only after the current `native-probe.sh` passes.
