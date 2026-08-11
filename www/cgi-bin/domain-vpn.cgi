#!/bin/sh

PATH=/bin:/usr/bin:/sbin:/usr/sbin
LC_ALL=C
export PATH LC_ALL
unset CDPATH ENV BASH_ENV
IFS=$(printf ' \t\n_'); IFS=${IFS%_}
umask 077

MODE=cgi
case ${1:-} in
    '') ;;
    --self-check) MODE=self-check ;;
    --native-self-check) MODE=native-self-check ;;
    --native-event) MODE=native-event ;;
    --native-refresh) MODE=native-refresh ;;
    *) printf '%s\n' 'domain-vpn.cgi: unsupported mode' >&2; exit 2 ;;
esac
SELF_CHECK=0
[ "$MODE" = self-check ] && SELF_CHECK=1
DOMAIN_LIST=/jffs/configs/domain_vpn_routing/policy_Blocked_domainlist
APPLY_SCRIPT=/jffs/scripts/domain_vpn_routing.sh
RUN_DIR=/var/run/domain-vpn-ui
LOCK_DIR=$RUN_DIR/policy.lock
TOKEN_FILE=$RUN_DIR/csrf-token
ORIGIN_FILE=$RUN_DIR/origin
MAX_BYTES=65535
MAX_REQUEST_BYTES=131071
MAX_DOMAINS=2000
NATIVE_SETTINGS=/jffs/addons/custom_settings.txt

REQ_DIR=
POLICY_TMP=
NATIVE_STATE_TMP=
LOCK_HELD=0

run_tool() {
    tool_name=$1
    shift
    for tool_dir in /bin /usr/bin /sbin /usr/sbin /opt/bin /opt/sbin /opt/usr/bin /opt/usr/sbin; do
        if [ -x "$tool_dir/$tool_name" ]; then
            "$tool_dir/$tool_name" "$@"
            return $?
        fi
    done
    for tool_busybox in /bin/busybox /usr/bin/busybox /opt/bin/busybox; do
        if [ -x "$tool_busybox" ] && "$tool_busybox" --list 2>/dev/null | grep -Fqx "$tool_name"; then
            "$tool_busybox" "$tool_name" "$@"
            return $?
        fi
    done
    return 127
}

random_hex() {
    random_bytes=$1
    case $random_bytes in
        ''|*[!0-9]*|0) return 1 ;;
    esac
    random_value=$(run_tool hexdump -v -n "$random_bytes" -e '1/1 "%02x"' /dev/urandom 2>/dev/null) || random_value=
    if [ -z "$random_value" ]; then
        random_value=$(run_tool od -v -A n -t x1 -N "$random_bytes" /dev/urandom 2>/dev/null | tr -d ' \t\n')
    fi
    case $random_value in
        ''|*[!0-9a-f]*) return 1 ;;
    esac
    [ "${#random_value}" -eq $((random_bytes * 2)) ] || return 1
    printf '%s\n' "$random_value"
}

make_temp_dir() {
    temp_template=$1
    case $temp_template in
        /*XXXXXX) ;;
        *) return 1 ;;
    esac
    temp_parent=${temp_template%/*}
    case $temp_parent in
        ''|*'/../'*|*/..|*'/./'*|*/.|*'//'*) return 1 ;;
    esac
    [ -d "$temp_parent" ] && [ ! -L "$temp_parent" ] && [ -w "$temp_parent" ] || return 1
    temp_base=${temp_template%XXXXXX}
    temp_attempts=0
    while [ "$temp_attempts" -lt 10 ]; do
        temp_suffix=$(random_hex 12) || return 1
        temp_path=$temp_base$temp_suffix
        if mkdir "$temp_path" 2>/dev/null; then
            chmod 700 "$temp_path" || {
                rmdir "$temp_path" 2>/dev/null || :
                return 1
            }
            printf '%s\n' "$temp_path"
            return 0
        fi
        temp_attempts=$((temp_attempts + 1))
    done
    return 1
}

make_temp_file() {
    temp_template=$1
    case $temp_template in
        /*XXXXXX) ;;
        *) return 1 ;;
    esac
    temp_parent=${temp_template%/*}
    temp_dir=$(make_temp_dir "$temp_parent/.domain-vpn-ui-tmp.XXXXXX") || return 1
    temp_file=$temp_dir/data
    : > "$temp_file" || {
        rmdir "$temp_dir" 2>/dev/null || :
        return 1
    }
    chmod 600 "$temp_file" || {
        rm -f "$temp_file"
        rmdir "$temp_dir" 2>/dev/null || :
        return 1
    }
    printf '%s\n' "$temp_file"
}

discard_temp_file() {
    discard_path=$1
    [ -n "$discard_path" ] || return 0
    [ "${discard_path##*/}" = data ] || return 1
    discard_dir=${discard_path%/*}
    case ${discard_dir##*/} in
        .domain-vpn-ui-tmp.*) ;;
        *) return 1 ;;
    esac
    [ ! -L "$discard_dir" ] || return 1
    if [ -e "$discard_path" ] || [ -L "$discard_path" ]; then
        [ -f "$discard_path" ] && [ ! -L "$discard_path" ] || return 1
        rm -f "$discard_path" || return 1
    fi
    if [ -e "$discard_dir" ] || [ -L "$discard_dir" ]; then
        [ -d "$discard_dir" ] && [ ! -L "$discard_dir" ] || return 1
        rmdir "$discard_dir" || return 1
    fi
}

