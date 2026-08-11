#!/bin/sh

PATH=/bin:/usr/bin:/sbin:/usr/sbin:/opt/bin:/opt/sbin:/opt/usr/bin:/opt/usr/sbin
LC_ALL=C
export PATH LC_ALL
unset CDPATH ENV BASH_ENV
umask 077

PREFIX=/jffs/addons/domain-vpn-ui
WEB_ROOT=$PREFIX/www
RUN_DIR=/var/run/domain-vpn-ui
PID_FILE=$RUN_DIR/httpd.pid
TOKEN_FILE=$RUN_DIR/csrf-token
ORIGIN_FILE=$RUN_DIR/origin
ORIGIN_TMP=
HTTPD=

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
            printf '%s\n' "$candidate"
            return 0
        fi
    done
    return 1
}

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

find_httpd() {
    find_busybox_applet httpd
}

pid_value() {
    pid=
    [ -f "$PID_FILE" ] && IFS= read -r pid < "$PID_FILE"
    case $pid in
        ''|*[!0-9]*) return 1 ;;
        *) printf '%s\n' "$pid" ;;
    esac
}

owns_pid() {
    [ -r "/proc/$1/cmdline" ] || return 1
    tr '\000' '\n' < "/proc/$1/cmdline" | grep -Fqx 'httpd' || return 1
    tr '\000' '\n' < "/proc/$1/cmdline" | grep -Fqx "$WEB_ROOT"
}

make_token() {
    token_tmp=$(mktemp "$RUN_DIR/csrf-token.XXXXXX") || return 1
    hexdump_busybox=$(find_busybox_applet hexdump 2>/dev/null) || hexdump_busybox=
    hexdump_program=$(find_program hexdump 2>/dev/null) || hexdump_program=
    if [ -n "$hexdump_busybox" ]; then
        token=$("$hexdump_busybox" hexdump -v -n 32 -e '1/1 "%02x"' /dev/urandom 2>/dev/null) || token=
    elif [ -n "$hexdump_program" ]; then
        token=$("$hexdump_program" -v -n 32 -e '1/1 "%02x"' /dev/urandom 2>/dev/null) || token=
    else
        token=
    fi
    case $token in
        *[!0-9a-f]*|'') rm -f "$token_tmp"; return 1 ;;
    esac
    [ "${#token}" -eq 64 ] || { rm -f "$token_tmp"; return 1; }
    printf '%s\n' "$token" > "$token_tmp" || { rm -f "$token_tmp"; return 1; }
    chmod 600 "$token_tmp" || { rm -f "$token_tmp"; return 1; }
    mv -f "$token_tmp" "$TOKEN_FILE" || { rm -f "$token_tmp"; return 1; }
}

write_origin() {
    ORIGIN_TMP=$(mktemp "$RUN_DIR/origin.XXXXXX") || return 1
    printf '%s:%s\n' "$1" "$2" > "$ORIGIN_TMP" || { rm -f "$ORIGIN_TMP"; ORIGIN_TMP=; return 1; }
    chmod 600 "$ORIGIN_TMP" || { rm -f "$ORIGIN_TMP"; ORIGIN_TMP=; return 1; }
    mv -f "$ORIGIN_TMP" "$ORIGIN_FILE" || { rm -f "$ORIGIN_TMP"; ORIGIN_TMP=; return 1; }
    ORIGIN_TMP=
}

