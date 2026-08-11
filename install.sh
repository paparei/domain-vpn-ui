#!/bin/sh

PATH=/bin:/usr/bin:/sbin:/usr/sbin:/opt/bin:/opt/sbin:/opt/usr/bin:/opt/usr/sbin
LC_ALL=C
export PATH LC_ALL
unset CDPATH ENV BASH_ENV http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
umask 077

PREFIX=/jffs/addons/domain-vpn-ui
START_SCRIPT=/jffs/scripts/services-start
POLICY_FILE=/jffs/configs/domain_vpn_routing/policy_Blocked_domainlist
ROUTING_SCRIPT=/jffs/scripts/domain_vpn_routing.sh
MARKER_BEGIN='# domain-vpn-ui: begin'
MARKER_END='# domain-vpn-ui: end'
PORT=${DOMAIN_VPN_UI_PORT:-8088}
STAGE=
START_TMP=
VERIFY_TMP=
START_PRESENT=0
START_CKSUM=

cleanup() {
    [ -z "$STAGE" ] || rm -rf "$STAGE"
    [ -z "$START_TMP" ] || rm -f "$START_TMP"
    [ -z "$VERIFY_TMP" ] || rm -f "$VERIFY_TMP"
}
trap cleanup 0
trap 'cleanup; exit 1' 1 2 15

usage() {
    printf '%s\n' "Usage: $0 --confirm"
    printf '%s\n' 'Installs only the standalone LAN UI and its marked startup hook.'
}

[ "${1:-}" = '--confirm' ] || {
    usage >&2
    exit 2
}
awk '$1 == "Uid:" { found = 1; root = ($2 == 0) } END { exit !(found && root) }' /proc/self/status 2>/dev/null || {
    printf '%s\n' 'install: root privileges are required' >&2
    exit 1
}
case $PORT in
    ''|*[!0-9]*) printf '%s\n' 'install: port must be numeric' >&2; exit 1 ;;
esac
[ "$PORT" -ge 1024 ] && [ "$PORT" -le 65535 ] || {
    printf '%s\n' 'install: port must be between 1024 and 65535' >&2
    exit 1
}

[ -d /jffs ] && [ -w /jffs ] || {
    printf '%s\n' 'install: /jffs is not writable' >&2
    exit 1
}
[ "$(nvram get jffs2_scripts 2>/dev/null)" = 1 ] || {
    printf '%s\n' 'install: JFFS custom scripts are not enabled' >&2
    exit 1
}
[ -f "$ROUTING_SCRIPT" ] && [ ! -L "$ROUTING_SCRIPT" ] && [ -x "$ROUTING_SCRIPT" ] || {
    printf 'install: %s must be a non-symlink executable file\n' "$ROUTING_SCRIPT" >&2
    exit 1
}
[ -f "$POLICY_FILE" ] && [ ! -L "$POLICY_FILE" ] && [ -r "$POLICY_FILE" ] && [ -w "$POLICY_FILE" ] || {
    printf 'install: %s must already be a readable, writable regular file\n' "$POLICY_FILE" >&2
    exit 1
}
for command_name in wget cksum; do
    found=
    for directory in /bin /usr/bin /sbin /usr/sbin /opt/bin /opt/sbin /opt/usr/bin /opt/usr/sbin; do
        [ ! -x "$directory/$command_name" ] || { found=1; break; }
    done
    [ -n "$found" ] || {
        printf 'install: required command is unavailable: %s\n' "$command_name" >&2
        exit 1
    }
done

SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd) || exit 1
for required in server.sh www/index.html www/cgi-bin/domain-vpn.cgi; do
    [ -f "$SCRIPT_DIR/$required" ] || {
        printf 'install: bundle file is missing: %s\n' "$required" >&2
        exit 1
    }
done
[ ! -e "$PREFIX" ] && [ ! -L "$PREFIX" ] || {
    printf 'install: %s already exists; uninstall it before reinstalling\n' "$PREFIX" >&2
    exit 1
}

