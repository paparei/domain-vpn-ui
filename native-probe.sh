#!/bin/sh

PATH=/bin:/usr/bin:/sbin:/usr/sbin:/opt/bin:/opt/sbin:/opt/usr/bin:/opt/usr/sbin
LC_ALL=C
export PATH LC_ALL
unset CDPATH ENV BASH_ENV
umask 077

say() { printf '%s\n' "$*"; }

is_root() {
    awk '$1 == "Uid:" { found = 1; root = ($2 == 0) } END { exit !(found && root) }' /proc/self/status 2>/dev/null
}

find_program() {
    for directory in /bin /usr/bin /sbin /usr/sbin /opt/bin /opt/sbin /opt/usr/bin /opt/usr/sbin; do
        if [ -x "$directory/$1" ]; then
            printf '%s\n' "$directory/$1"
            return 0
        fi
    done
    return 1
}

find_busybox_applet() {
    for candidate in /bin/busybox /usr/bin/busybox /opt/bin/busybox; do
        if [ -x "$candidate" ] && "$candidate" --list 2>/dev/null | grep -Fqx "$1"; then
            printf '%s %s\n' "$candidate" "$1"
            return 0
        fi
    done
    return 1
}

find_tool() {
    find_program "$1" 2>/dev/null || find_busybox_applet "$1" 2>/dev/null
}

binary_has() {
    [ -r "$1" ] && grep -Fq "$2" "$1" 2>/dev/null
}

safe_hook() {
    hook_path=$1
    [ ! -L "$hook_path" ] || return 1
    if [ -e "$hook_path" ]; then
        [ -f "$hook_path" ] && [ -r "$hook_path" ] && [ -w "$hook_path" ] && [ -x "$hook_path" ] || return 1
        hook_lines=$(wc -l < "$hook_path" 2>/dev/null | tr -d '[:space:]') || return 1
        hook_records=$(awk 'END { print NR }' "$hook_path") || return 1
        [ "$hook_lines" = "$hook_records" ] || return 1
        /bin/sh -n "$hook_path" >/dev/null 2>&1 || return 1
        if grep -Fq 'domain-vpn-ui' "$hook_path" || grep -Fq 'domainvpnui' "$hook_path"; then
            return 1
        fi
        return 0
    fi
    [ -d "${hook_path%/*}" ] && [ ! -L "${hook_path%/*}" ] && [ -w "${hook_path%/*}" ]
}

menu_supported() {
    awk -v page="$2" '
        {
            line = $0
            sub(/^[ \t]*/, "", line)
            sub(/[ \t]*$/, "", line)
            if (index(line, "tabName: \"Domain VPN\"") || index(line, "url: \"" page "\"")) exit 2
            if (line == "menuName: \"VPN\",") {
                vpn++
                if (vpn > 1) exit 2
                in_vpn = 1
            }
            if (in_vpn && line == "{url: \"NULL\", tabName: \"__INHERIT__\"}") {
                anchor++
                in_vpn = 0
            }
        }
        END { if (vpn != 1 || anchor != 1) exit 2 }
    ' "$1" >/dev/null
}

probe_ok=1

say 'Domain VPN native Merlin WebUI probe'
say '------------------------------------'

if is_root; then
    say 'root: yes'
else
    say 'root: no'
    probe_ok=0
fi

product=$(nvram get productid 2>/dev/null) || product=
firmware=$(nvram get buildno 2>/dev/null) || firmware=
extend=$(nvram get extendno 2>/dev/null) || extend=
rc_support=$(nvram get rc_support 2>/dev/null) || rc_support=
say "model: ${product:-unavailable}"
say "firmware: ${firmware:-unavailable}${extend:+_$extend}"

case " $rc_support " in
    *' am_addons '*) say 'Merlin add-on API: yes (am_addons)' ;;
    *) say 'Merlin add-on API: no (am_addons missing)'; probe_ok=0 ;;
esac

jffs_scripts=$(nvram get jffs2_scripts 2>/dev/null) || jffs_scripts=
if [ "$jffs_scripts" = 1 ] && [ -d /jffs ] && [ -w /jffs ]; then
    say 'custom JFFS scripts: enabled and writable'
else
    say 'custom JFFS scripts: unavailable'
    probe_ok=0
fi

web_user_target=$(readlink /www/user 2>/dev/null) || web_user_target=
case $web_user_target in
    /tmp/*)
        case $web_user_target in
            *'/../'*|*/..|*'/./'*|*/.|*'//'*) web_user_target= ;;
        esac
        ;;
    *) web_user_target= ;;
esac
if [ -n "$web_user_target" ] && [ -d "$web_user_target" ] && [ ! -L "$web_user_target" ] && [ -w "$web_user_target" ]; then
    say "native page directory: safe and writable ($web_user_target)"
else
    say 'native page directory: unsafe or unavailable'
    probe_ok=0
fi

free_page=
if [ -n "$web_user_target" ]; then
    for page_number in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        page="$web_user_target/user$page_number.asp"
        title="$web_user_target/user$page_number.title"
        if [ ! -e "$page" ] && [ ! -L "$page" ] && [ ! -e "$title" ] && [ ! -L "$title" ]; then
            free_page="user$page_number.asp"
            break
        fi
    done
fi
if [ -n "$free_page" ]; then
    say "free native page slot: yes ($free_page)"
else
    say 'free native page slot: no'
    probe_ok=0