start_server() {
    is_root || {
        printf '%s\n' 'server: root privileges are required' >&2
        return 1
    }
    port=${1:-8088}
    case $port in
        ''|*[!0-9]*) printf '%s\n' 'server: invalid port' >&2; return 1 ;;
    esac
    [ "$port" -ge 1024 ] && [ "$port" -le 65535 ] || {
        printf '%s\n' 'server: port must be between 1024 and 65535' >&2
        return 1
    }
    [ -f "$WEB_ROOT/index.html" ] && [ -x "$WEB_ROOT/cgi-bin/domain-vpn.cgi" ] || {
        printf '%s\n' 'server: installed web files are incomplete' >&2
        return 1
    }

    lan_ip=$(nvram get lan_ipaddr 2>/dev/null) || lan_ip=
    valid_ipv4 "$lan_ip" || {
        printf '%s\n' 'server: invalid LAN IPv4 address' >&2
        return 1
    }
    HTTPD=$(find_httpd) || {
        printf '%s\n' 'server: BusyBox httpd is unavailable' >&2
        return 1
    }

    [ ! -L "$RUN_DIR" ] || {
        printf '%s\n' 'server: unsafe runtime path' >&2
        return 1
    }
    mkdir -p "$RUN_DIR" || return 1
    [ -d "$RUN_DIR" ] && [ ! -L "$RUN_DIR" ] || return 1
    chmod 700 "$RUN_DIR" || return 1
    old_pid=$(pid_value 2>/dev/null) || old_pid=
    if [ -n "$old_pid" ] && owns_pid "$old_pid"; then
        current_origin=
        current_token=
        [ -f "$ORIGIN_FILE" ] && [ ! -L "$ORIGIN_FILE" ] && IFS= read -r current_origin < "$ORIGIN_FILE"
        [ -f "$TOKEN_FILE" ] && [ ! -L "$TOKEN_FILE" ] && IFS= read -r current_token < "$TOKEN_FILE"
        case $current_token in
            *[!0-9a-f]*|'') state_ok=0 ;;
            *) [ "${#current_token}" -eq 64 ] && state_ok=1 || state_ok=0 ;;
        esac
        if [ "$current_origin" = "$lan_ip:$port" ] && [ "$state_ok" = 1 ]; then
            return 0
        fi
        stop_server || return 1
    fi
    rm -f "$PID_FILE"
    make_token || {
        printf '%s\n' 'server: cannot create a CSRF token' >&2
        return 1
    }
    write_origin "$lan_ip" "$port" || {
        printf '%s\n' 'server: cannot create the origin check' >&2
        return 1
    }

    "$HTTPD" httpd -f -p "$lan_ip:$port" -h "$WEB_ROOT" >/dev/null 2>&1 &
    new_pid=$!
    printf '%s\n' "$new_pid" > "$PID_FILE" || {
        kill "$new_pid" 2>/dev/null || :
        return 1
    }
    sleep 1
    if ! kill -0 "$new_pid" 2>/dev/null || ! owns_pid "$new_pid"; then
        kill "$new_pid" 2>/dev/null || :
        rm -f "$PID_FILE"
        printf '%s\n' 'server: httpd failed to start; check whether the LAN port is already in use' >&2
        return 1
    fi
}

requests_active() {
    [ -d "$RUN_DIR/policy.lock" ] && return 0
    for request_dir in "$RUN_DIR"/request.*; do
        [ ! -d "$request_dir" ] || return 0
    done
    return 1
}

wait_for_requests() {
    attempts=0
    while requests_active && [ "$attempts" -lt 10 ]; do
        sleep 1
        attempts=$((attempts + 1))
    done
    if requests_active; then
        printf '%s\n' 'server: an active CGI request did not finish' >&2
        return 1
    fi
}

stop_server() {
    old_pid=$(pid_value 2>/dev/null) || old_pid=
    if [ -n "$old_pid" ] && owns_pid "$old_pid"; then
        kill "$old_pid" 2>/dev/null || return 1
        attempts=0
        while kill -0 "$old_pid" 2>/dev/null && [ "$attempts" -lt 10 ]; do
            sleep 1
            attempts=$((attempts + 1))
        done
        if kill -0 "$old_pid" 2>/dev/null; then
            printf '%s\n' 'server: httpd did not stop cleanly' >&2
            return 1
        fi
    fi
    rm -f "$PID_FILE"
    wait_for_requests || return 1
    rm -f "$TOKEN_FILE" "$ORIGIN_FILE"
}

case ${1:-} in
    start) start_server "${2:-8088}" ;;
    stop) stop_server ;;
    restart) stop_server && start_server "${2:-8088}" ;;
    *) printf '%s\n' "Usage: $0 {start|stop|restart} [port]" >&2; exit 2 ;;
esac