if [ -e "$START_SCRIPT" ] || [ -L "$START_SCRIPT" ]; then
    [ -f "$START_SCRIPT" ] && [ ! -L "$START_SCRIPT" ] && [ -x "$START_SCRIPT" ] || {
        printf 'install: %s must be a non-symlink executable file\n' "$START_SCRIPT" >&2
        exit 1
    }
    if grep -Fq "$MARKER_BEGIN" "$START_SCRIPT" || grep -Fq "$MARKER_END" "$START_SCRIPT" || grep -Fq 'domain-vpn-ui' "$START_SCRIPT"; then
        printf '%s\n' 'install: an existing domain-vpn-ui startup reference was found; refusing to edit' >&2
        exit 1
    fi
    START_PRESENT=1
    START_CKSUM=$(cksum "$START_SCRIPT") || exit 1
fi

mkdir -p /jffs/addons /jffs/scripts || exit 1
STAGE=$(mktemp -d /jffs/addons/domain-vpn-ui.install.XXXXXX) || exit 1
mkdir -p "$STAGE/www/cgi-bin" || exit 1
cp "$SCRIPT_DIR/server.sh" "$STAGE/server.sh" || exit 1
cp "$SCRIPT_DIR/www/index.html" "$STAGE/www/index.html" || exit 1
cp "$SCRIPT_DIR/www/cgi-bin/domain-vpn.cgi" "$STAGE/www/cgi-bin/domain-vpn.cgi" || exit 1
chmod 700 "$STAGE/server.sh" || exit 1
chmod 755 "$STAGE/www/cgi-bin/domain-vpn.cgi" || exit 1
chmod 644 "$STAGE/www/index.html" || exit 1

START_TMP=$(mktemp /jffs/scripts/services-start.domain-vpn-ui.XXXXXX) || exit 1
if [ "$START_PRESENT" = 1 ]; then
    cp -p "$START_SCRIPT" "$START_TMP" || exit 1
else
    printf '%s\n' '#!/bin/sh' > "$START_TMP" || exit 1
    chmod 700 "$START_TMP" || exit 1
fi
printf '\n%s\n%s start %s\n%s\n' "$MARKER_BEGIN" "$PREFIX/server.sh" "$PORT" "$MARKER_END" >> "$START_TMP" || exit 1

mv "$STAGE" "$PREFIX" || exit 1
STAGE=
if ! "$PREFIX/server.sh" start "$PORT"; then
    rm -rf "$PREFIX"
    exit 1
fi

LAN_IP=$(nvram get lan_ipaddr 2>/dev/null) || LAN_IP=
VERIFY_TMP=$(mktemp /tmp/domain-vpn-ui-verify.XXXXXX) || {
    "$PREFIX/server.sh" stop || :
    rm -rf "$PREFIX"
    exit 1
}
if ! wget -q -O "$VERIFY_TMP" "http://$LAN_IP:$PORT/cgi-bin/domain-vpn.cgi" || ! grep -Fq '"ok":true' "$VERIFY_TMP"; then
    printf '%s\n' 'install: local CGI verification failed; installation was rolled back' >&2
    "$PREFIX/server.sh" stop || :
    rm -rf "$PREFIX"
    exit 1
fi

if [ "$START_PRESENT" = 1 ]; then
    CURRENT_CKSUM=$(cksum "$START_SCRIPT" 2>/dev/null) || CURRENT_CKSUM=
    [ "$CURRENT_CKSUM" = "$START_CKSUM" ] || {
        printf '%s\n' 'install: services-start changed during installation; rolling back' >&2
        "$PREFIX/server.sh" stop || :
        rm -rf "$PREFIX"
        exit 1
    }
elif [ -e "$START_SCRIPT" ] || [ -L "$START_SCRIPT" ]; then
    printf '%s\n' 'install: services-start appeared during installation; rolling back' >&2
    "$PREFIX/server.sh" stop || :
    rm -rf "$PREFIX"
    exit 1
fi
if ! mv -f "$START_TMP" "$START_SCRIPT"; then
    "$PREFIX/server.sh" stop || :
    rm -rf "$PREFIX"
    exit 1
fi
START_TMP=

printf '%s\n' 'Installed and verified the standalone LAN UI.'
printf 'URL: http://%s:%s/\n' "$LAN_IP" "$PORT"
printf '%s\n' 'The existing policy content, routing script, and cron configuration were not modified.'