fi

menu_source=
if [ -f /www/require/modules/menuTree.js ] && [ ! -L /www/require/modules/menuTree.js ] && [ -r /www/require/modules/menuTree.js ]; then
    menu_source=/www/require/modules/menuTree.js
    say 'native menu source: safe and readable'
else
    say 'native menu source: missing or unsafe'
    probe_ok=0
fi

if [ -L /tmp/menuTree.js ]; then
    say 'runtime menu copy: unsafe symlink'
    menu_source=
    probe_ok=0
elif [ -e /tmp/menuTree.js ]; then
    if [ -f /tmp/menuTree.js ] && [ -r /tmp/menuTree.js ] && [ -w /tmp/menuTree.js ]; then
        menu_source=/tmp/menuTree.js
        say 'runtime menu copy: safe and writable'
    else
        say 'runtime menu copy: unsafe or inaccessible'
        menu_source=
        probe_ok=0
    fi
else
    say 'runtime menu copy: absent; safe to create'
fi

if [ -n "$menu_source" ] && [ -n "$free_page" ]; then
    if menu_supported "$menu_source" "$free_page"; then
        say 'active VPN menu structure: supported and conflict-free'
    else
        say 'active VPN menu structure: unsupported or conflicting'
        probe_ok=0
    fi
fi

web_lock=/tmp/addonwebui.lock
if [ -L "$web_lock" ]; then
    say 'shared WebUI lock: unsafe symlink'
    probe_ok=0
elif [ -e "$web_lock" ] && { [ ! -f "$web_lock" ] || [ ! -w "$web_lock" ]; }; then
    say 'shared WebUI lock: unsafe or not writable'
    probe_ok=0
else
    say 'shared WebUI lock: safe or absent'
fi

if binary_has /usr/sbin/httpd 'start_apply.htm'; then
    say 'authenticated action endpoint: yes (start_apply.htm)'
else
    say 'authenticated action endpoint: not detected'
    probe_ok=0
fi

if binary_has /usr/sbin/httpd 'get_custom_settings' && binary_has /usr/sbin/httpd 'amng_custom'; then
    say 'custom settings handoff: yes'
else
    say 'custom settings handoff: not detected'
    probe_ok=0
fi

service_dispatcher=
for rc_binary in /sbin/rc /usr/sbin/rc /bin/rc; do
    if binary_has "$rc_binary" 'service-event'; then
        service_dispatcher=$rc_binary
        break
    fi
done
if [ -n "$service_dispatcher" ]; then
    say "service-event dispatcher: yes ($service_dispatcher)"
else
    say 'service-event dispatcher: not detected'
    probe_ok=0
fi

for hook in /jffs/scripts/service-event /jffs/scripts/services-start; do
    if safe_hook "$hook"; then
        say "$hook: safe, executable, parseable, and conflict-free"
    else
        say "$hook: unsafe, malformed, non-executable, or conflicting"
        probe_ok=0
    fi
done

if [ -L /jffs/addons ]; then
    say '/jffs/addons: unsafe symlink'
    probe_ok=0
elif [ -d /jffs/addons ]; then
    if [ -w /jffs/addons ]; then
        say '/jffs/addons: safe and writable'
    else
        say '/jffs/addons: not writable'
        probe_ok=0
    fi
elif [ -w /jffs ]; then
    say '/jffs/addons: absent; safe to create'
else
    say '/jffs/addons: unavailable'
    probe_ok=0
fi

prefix=/jffs/addons/domain-vpn-ui
if [ -e "$prefix" ] || [ -L "$prefix" ]; then
    say 'native install prefix: already occupied'
    probe_ok=0
else
    say 'native install prefix: available'
fi

settings=/jffs/addons/custom_settings.txt
if [ -L "$settings" ]; then
    say 'custom settings file: unsafe symlink'
    probe_ok=0
elif [ -e "$settings" ] && { [ ! -f "$settings" ] || [ ! -r "$settings" ] || [ ! -w "$settings" ]; }; then
    say 'custom settings file: unsafe or inaccessible'
    probe_ok=0
elif [ -e "$settings" ] && grep -Eq '^domainvpnui_' "$settings"; then
    say 'custom settings namespace: already occupied'
    probe_ok=0
else
    say 'custom settings file and namespace: safe or absent'
fi

policy=/jffs/configs/domain_vpn_routing/policy_Blocked_domainlist
routing=/jffs/scripts/domain_vpn_routing.sh
if [ -f "$policy" ] && [ ! -L "$policy" ] && [ -r "$policy" ] && [ -w "$policy" ]; then
    say 'existing policy file: safe, readable, and writable'
else
    say 'existing policy file: missing or unsafe'
    probe_ok=0
fi
if [ -f "$routing" ] && [ ! -L "$routing" ] && [ -x "$routing" ]; then
    say 'existing routing script: safe and executable'
else
    say 'existing routing script: missing or unsafe'
    probe_ok=0
fi

for tool_name in md5sum mount umount flock hexdump; do
    if tool_path=$(find_tool "$tool_name"); then
        say "$tool_name: yes ($tool_path)"
    else
        say "$tool_name: no"
        probe_ok=0
    fi
done

say ''
if [ "$probe_ok" = 1 ]; then
    say 'Result: native WebUI prerequisites passed.'
    exit 0
fi
say 'Result: native WebUI prerequisites failed; do not install.'
exit 1