cleanup() {
    if [ "$LOCK_HELD" = 1 ]; then
        lock_pid=
        [ -f "$LOCK_DIR/pid" ] && IFS= read -r lock_pid < "$LOCK_DIR/pid"
        if [ "$lock_pid" = "$$" ]; then
            rm -f "$LOCK_DIR/pid"
            rmdir "$LOCK_DIR" 2>/dev/null || :
        fi
        LOCK_HELD=0
    fi
    [ -z "$POLICY_TMP" ] || discard_temp_file "$POLICY_TMP" || :
    [ -z "$NATIVE_STATE_TMP" ] || discard_temp_file "$NATIVE_STATE_TMP" || :
    [ -z "$REQ_DIR" ] || rm -rf "$REQ_DIR"
}
trap cleanup 0
trap 'cleanup; exit 1' 1 2 15

json_quote() {
    printf '%s' "$1" | awk '
        BEGIN {
            ORS = ""
            for (i = 1; i < 127; i++) code[sprintf("%c", i)] = i
            printf "\""
        }
        {
            if (NR > 1) printf "\\n"
            for (i = 1; i <= length($0); i++) {
                c = substr($0, i, 1)
                if (c == "\\") printf "\\\\"
                else if (c == "\"") printf "\\\""
                else if (c == "\b") printf "\\b"
                else if (c == "\f") printf "\\f"
                else if (c == "\r") printf "\\r"
                else if (c == "\t") printf "\\t"
                else if (c ~ /[[:cntrl:]]/) printf "\\u%04x", code[c]
                else printf "%s", c
            }
        }
        END { printf "\"" }
    '
}

headers() {
    printf 'Status: %s\r\n' "$1"
    printf 'Content-Type: application/json; charset=utf-8\r\n'
    printf 'Cache-Control: no-store\r\n'
    printf 'Content-Security-Policy: default-src '\''none'\''; frame-ancestors '\''none'\''\r\n'
    printf 'X-Content-Type-Options: nosniff\r\n'
    printf 'X-Frame-Options: DENY\r\n\r\n'
}

fail() {
    headers "$1"
    printf '{"ok":false,"error":'
    json_quote "$2"
    printf '}\n'
    exit 0
}

valid_ipv4_text() {
    case $1 in
        ''|*[!0-9.]*) return 1 ;;
        *) return 0 ;;
    esac
}

is_lan_source() {
    valid_ipv4_text "$1" && valid_ipv4_text "$2" && valid_ipv4_text "$3" || return 1
    awk -v remote="$1" -v lan="$2" -v mask="$3" '
        function ipv4(value, parts, n, i) {
            n = split(value, parts, "[.]")
            if (n != 4) return 0
            for (i = 1; i <= 4; i++) {
                if (parts[i] == "" || parts[i] + 0 < 0 || parts[i] + 0 > 255) return 0
                if (parts[i] !~ /^[0-9]+$/) return 0
            }
            return 1
        }
        function masked(value, mask_octet, block) {
            if (mask_octet == 255) return value
            if (mask_octet == 0) return 0
            block = 256 - mask_octet
            return int(value / block) * block
        }
        BEGIN {
            if (!ipv4(remote, r) || !ipv4(lan, l) || !ipv4(mask, m)) exit 1
            tail = 0
            bits = 0
            for (i = 1; i <= 4; i++) {
                if (tail && m[i] != 0) exit 1
                if (m[i] == 255) bits += 8
                else if (m[i] == 254) { bits += 7; tail = 1 }
                else if (m[i] == 252) { bits += 6; tail = 1 }
                else if (m[i] == 248) { bits += 5; tail = 1 }
                else if (m[i] == 240) { bits += 4; tail = 1 }
                else if (m[i] == 224) { bits += 3; tail = 1 }
                else if (m[i] == 192) { bits += 2; tail = 1 }
                else if (m[i] == 128) { bits += 1; tail = 1 }
                else if (m[i] == 0) tail = 1
                else exit 1
                if (masked(r[i] + 0, m[i] + 0) != masked(l[i] + 0, m[i] + 0)) exit 1
            }
            exit(bits == 0 ? 1 : 0)
        }
    '
}

if [ "$MODE" = cgi ]; then
    [ -f "$ORIGIN_FILE" ] && [ ! -L "$ORIGIN_FILE" ] || fail '503 Service Unavailable' 'Origin state is unavailable.'
    IFS= read -r EXPECTED_HOST < "$ORIGIN_FILE" || fail '503 Service Unavailable' 'Origin state is unavailable.'
    [ "${HTTP_HOST:-}" = "$EXPECTED_HOST" ] || fail '403 Forbidden' 'Use the router LAN URL.'

    LAN_IP=$(nvram get lan_ipaddr 2>/dev/null) || fail '500 Internal Server Error' 'Cannot read the LAN address.'
    LAN_MASK=$(nvram get lan_netmask 2>/dev/null) || fail '500 Internal Server Error' 'Cannot read the LAN netmask.'
    is_lan_source "${REMOTE_ADDR:-}" "$LAN_IP" "$LAN_MASK" || fail '403 Forbidden' 'LAN access only.'

    [ -d "$RUN_DIR" ] && [ ! -L "$RUN_DIR" ] || fail '503 Service Unavailable' 'UI runtime state is unavailable.'
    [ -f "$TOKEN_FILE" ] && [ ! -L "$TOKEN_FILE" ] || fail '503 Service Unavailable' 'CSRF state is unavailable.'
    IFS= read -r CSRF_TOKEN < "$TOKEN_FILE" || fail '503 Service Unavailable' 'CSRF state is unavailable.'
    case $CSRF_TOKEN in
        *[!0-9a-f]*|'') fail '503 Service Unavailable' 'CSRF state is invalid.' ;;
    esac
    [ "${#CSRF_TOKEN}" -eq 64 ] || fail '503 Service Unavailable' 'CSRF state is invalid.'

    REQ_DIR=$(make_temp_dir "$RUN_DIR/request.XXXXXX") || fail '503 Service Unavailable' 'Cannot allocate request state.'
