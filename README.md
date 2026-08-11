# Domain VPN Routing UI

## Architecture

This is a standalone, LAN-bound UI. It does not modify the ASUS administration UI, the existing routing script, or any cron entry.

- A dedicated firmware BusyBox `httpd` process binds only to the router LAN IPv4 address. The default TCP port is `8088`; set `DOMAIN_VPN_UI_PORT` during installation to choose another unprivileged port.
- `www/index.html` is a single static HTML/CSS/JavaScript page.
- `www/cgi-bin/domain-vpn.cgi` is the only API. It owns validation, duplicate removal, exact-line deletion, locking, atomic replacement, CSRF checks, JSON escaping, and a second LAN-source check.
- The policy path is fixed at `/jffs/configs/domain_vpn_routing/policy_Blocked_domainlist` and must already be a safe regular file before installation.
- Apply invokes only `/jffs/scripts/domain_vpn_routing.sh querypolicy all`.
- Runtime state (PID, lock, CSRF token, and the generated origin) stays outside the web root under `/var/run/domain-vpn-ui`.
- The service runs as root because the fixed Apply operation is expected to update privileged routing state. The attack surface is kept to one strictly parsed CGI, a LAN-only bind, and no command construction.

`ponytail:` Running a web CGI as root is the ceiling for this minimal standalone version. Move Apply behind a least-privilege privileged broker, or use a verified authenticated ASUS/Merlin integration, before exposing more operations. Never expose this service through WAN, port forwarding, or a reverse proxy.

## Complete file tree

```text
domain-vpn-ui/
├── README.md
├── router-probe.sh
├── server.sh
├── install.sh
├── uninstall.sh
├── self-check.sh
└── www/
    ├── index.html
    └── cgi-bin/
        └── domain-vpn.cgi
```

## Router prerequisite discovery

Run the read-only probe over an SSH session before installation:

```sh
chmod 700 router-probe.sh
./router-probe.sh
```

Installation is supported only when the probe confirms all of the following:

1. The session is UID 0, JFFS is enabled, custom scripts are enabled, and `/jffs` is writable.
2. `nvram` exposes valid `lan_ipaddr` and contiguous `lan_netmask` values.
3. A firmware or Entware BusyBox binary with the `httpd` applet is available at `/bin/busybox`, `/usr/bin/busybox`, or `/opt/bin/busybox`.
4. A `hexdump` applet/command is available for the 32-byte CSRF token. A standalone `hexdump` is not required when the selected BusyBox provides it.
5. `wget` and `cksum` are available for the install-time CGI check and safe startup-file replacement.
6. The existing routing script is a non-symlink executable file.
7. The existing policy file is a non-symlink, readable, writable regular file. The installer never creates or empties this file.
8. Entware status is reported via `/opt/bin/opkg`. Entware is optional; no package is installed by this project.

The probe checks `httpd --help` for applet availability but does not mutate the router. The installer then starts the server and performs an actual local GET of the CGI endpoint; a failed CGI check rolls the installation back.

If no suitable BusyBox `httpd` is present, stop. Do not install a package or alter the router merely to satisfy this version; select and verify a lightweight server first.

## Local self-check

Run the production CGI's isolated, filesystem-only check before transfer and again after any local edit:

```sh
./domain-vpn-ui/self-check.sh
```

It tests lowercase normalization, duplicate removal, invalid-domain rejection, exact-line deletion, and atomic policy replacement. It never uses the fixed `/jffs` paths unless the CGI is run without its explicit `--self-check` argument.

## Install on the router

The following assumes Windows OpenSSH, an SSH-enabled router, and a router LAN address of `192.168.50.1`. Replace that address and the SSH account as needed. Run the copy command from the directory containing `domain-vpn-ui/`:

```powershell
scp -r .\domain-vpn-ui admin@192.168.50.1:/tmp/
ssh admin@192.168.50.1 "chmod 700 /tmp/domain-vpn-ui/*.sh && /tmp/domain-vpn-ui/router-probe.sh"
ssh admin@192.168.50.1 "DOMAIN_VPN_UI_PORT=8088 /tmp/domain-vpn-ui/install.sh --confirm"
```

The installer:

- stages the server and web files under `/jffs/addons/domain-vpn-ui`;
- starts the root-owned, LAN-address-bound server;
- verifies `GET /cgi-bin/domain-vpn.cgi` locally with `wget`;
- atomically adds one marked block to `/jffs/scripts/services-start`; and
- rolls back the add-on and running process if verification or startup-file replacement fails.

