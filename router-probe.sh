#!/bin/sh

PATH=/bin:/usr/bin:/sbin:/usr/sbin:/opt/bin
LC_ALL=C
export PATH LC_ALL
unset CDPATH ENV BASH_ENV
umask 077

say() { printf '%s\n' "$*"; }
found_httpd=
probe_ok=1

valid_ipv4() {
    case $1 in
        ''|*[!0-9.]*) return 1 ;;
    esac
    awk -v value="$1" '
        BEGIN {
            if (split(value, octet, "[.]") != 4) exit 1
            for (i = 1; i <= 4; i++)
                if (octet[i] !~ /^[0-9]+$/ || octet[i] + 0 > 255) exit 1
        }
    '
}

valid_netmask() {
    valid_ipv4 "$1" || return 1
    awk -v value="$1" '
        BEGIN {
            if (split(value, octet, "[.]") != 4) exit 1
            zero = 0
            bits = 0
            for (i = 1; i <= 4; i++) {
                if (octet[i] == 255 && !zero) bits += 8
                else if (octet[i] == 254 && !zero) { bits += 7; zero = 1 }
                else if (octet[i] == 252 && !zero) { bits += 6; zero = 1 }
                else if (octet[i] == 248 && !zero) { bits += 5; zero = 1 }
                else if (octet[i] == 240 && !zero) { bits += 4; zero = 1 }
                else if (octet[i] == 224 && !zero) { bits += 3; zero = 1 }
                else if (octet[i] == 192 && !zero) { bits += 2; zero = 1 }
                else if (octet[i] == 128 && !zero) { bits += 1; zero = 1 }
                else if (octet[i] == 0) zero = 1
                else exit 1
            }
            exit(bits > 0 ? 0 : 1)
        }
    '
}

say 'Domain VPN UI prerequisite probe'
say '--------------------------------'

if [ "$(id -u 2>/dev/null)" = 0 ]; then
    say 'root: yes'
else
    say 'root: no (installation requires root)'
    probe_ok=0
fi

jffs_enabled=$(nvram get jffs2_on 2>/dev/null)
jffs_scripts=$(nvram get jffs2_scripts 2>/dev/null)
say "jffs2_on: ${jffs_enabled:-unavailable}"
say "jffs2_scripts: ${jffs_scripts:-unavailable}"
[ "$jffs_enabled" = 1 ] || probe_ok=0
[ "$jffs_scripts" = 1 ] || probe_ok=0

if [ -d /jffs ] && [ -w /jffs ]; then
    say 'JFFS writable: yes'
else
    say 'JFFS writable: no'
    probe_ok=0
fi

lan_ip=$(nvram get lan_ipaddr 2>/dev/null)
lan_mask=$(nvram get lan_netmask 2>/dev/null)
say "lan_ipaddr: ${lan_ip:-unavailable}"
say "lan_netmask: ${lan_mask:-unavailable}"
valid_ipv4 "$lan_ip" || probe_ok=0
valid_netmask "$lan_mask" || probe_ok=0

if [ -x /bin/busybox ] && /bin/busybox httpd --help >/dev/null 2>&1; then
    found_httpd=/bin/busybox
elif [ -x /usr/bin/busybox ] && /usr/bin/busybox httpd --help >/dev/null 2>&1; then
    found_httpd=/usr/bin/busybox
elif [ -x /opt/bin/busybox ] && /opt/bin/busybox httpd --help >/dev/null 2>&1; then
    found_httpd=/opt/bin/busybox
fi
if [ -n "$found_httpd" ]; then
    say "BusyBox httpd: yes ($found_httpd)"
else
    say 'BusyBox httpd: no'
    probe_ok=0
fi

if [ -x /opt/bin/opkg ]; then
    say 'Entware: yes (/opt/bin/opkg)'
else
    say 'Entware: no'
fi

if [ -f /jffs/scripts/domain_vpn_routing.sh ] && [ ! -L /jffs/scripts/domain_vpn_routing.sh ] && [ -x /jffs/scripts/domain_vpn_routing.sh ]; then
    say 'existing routing script: safe and executable'
else
    say 'existing routing script: missing, unsafe, or not executable'
    probe_ok=0
fi

policy=/jffs/configs/domain_vpn_routing/policy_Blocked_domainlist
if [ -f "$policy" ] && [ ! -L "$policy" ] && [ -r "$policy" ] && [ -w "$policy" ]; then
    say 'existing policy file: safe, readable, and writable'
else
    say 'existing policy file: missing or unsafe (installation will stop)'
    probe_ok=0
fi

if { [ -n "$found_httpd" ] && "$found_httpd" hexdump --help >/dev/null 2>&1; } || command -v hexdump >/dev/null 2>&1; then
    say 'CSRF entropy formatter: yes (hexdump)'
else
    say 'CSRF entropy formatter: no'
    probe_ok=0
fi
for command_name in wget cksum; do
    if command -v "$command_name" >/dev/null 2>&1; then
        say "$command_name: yes"
    else
        say "$command_name: no (installation requires it)"
        probe_ok=0
    fi
done

say ''
if [ "$probe_ok" = 1 ]; then
    say 'Result: prerequisites passed.'
    exit 0
fi
say 'Result: prerequisites failed; do not install.'
exit 1