fi

acquire_lock() {
    attempts=0
    while [ "$attempts" -lt 5 ]; do
        if mkdir "$LOCK_DIR" 2>/dev/null; then
            printf '%s\n' "$$" > "$LOCK_DIR/pid" || {
                rmdir "$LOCK_DIR" 2>/dev/null || :
                return 1
            }
            LOCK_HELD=1
            return 0
        fi

        owner=
        [ -f "$LOCK_DIR/pid" ] && IFS= read -r owner < "$LOCK_DIR/pid"
        case $owner in
            ''|*[!0-9]*) ;;
            *)
                if ! kill -0 "$owner" 2>/dev/null; then
                    rm -f "$LOCK_DIR/pid"
                    rmdir "$LOCK_DIR" 2>/dev/null || :
                    continue
                fi
                ;;
        esac
        attempts=$((attempts + 1))
        sleep 1
    done
    return 1
}

normalize_domains() {
    awk -v max_domains="$MAX_DOMAINS" '
        function invalid(reason) {
            printf "line %d: %s\n", NR, reason > "/dev/stderr"
            exit 1
        }
        {
            domain = $0
            sub(/\r$/, "", domain)
            sub(/^[ \t]+/, "", domain)
            sub(/[ \t]+$/, "", domain)
            if (domain == "") next

            domain = tolower(domain)
            if (length(domain) > 253) invalid("domain exceeds 253 bytes")
            labels = split(domain, label, "[.]")
            if (labels < 2) invalid("domain must contain at least two labels")

            for (i = 1; i <= labels; i++) {
                if (length(label[i]) < 1 || length(label[i]) > 63) invalid("label length is outside 1-63 bytes")
                if (label[i] !~ /^[a-z0-9-]+$/) invalid("domain contains a forbidden character")
                if (substr(label[i], 1, 1) !~ /^[a-z0-9]$/ || substr(label[i], length(label[i]), 1) !~ /^[a-z0-9]$/)
                    invalid("label begins or ends with a hyphen")
            }
            if (label[labels] !~ /[a-z]/) invalid("final label must contain a letter")

            if (!(domain in seen)) {
                count++
                if (count > max_domains) invalid("too many domains")
                seen[domain] = 1
                print domain
            }
        }
    ' "$1" > "$2" 2> "$REQ_DIR/validation-error"
}

file_bytes() {
    wc -c < "$1" 2>/dev/null | tr -d '[:space:]'
}

file_lines() {
    wc -l < "$1" 2>/dev/null | tr -d '[:space:]'
}

read_policy() {
    [ -f "$DOMAIN_LIST" ] && [ ! -L "$DOMAIN_LIST" ] && [ -r "$DOMAIN_LIST" ] || return 1
    policy_bytes=$(file_bytes "$DOMAIN_LIST") || return 1
    case $policy_bytes in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$policy_bytes" -le "$MAX_BYTES" ] || return 2
    normalize_domains "$DOMAIN_LIST" "$1" || return 3
}

validate_one_domain() {
    [ -f "$1" ] || return 1
    one_bytes=$(file_bytes "$1") || return 1
    case $one_bytes in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$one_bytes" -gt 0 ] && [ "$one_bytes" -le 253 ] || return 1
    normalize_domains "$1" "$2" || return 1
    domain_count=$(file_lines "$2") || return 1
    [ "$domain_count" -eq 1 ]
}

delete_domain() {
    IFS= read -r target < "$2" || return 1
    awk -v target="$target" '$0 != target' "$1" > "$3"
}

policy_within_limits() {
    [ -f "$1" ] && [ ! -L "$1" ] || return 1
    policy_bytes=$(file_bytes "$1") || return 1
    case $policy_bytes in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$policy_bytes" -le "$MAX_BYTES" ] || return 1
    policy_lines=$(file_lines "$1") || return 1
    case $policy_lines in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "$policy_lines" -le "$MAX_DOMAINS" ]
}

replace_policy() {
    policy_within_limits "$1" || return 1
    [ -f "$DOMAIN_LIST" ] && [ ! -L "$DOMAIN_LIST" ] && [ -w "$DOMAIN_LIST" ] || return 1
    POLICY_TMP=$(make_temp_file "${DOMAIN_LIST}.tmp.XXXXXX") || return 1
    cp -p "$DOMAIN_LIST" "$POLICY_TMP" || return 1
    cat "$1" > "$POLICY_TMP" || return 1
    # ponytail: same-filesystem rename is atomic, not power-loss durable; add an fsync-capable helper only if crash durability is required.
    mv -f "$POLICY_TMP" "$DOMAIN_LIST" || return 1
    discard_temp_file "$POLICY_TMP" || return 1
    POLICY_TMP=
}

