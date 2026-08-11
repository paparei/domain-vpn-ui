#!/bin/sh

PATH=/bin:/usr/bin:/sbin:/usr/sbin:/opt/bin:/opt/sbin:/opt/usr/bin:/opt/usr/sbin
LC_ALL=C
export PATH LC_ALL
unset CDPATH ENV BASH_ENV
umask 077

PREFIX=/jffs/addons/domain-vpn-ui
RUN_DIR=/var/run/domain-vpn-ui
START_SCRIPT=/jffs/scripts/services-start
MARKER_BEGIN='# domain-vpn-ui: begin'
MARKER_END='# domain-vpn-ui: end'
START_TMP=
START_CKSUM=

cleanup() {
    [ -z "$START_TMP" ] || rm -f "$START_TMP"
}
trap cleanup 0
trap 'cleanup; exit 1' 1 2 15

[ "${1:-}" = '--confirm' ] || {
    printf '%s\n' "Usage: $0 --confirm" >&2
    exit 2
}
awk '$1 == "Uid:" { found = 1; root = ($2 == 0) } END { exit !(found && root) }' /proc/self/status 2>/dev/null || {
    printf '%s\n' 'uninstall: root privileges are required' >&2
    exit 1
}

if [ -e "$START_SCRIPT" ] || [ -L "$START_SCRIPT" ]; then
    [ -f "$START_SCRIPT" ] && [ ! -L "$START_SCRIPT" ] || {
        printf 'uninstall: %s must be a non-symlink regular file\n' "$START_SCRIPT" >&2
        exit 1
    }
    cksum_found=
    for directory in /bin /usr/bin /sbin /usr/sbin /opt/bin /opt/sbin /opt/usr/bin /opt/usr/sbin; do
        [ ! -x "$directory/cksum" ] || { cksum_found=1; break; }
    done
    [ -n "$cksum_found" ] || {
        printf '%s\n' 'uninstall: cksum is required for safe startup-file editing' >&2
        exit 1
    }
    START_CKSUM=$(cksum "$START_SCRIPT") || exit 1
    begin_count=$(grep -Fxc "$MARKER_BEGIN" "$START_SCRIPT" 2>/dev/null) || begin_count=0
    end_count=$(grep -Fxc "$MARKER_END" "$START_SCRIPT" 2>/dev/null) || end_count=0
    [ "$begin_count" -eq 1 ] && [ "$end_count" -eq 1 ] || {
        printf '%s\n' 'uninstall: the startup marker block is missing or ambiguous; refusing to edit' >&2
        exit 1
    }

    START_TMP=$(mktemp /jffs/scripts/services-start.domain-vpn-ui.XXXXXX) || exit 1
    cp -p "$START_SCRIPT" "$START_TMP" || exit 1
    awk -v begin="$MARKER_BEGIN" -v end="$MARKER_END" -v server="$PREFIX/server.sh" '
        $0 == begin {
            if (inside || removed) exit 2
            inside = 1
            removed = 1
            next
        }
        $0 == end {
            if (!inside || !content) exit 2
            inside = 0
            next
        }
        inside {
            prefix = server " start "
            if (content || index($0, prefix) != 1) exit 2
            port = substr($0, length(prefix) + 1)
            if (port !~ /^[0-9]+$/ || port < 1024 || port > 65535) exit 2
            content = 1
            next
        }
        { print }
        END { if (inside || !removed || !content) exit 2 }
    ' "$START_SCRIPT" > "$START_TMP" || {
        printf '%s\n' 'uninstall: the startup marker block is malformed; refusing to edit' >&2
        exit 1
    }
fi

[ ! -L "$PREFIX" ] && [ ! -L "$RUN_DIR" ] || {
    printf '%s\n' 'uninstall: an installed path is a symlink; refusing unsafe cleanup' >&2
    exit 1
}
if [ -e "$PREFIX/server.sh" ] || [ -L "$PREFIX/server.sh" ]; then
    [ -f "$PREFIX/server.sh" ] && [ ! -L "$PREFIX/server.sh" ] && [ -x "$PREFIX/server.sh" ] || {
        printf '%s\n' 'uninstall: installed server script is unsafe; refusing process cleanup' >&2
        exit 1
    }
    "$PREFIX/server.sh" stop || {
        printf '%s\n' 'uninstall: server could not be stopped; no files were removed' >&2
        exit 1
    }
elif [ -e "$PREFIX" ] || [ -e "$RUN_DIR/httpd.pid" ] || [ -L "$RUN_DIR/httpd.pid" ]; then
    printf '%s\n' 'uninstall: installed server script is missing; refusing unsafe process cleanup' >&2
    exit 1
fi

if [ -n "$START_TMP" ]; then
    CURRENT_CKSUM=$(cksum "$START_SCRIPT" 2>/dev/null) || CURRENT_CKSUM=
    [ "$CURRENT_CKSUM" = "$START_CKSUM" ] || {
        printf '%s\n' 'uninstall: services-start changed during uninstall; refusing to replace it' >&2
        exit 1
    }
    mv -f "$START_TMP" "$START_SCRIPT" || exit 1
    START_TMP=
fi
rm -rf "$PREFIX" "$RUN_DIR" || exit 1

printf '%s\n' 'Uninstalled the standalone LAN UI.'
printf '%s\n' 'The domain policy, routing script, and cron configuration were preserved.'
