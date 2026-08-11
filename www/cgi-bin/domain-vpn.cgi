#!/bin/sh

PATH=/bin:/usr/bin:/sbin:/usr/sbin
LC_ALL=C
export PATH LC_ALL
unset CDPATH ENV BASH_ENV
IFS=$(printf ' \t\n_'); IFS=${IFS%_}
umask 077

SELF_CHECK=0
[ "${1:-}" = '--self-check' ] && SELF_CHECK=1
DOMAIN_LIST=/jffs/configs/domain_vpn_routing/policy_Blocked_domainlist
APPLY_SCRIPT=/jffs/scripts/domain_vpn_routing.sh
RUN_DIR=/var/run/domain-vpn-ui
LOCK_DIR=$RUN_DIR/policy.lock
TOKEN_FILE=$RUN_DIR/csrf-token
ORIGIN_FILE=$RUN_DIR/origin
MAX_BYTES=65535
MAX_REQUEST_BYTES=131071
MAX_DOMAINS=2000

REQ_DIR=
POLICY_TMP=
LOCK_HELD=0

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
    [ -z "$POLICY_TMP" ] || rm -f "$POLICY_TMP"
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

if [ "$SELF_CHECK" != 1 ]; then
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

    REQ_DIR=$(mktemp -d "$RUN_DIR/request.XXXXXX") || fail '503 Service Unavailable' 'Cannot allocate request state.'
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
    POLICY_TMP=$(mktemp "${DOMAIN_LIST}.tmp.XXXXXX") || return 1
    cp -p "$DOMAIN_LIST" "$POLICY_TMP" || return 1
    cat "$1" > "$POLICY_TMP" || return 1
    # ponytail: same-filesystem rename is atomic, not power-loss durable; add an fsync-capable helper only if crash durability is required.
    mv -f "$POLICY_TMP" "$DOMAIN_LIST" || return 1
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
    check_root=$(mktemp -d "${TMPDIR:-/tmp}/domain-vpn-ui-check.XXXXXX") || exit 1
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