json_domain_array() {
    awk '
        BEGIN { printf "[" }
        {
            if (NR > 1) printf ","
            printf "\"%s\"", $0
        }
        END { printf "]" }
    ' "$1"
}

respond_list() {
    headers '200 OK'
    printf '{"ok":true,"csrf":'
    json_quote "$CSRF_TOKEN"
    printf ',"domains":'
    json_domain_array "$1"
    printf ',"message":'
    json_quote "$2"
    printf '}\n'
    exit 0
}

parse_post() {
    case ${CONTENT_TYPE:-} in
        application/x-www-form-urlencoded|application/x-www-form-urlencoded\;*) ;;
        *) return 1 ;;
    esac
    case ${CONTENT_LENGTH:-} in
        ''|*[!0-9]*) return 1 ;;
    esac
    [ "${#CONTENT_LENGTH}" -le 6 ] && [ "$CONTENT_LENGTH" -gt 0 ] && [ "$CONTENT_LENGTH" -le "$MAX_REQUEST_BYTES" ] || return 1

    dd bs=1 count="$CONTENT_LENGTH" of="$REQ_DIR/body" 2>/dev/null || return 1
    actual_bytes=$(file_bytes "$REQ_DIR/body") || return 1
    [ "$actual_bytes" -eq "$CONTENT_LENGTH" ] || return 1
    tr -d 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789%&=+._~-' < "$REQ_DIR/body" > "$REQ_DIR/invalid-bytes" || return 1
    [ ! -s "$REQ_DIR/invalid-bytes" ] || return 1

    awk -v out="$REQ_DIR" '
        function reject() { failed = 1; exit 1 }
        function hex(c, position) {
            position = index("0123456789abcdef", tolower(c))
            return position ? position - 1 : -1
        }
        function decode(value, result, i, c, high, low, number) {
            result = ""
            for (i = 1; i <= length(value); i++) {
                c = substr(value, i, 1)
                if (c == "+") result = result " "
                else if (c == "%") {
                    if (i + 2 > length(value)) { failed = 1; return "" }
                    high = hex(substr(value, i + 1, 1))
                    low = hex(substr(value, i + 2, 1))
                    if (high < 0 || low < 0) { failed = 1; return "" }
                    number = high * 16 + low
                    if (number != 10 && (number < 32 || number > 126)) { failed = 1; return "" }
                    result = result sprintf("%c", number)
                    i += 2
                } else result = result c
            }
            return result
        }
        {
            if (NR != 1) reject()
            pairs = split($0, pair, "&")
            if (pairs < 1) reject()
            for (i = 1; i <= pairs; i++) {
                equals = index(pair[i], "=")
                if (equals < 2) reject()
                key = substr(pair[i], 1, equals - 1)
                raw = substr(pair[i], equals + 1)
                if (key != "action" && key != "csrf" && key != "domain" && key != "domains") reject()
                if (seen[key]++) reject()
                value = decode(raw)
                if (failed || (key != "domains" && index(value, "\n"))) reject()
                path = out "/" key
                printf "%s", value > path
                close(path)
                print key >> (out "/manifest")
            }
        }
        END { if (NR != 1 || failed) exit 1 }
    ' "$REQ_DIR/body"
}

has_param() {
    grep -qx "$1" "$REQ_DIR/manifest" 2>/dev/null
}

check_post_params() {
    param_count=$(file_lines "$REQ_DIR/manifest") || return 1
    case $1 in
        add|delete)
            [ "$param_count" -eq 3 ] && has_param action && has_param csrf && has_param domain
            ;;
        save)
            [ "$param_count" -eq 3 ] && has_param action && has_param csrf && has_param domains
            ;;
        apply)
            [ "$param_count" -eq 2 ] && has_param action && has_param csrf
            ;;
        *) return 1 ;;
    esac
}

self_check() (
    check_root=$(make_temp_dir "${TMPDIR:-/tmp}/domain-vpn-ui-check.XXXXXX") || exit 1
    trap 'rm -rf "$check_root"' 0 1 2 15
    RUN_DIR=$check_root
    DOMAIN_LIST=$RUN_DIR/policy
    LOCK_DIR=$RUN_DIR/policy.lock
    TOKEN_FILE=$RUN_DIR/csrf-token
    REQ_DIR=$RUN_DIR/request
    mkdir "$REQ_DIR" || exit 1

    assert_equal() {
        [ "$1" = "$2" ] || {
            printf 'self-check: %s\n' "$3" >&2
            exit 1
        }
    }

    printf 'Example.COM\nexample.com\nsub.example.com\n' > "$DOMAIN_LIST" || exit 1
    normalize_domains "$DOMAIN_LIST" "$REQ_DIR/normalized" || exit 1
    normalized=$(cat "$REQ_DIR/normalized") || exit 1
    assert_equal "$normalized" 'example.com
sub.example.com' 'duplicate removal or normalization failed'

    printf 'bad_domain\n' > "$REQ_DIR/invalid-input" || exit 1
    if normalize_domains "$REQ_DIR/invalid-input" "$REQ_DIR/invalid-output"; then
        printf '%s\n' 'self-check: invalid domain was accepted' >&2
        exit 1
    fi

    printf 'foo.example\nnotfoo.example\n' > "$DOMAIN_LIST" || exit 1
    printf 'foo.example\n' > "$REQ_DIR/target" || exit 1
    delete_domain "$DOMAIN_LIST" "$REQ_DIR/target" "$REQ_DIR/deleted" || exit 1
    deleted=$(cat "$REQ_DIR/deleted") || exit 1
    assert_equal "$deleted" 'notfoo.example' 'deletion was not exact-line only'
    replace_policy "$REQ_DIR/deleted" || exit 1
    committed=$(cat "$DOMAIN_LIST") || exit 1
    assert_equal "$committed" 'notfoo.example' 'atomic policy replacement failed'

    printf '%s\n' 'self-check: ok'
)