If `/jffs/scripts/services-start` already exists, it must be a regular executable non-symlink file. If it does not exist, the installer creates an executable file containing the managed block. The installer refuses an existing add-on or any pre-existing `domain-vpn-ui` startup reference; use the uninstaller before reinstalling.

For a different port, use the same value in the install command and URL, for example:

```sh
DOMAIN_VPN_UI_PORT=8090 /tmp/domain-vpn-ui/install.sh --confirm
```

Do not create the policy file manually for this UI. Restore or initialize it through the existing Domain VPN Routing setup first, then rerun the probe.

## Open the UI

Get the exact URL from the router:

```sh
LAN_IP=$(nvram get lan_ipaddr)
printf 'http://%s:8088/\n' "$LAN_IP"
```

Open that numeric LAN URL from a client on the same LAN subnet. Do not use the WAN address, a port-forwarded address, a guest/Wi-Fi-isolated network, or a hostname that produces a different `Host` header. The page and CGI both enforce the expected LAN origin and source subnet.

A direct read-only API check from a Windows LAN client is optional:

```powershell
Invoke-WebRequest -UseBasicParsing http://192.168.50.1:8088/cgi-bin/domain-vpn.cgi
```

A successful response contains JSON with `ok: true`, a 64-character CSRF token, and the normalized domain list. The browser page uses that token for all mutations.

## Behavioral verification

Before changing the policy through the UI, record the routing script and scheduled jobs:

```sh
POLICY=/jffs/configs/domain_vpn_routing/policy_Blocked_domainlist
ROUTING=/jffs/scripts/domain_vpn_routing.sh
ROUTING_BEFORE=$(cksum "$ROUTING")
CRON_BEFORE=$(cru l 2>/dev/null || true)
printf 'routing: %s\n' "$ROUTING_BEFORE"
printf 'cron:\n%s\n' "$CRON_BEFORE"
```

Then verify each operation from the UI:

1. **Read:** the displayed list matches the existing policy, normalized to lowercase.
2. **Add:** enter `Example.COM`; the result is `example.com`. Adding it again does not create a duplicate.
3. **Reject:** try `bad_domain`, a URL, or an IP address; the server rejects it.
4. **Delete:** remove one entry and confirm that only that exact normalized line is removed.
5. **Save:** save the displayed list and confirm the response says the list was committed.
6. **Apply:** click **Apply routing policy**, confirm the prompt, and require the success response. This runs only `/jffs/scripts/domain_vpn_routing.sh querypolicy all`.

After the test, verify that only an explicit policy mutation changed the policy file and that the routing script and cron output are unchanged:

```sh
[ "$ROUTING_BEFORE" = "$(cksum "$ROUTING")" ] || echo 'ERROR: routing script changed'
CRON_AFTER=$(cru l 2>/dev/null || true)
[ "$CRON_BEFORE" = "$CRON_AFTER" ] || echo 'ERROR: cron configuration changed'
printf 'startup references:\n'
grep -F 'domain-vpn-ui' /jffs/scripts/services-start
```

The existing 15-minute job remains the only scheduled job. This UI does not create full-tunnel rules, edit generated VPN rules, or rewrite the routing script. Confirm the actual VPN behavior using the existing routing script's normal logs and routing checks on the router.

For reboot persistence, reboot only during a maintenance window, then open the same URL after the router finishes booting. The marked `services-start` block starts the UI; it does not invoke the routing script or add a second cron job.

## Uninstall

Keep a copy of the bundle on `/tmp` or transfer it again, then run:

```sh
/tmp/domain-vpn-ui/uninstall.sh --confirm
```

The uninstaller stops the managed server, removes only the exact marked startup block, and deletes only `/jffs/addons/domain-vpn-ui` and `/var/run/domain-vpn-ui`. It preserves the policy file, `/jffs/scripts/domain_vpn_routing.sh`, cron configuration, and generated VPN rules. It refuses to edit an ambiguous or concurrently changed startup file.

## Safety boundary

The installer may add only this add-on directory and one marked startup block in `/jffs/scripts/services-start`. It must not edit:

- `/jffs/scripts/domain_vpn_routing.sh`
- cron jobs
- generated VPN rules
- any Domain VPN Routing configuration other than the policy list after an explicit UI mutation

The API accepts only fixed actions and fixed paths. Domain input is validated server-side, normalized to lowercase, deduplicated, and bounded. Writes use a lock and same-filesystem atomic replacement. Never expose this service through WAN, port forwarding, or a reverse proxy; LAN reachability is the only access control in this standalone version.

ASUS administration-menu integration is deliberately deferred until the standalone file and routing behavior has been tested on the target router.