if [ "$SELF_CHECK" = 1 ]; then
    self_check
    exit $?
fi

make_native_token() {
    token_tmp=$(make_temp_file "$RUN_DIR/native-token.XXXXXX") || return 1
    native_token=$(random_hex 32) || { discard_temp_file "$token_tmp"; return 1; }
    printf '%s\n' "$native_token" > "$token_tmp" || { discard_temp_file "$token_tmp"; return 1; }
    chmod 600 "$token_tmp" || { discard_temp_file "$token_tmp"; return 1; }
    mv -f "$token_tmp" "$RUN_DIR/native-token" || { discard_temp_file "$token_tmp"; return 1; }
    discard_temp_file "$token_tmp"
}

native_state() {
    state_ok=$1
    state_request=$2
    state_message=$3
    state_domains=$4
    state_token=
    [ -f "$RUN_DIR/native-token" ] && [ ! -L "$RUN_DIR/native-token" ] && IFS= read -r state_token < "$RUN_DIR/native-token"
    case $state_token in
        ''|*[!0-9a-f]*) return 1 ;;
    esac
    [ "${#state_token}" -eq 64 ] || return 1
    NATIVE_STATE_TMP=$(make_temp_file "$NATIVE_STATE_DIR/state.json.XXXXXX") || return 1
    {
        printf '{"ok":%s,"request":' "$state_ok"
        json_quote "$state_request"
        printf ',"token":'
        json_quote "$state_token"
        printf ',"domains":'
        if [ -n "$state_domains" ] && [ -f "$state_domains" ]; then
            json_domain_array "$state_domains"
        else
            printf '[]'
        fi
        printf ',"message":'
        json_quote "$state_message"
        printf '}\n'
    } > "$NATIVE_STATE_TMP" || return 1
    chmod 644 "$NATIVE_STATE_TMP" || return 1
    mv -f "$NATIVE_STATE_TMP" "$NATIVE_STATE_DIR/state.json" || return 1
    discard_temp_file "$NATIVE_STATE_TMP" || return 1
    NATIVE_STATE_TMP=
}

native_init() {
    awk '$1 == "Uid:" { found = 1; root = ($2 == 0) } END { exit !(found && root) }' /proc/self/status 2>/dev/null || return 1
    [ ! -L "$RUN_DIR" ] || return 1
    mkdir -p "$RUN_DIR" || return 1
    [ -d "$RUN_DIR" ] && [ ! -L "$RUN_DIR" ] || return 1
    chmod 700 "$RUN_DIR" || return 1

    NATIVE_WEB_ROOT=$(readlink /www/user 2>/dev/null) || return 1
    case $NATIVE_WEB_ROOT in
        /tmp/*) ;;
        *) return 1 ;;
    esac
    NATIVE_STATE_DIR=$NATIVE_WEB_ROOT/domain-vpn-ui
    [ -d "$NATIVE_STATE_DIR" ] && [ ! -L "$NATIVE_STATE_DIR" ] && [ -w "$NATIVE_STATE_DIR" ] || return 1
    REQ_DIR=$(make_temp_dir "$RUN_DIR/request.XXXXXX") || return 1
}

native_read_policy() {
    read_status=0
    read_policy "$REQ_DIR/current" || read_status=$?
    case $read_status in
        0) return 0 ;;
        2) native_state false "$native_request" 'The existing policy file is too large.' '' ;;
        3) native_state false "$native_request" 'The existing policy file contains an invalid domain.' '' ;;
        *) native_state false "$native_request" 'Cannot read the existing policy file.' '' ;;
    esac
    return 1
}

native_parse_settings() {
    [ -f "$NATIVE_SETTINGS" ] && [ ! -L "$NATIVE_SETTINGS" ] && [ -r "$NATIVE_SETTINGS" ] || return 1
    awk -v out="$REQ_DIR" '
        function capture(key, path, value) {
            if (seen[key]++) exit 1
            value = substr($0, length(key) + 1)
            sub(/^ /, "", value)
            printf "%s", value > (out "/" path)
            close(out "/" path)
        }
        /^domainvpnui_action( |$)/ { capture("domainvpnui_action", "native-action"); next }
        /^domainvpnui_domain( |$)/ { capture("domainvpnui_domain", "native-domain"); next }
        /^domainvpnui_request( |$)/ { capture("domainvpnui_request", "native-request"); next }
        /^domainvpnui_token( |$)/ { capture("domainvpnui_token", "native-token"); next }
        END {
            if (seen["domainvpnui_action"] != 1 || seen["domainvpnui_domain"] != 1 ||
                seen["domainvpnui_request"] != 1 || seen["domainvpnui_token"] != 1) exit 1
        }
    ' "$NATIVE_SETTINGS"
}

native_main() {
    native_init || {
        printf '%s\n' 'native UI: unsafe or unavailable runtime state' >&2
        return 1
    }
    native_request=0

    if [ "$MODE" = native-event ]; then
        native_parse_settings || {
            printf '%s\n' 'native UI: invalid authenticated request data' >&2
            return 1
        }
        native_action=$(cat "$REQ_DIR/native-action") || return 1
        native_domain=$(cat "$REQ_DIR/native-domain") || return 1
        native_request=$(cat "$REQ_DIR/native-request") || return 1
        supplied_token=$(cat "$REQ_DIR/native-token") || return 1
        case $native_request in
            ''|*[!0-9]*) printf '%s\n' 'native UI: invalid request identifier' >&2; return 1 ;;
        esac
        [ "${#native_request}" -ge 10 ] && [ "${#native_request}" -le 20 ] || {
            printf '%s\n' 'native UI: invalid request identifier' >&2
            return 1
        }
        case $native_action in
            reload|add|delete|apply) ;;
            *) printf '%s\n' 'native UI: invalid action' >&2; return 1 ;;
        esac
    else
        native_action=reload
        native_domain=
    fi

    acquire_lock || {
        printf '%s\n' 'native UI: policy is busy' >&2
        return 1
    }

    if [ "$MODE" = native-event ]; then
        token_file=$RUN_DIR/native-token
        [ -f "$token_file" ] && [ ! -L "$token_file" ] && [ -r "$token_file" ] || {
            printf '%s\n' 'native UI: CSRF state is unavailable' >&2
            return 1
        }
        expected_token=
        IFS= read -r expected_token < "$token_file" || return 1
        case $expected_token in
            ''|*[!0-9a-f]*) printf '%s\n' 'native UI: CSRF state is invalid' >&2; return 1 ;;
        esac
        [ "${#expected_token}" -eq 64 ] && [ "$supplied_token" = "$expected_token" ] || {
            printf '%s\n' 'native UI: CSRF validation failed' >&2
            return 1
        }
    fi

    make_native_token || {
        native_state false "$native_request" 'Cannot rotate CSRF state; no action was performed.' '' || :
        return 1
    }

    case $native_action in
        reload)
            native_read_policy || return 1
            native_state true "$native_request" '' "$REQ_DIR/current"
            ;;
        add)
            printf '%s' "$native_domain" > "$REQ_DIR/domain" || return 1
            validate_one_domain "$REQ_DIR/domain" "$REQ_DIR/requested" || {
                native_state false "$native_request" 'Enter one valid domain.' ''
                return 1
            }
            native_read_policy || return 1
            cat "$REQ_DIR/current" "$REQ_DIR/requested" > "$REQ_DIR/combined" || return 1
            normalize_domains "$REQ_DIR/combined" "$REQ_DIR/next" || {
                native_state false "$native_request" 'The updated policy is invalid.' "$REQ_DIR/current"
                return 1
            }
            replace_policy "$REQ_DIR/next" || {
                native_state false "$native_request" 'The policy update was not committed.' "$REQ_DIR/current"
                return 1
            }
            native_state true "$native_request" 'Domain added.' "$REQ_DIR/next"
            ;;
        delete)
            printf '%s' "$native_domain" > "$REQ_DIR/domain" || return 1
            validate_one_domain "$REQ_DIR/domain" "$REQ_DIR/requested" || {
                native_state false "$native_request" 'Select one valid domain.' ''
                return 1
            }
            native_read_policy || return 1
            delete_domain "$REQ_DIR/current" "$REQ_DIR/requested" "$REQ_DIR/next" || return 1
            replace_policy "$REQ_DIR/next" || {
                native_state false "$native_request" 'The policy update was not committed.' "$REQ_DIR/current"
                return 1
            }
            native_state true "$native_request" 'Domain removed.' "$REQ_DIR/next"
            ;;
        apply)
            native_read_policy || return 1
            [ -f "$APPLY_SCRIPT" ] && [ ! -L "$APPLY_SCRIPT" ] && [ -x "$APPLY_SCRIPT" ] || {
                native_state false "$native_request" 'The routing script is unavailable.' "$REQ_DIR/current"
                return 1
            }
            if "$APPLY_SCRIPT" querypolicy all > /dev/null 2>&1; then
                native_state true "$native_request" 'Routing policy applied.' "$REQ_DIR/current"
                return 0
            fi
            native_state false "$native_request" 'The routing policy command failed.' "$REQ_DIR/current"
            return 1
            ;;
    esac
}

native_self_check() (
    check_root=$(make_temp_dir "${TMPDIR:-/tmp}/domain-vpn-ui-native-check.XXXXXX") || exit 1
    trap 'rm -rf "$check_root"' 0 1 2 15
    RUN_DIR=$check_root/run
    LOCK_DIR=$RUN_DIR/policy.lock
    DOMAIN_LIST=$check_root/policy
    APPLY_SCRIPT=$check_root/apply.sh
    NATIVE_STATE_DIR=$check_root/state
    NATIVE_SETTINGS=$check_root/custom_settings.txt
    mkdir -p "$RUN_DIR" "$NATIVE_STATE_DIR" || exit 1

    TOKEN_A=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    TOKEN_B=bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb
    TOKEN_C=cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc
    TOKEN_D=dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd
    TOKEN_E=eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee
    printf '%s\n' 0 > "$check_root/token-count" || exit 1

    native_init() {
        REQ_DIR=$(make_temp_dir "$RUN_DIR/request.XXXXXX") || return 1
    }

    make_native_token() {
        token_count=$(cat "$check_root/token-count") || return 1
        case $token_count in
            0) generated_token=$TOKEN_A ;;
            1) generated_token=$TOKEN_B ;;
            2) generated_token=$TOKEN_C ;;
            3) generated_token=$TOKEN_D ;;
            4) generated_token=$TOKEN_E ;;
            *) return 1 ;;
        esac
        token_tmp=$(make_temp_file "$RUN_DIR/native-token.XXXXXX") || return 1
        printf '%s\n' "$generated_token" > "$token_tmp" || return 1
        chmod 600 "$token_tmp" || return 1
        mv -f "$token_tmp" "$RUN_DIR/native-token" || return 1
        discard_temp_file "$token_tmp" || return 1
        printf '%s\n' $((token_count + 1)) > "$check_root/token-count"
    }

    assert_file() {
        expected_file=$1
        actual_file=$2
        check_message=$3
        if ! cmp -s "$expected_file" "$actual_file"; then
            printf 'native self-check: %s\n' "$check_message" >&2
            exit 1
        fi
    }

    assert_contains() {
        grep -Fq "$1" "$2" || {
            printf 'native self-check: %s\n' "$3" >&2
            exit 1
        }
    }

    write_settings() {
        {
            printf 'domainvpnui_action %s\n' "$1"
            printf 'domainvpnui_domain %s\n' "$2"
            printf 'domainvpnui_request %s\n' "$3"
            printf 'domainvpnui_token %s\n' "$4"
        } > "$NATIVE_SETTINGS"
    }

    run_native() {
        native_status=0
        native_main || native_status=$?
        cleanup
        return "$native_status"
    }

    printf 'Example.COM\nother.example\n' > "$DOMAIN_LIST" || exit 1
    cat > "$APPLY_SCRIPT" <<EOF
#!/bin/sh
[ "\$#" -eq 2 ] && [ "\$1" = querypolicy ] && [ "\$2" = all ] || exit 9
printf '%s %s\n' "\$1" "\$2" > "$check_root/applied"
EOF
    chmod 700 "$APPLY_SCRIPT" || exit 1

    MODE=native-refresh
    run_native || exit 1
    assert_contains '"request":"0","token":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"' "$NATIVE_STATE_DIR/state.json" 'initial state correlation or token generation failed'
    assert_contains '"domains":["example.com","other.example"]' "$NATIVE_STATE_DIR/state.json" 'initial policy refresh failed'

    MODE=native-event
    write_settings add New.Example 1700000000001 "$TOKEN_A"
    run_native || exit 1
    printf 'example.com\nother.example\nnew.example\n' > "$check_root/expected"
    assert_file "$check_root/expected" "$DOMAIN_LIST" 'native add, normalization, or atomic replacement failed'
    assert_contains '"request":"1700000000001","token":"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"' "$NATIVE_STATE_DIR/state.json" 'add response correlation or token rotation failed'

    cp "$NATIVE_STATE_DIR/state.json" "$check_root/state-before-replay" || exit 1
    cp "$DOMAIN_LIST" "$check_root/policy-before-replay" || exit 1
    write_settings delete example.com 1700000000002 "$TOKEN_A"
    if run_native; then
        printf '%s\n' 'native self-check: a replayed token was accepted' >&2
        exit 1
    fi
    assert_file "$check_root/policy-before-replay" "$DOMAIN_LIST" 'replayed token changed the policy'
    assert_file "$check_root/state-before-replay" "$NATIVE_STATE_DIR/state.json" 'replayed token overwrote authenticated state'

    write_settings delete example.com 1700000000003 "$TOKEN_B"
    run_native || exit 1
    printf 'other.example\nnew.example\n' > "$check_root/expected"
    assert_file "$check_root/expected" "$DOMAIN_LIST" 'native exact-line deletion failed'
    assert_contains '"request":"1700000000003","token":"cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"' "$NATIVE_STATE_DIR/state.json" 'delete response correlation or token rotation failed'

    write_settings reload '' 1700000000004 "$TOKEN_C"
    run_native || exit 1
    assert_contains '"request":"1700000000004","token":"dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"' "$NATIVE_STATE_DIR/state.json" 'reload response correlation or token rotation failed'
    assert_contains '"domains":["other.example","new.example"]' "$NATIVE_STATE_DIR/state.json" 'native reload failed'

    write_settings apply '' 1700000000005 "$TOKEN_D"
    run_native || exit 1
    printf 'querypolicy all\n' > "$check_root/expected-apply"
    assert_file "$check_root/expected-apply" "$check_root/applied" 'Apply invoked anything other than the fixed command'
    assert_contains '"request":"1700000000005","token":"eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee"' "$NATIVE_STATE_DIR/state.json" 'Apply response correlation or token rotation failed'

    native_init || exit 1
    write_settings reload '' 1700000000006 "$TOKEN_E"
    printf 'domainvpnui_action reload\n' >> "$NATIVE_SETTINGS" || exit 1
    if native_parse_settings; then
        printf '%s\n' 'native self-check: duplicate custom settings were accepted' >&2
        exit 1
    fi
    cleanup

    printf '%s\n' 'native self-check: ok'
)

case $MODE in
    native-self-check)
        native_self_check
        exit $?
        ;;
    native-event|native-refresh)
        native_main
        exit $?
        ;;
esac

case ${REQUEST_METHOD:-} in
    GET)
        [ -z "${QUERY_STRING:-}" ] || fail '400 Bad Request' 'Query parameters are not supported.'
        acquire_lock || fail '423 Locked' 'The policy is busy; retry shortly.'
        case_read=0
        read_policy "$REQ_DIR/current" || case_read=$?
        case $case_read in
            0) respond_list "$REQ_DIR/current" '' ;;
            2) fail '413 Content Too Large' 'The existing policy file is too large.' ;;
            3) fail '422 Unprocessable Content' 'The existing policy file contains an invalid domain.' ;;
            *) fail '500 Internal Server Error' 'Cannot read the existing policy file.' ;;
        esac
        ;;
    POST)
        parse_post || fail '400 Bad Request' 'Malformed form request.'
        action=$(cat "$REQ_DIR/action" 2>/dev/null) || fail '400 Bad Request' 'Missing action.'
        check_post_params "$action" || fail '400 Bad Request' 'Unexpected form parameters.'
        supplied_token=$(cat "$REQ_DIR/csrf" 2>/dev/null) || fail '403 Forbidden' 'CSRF validation failed.'
        [ "$supplied_token" = "$CSRF_TOKEN" ] || fail '403 Forbidden' 'CSRF validation failed.'
        acquire_lock || fail '423 Locked' 'The policy is busy; retry shortly.'

        case $action in
            add)
                validate_one_domain "$REQ_DIR/domain" "$REQ_DIR/requested" || fail '422 Unprocessable Content' 'Enter one valid domain.'
                read_status=0
                read_policy "$REQ_DIR/current" || read_status=$?
                case $read_status in
                    0) ;;
                    2) fail '413 Content Too Large' 'The existing policy file is too large.' ;;
                    3) fail '422 Unprocessable Content' 'The existing policy file contains an invalid domain.' ;;
                    *) fail '500 Internal Server Error' 'Cannot read the existing policy file.' ;;
                esac
                cat "$REQ_DIR/current" "$REQ_DIR/requested" > "$REQ_DIR/combined" || fail '500 Internal Server Error' 'Cannot prepare the policy update.'
                normalize_domains "$REQ_DIR/combined" "$REQ_DIR/next" || fail '422 Unprocessable Content' 'The updated policy is invalid.'
                replace_policy "$REQ_DIR/next" || fail '500 Internal Server Error' 'The policy update was not committed.'
                respond_list "$REQ_DIR/next" 'Domain added.'
                ;;
            delete)
                validate_one_domain "$REQ_DIR/domain" "$REQ_DIR/requested" || fail '422 Unprocessable Content' 'Select one valid domain.'
                read_status=0
                read_policy "$REQ_DIR/current" || read_status=$?
                case $read_status in
                    0) ;;
                    2) fail '413 Content Too Large' 'The existing policy file is too large.' ;;
                    3) fail '422 Unprocessable Content' 'The existing policy file contains an invalid domain.' ;;
                    *) fail '500 Internal Server Error' 'Cannot read the existing policy file.' ;;
                esac
                delete_domain "$REQ_DIR/current" "$REQ_DIR/requested" "$REQ_DIR/next" || fail '500 Internal Server Error' 'Cannot prepare the policy update.'
                replace_policy "$REQ_DIR/next" || fail '500 Internal Server Error' 'The policy update was not committed.'
                respond_list "$REQ_DIR/next" 'Domain removed.'
                ;;
            save)
                normalize_domains "$REQ_DIR/domains" "$REQ_DIR/next" || fail '422 Unprocessable Content' 'The submitted list contains an invalid domain.'
                [ -f "$DOMAIN_LIST" ] && [ ! -L "$DOMAIN_LIST" ] || fail '500 Internal Server Error' 'The existing policy file is missing or unsafe.'
                replace_policy "$REQ_DIR/next" || fail '500 Internal Server Error' 'The policy update was not committed.'
                respond_list "$REQ_DIR/next" 'Domain list saved.'
                ;;
            apply)
                read_status=0
                read_policy "$REQ_DIR/current" || read_status=$?
                case $read_status in
                    0) ;;
                    2) fail '413 Content Too Large' 'The existing policy file is too large.' ;;
                    3) fail '422 Unprocessable Content' 'The existing policy file contains an invalid domain.' ;;
                    *) fail '500 Internal Server Error' 'Cannot read the existing policy file.' ;;
                esac
                [ -f "$APPLY_SCRIPT" ] && [ ! -L "$APPLY_SCRIPT" ] && [ -x "$APPLY_SCRIPT" ] || fail '500 Internal Server Error' 'The routing script is unavailable.'
                if "$APPLY_SCRIPT" querypolicy all > /dev/null 2>&1; then
                    respond_list "$REQ_DIR/current" 'Routing policy applied.'
                fi
                fail '500 Internal Server Error' 'The routing policy command failed.'
                ;;
        esac
        ;;
    *)
        headers '405 Method Not Allowed'
        printf '{"ok":false,"error":"Only GET and POST are supported."}\n'
        ;;
esac
