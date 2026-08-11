#!/bin/sh

PATH=/bin:/usr/bin:/sbin:/usr/sbin:/opt/bin:/opt/sbin:/opt/usr/bin:/opt/usr/sbin
LC_ALL=C
export PATH LC_ALL
unset CDPATH ENV BASH_ENV http_proxy https_proxy HTTP_PROXY HTTPS_PROXY ALL_PROXY
IFS=$(printf ' \t\n_'); IFS=${IFS%_}
umask 077

PREFIX=/jffs/addons/domain-vpn-ui
SELF=$PREFIX/native.sh
BACKEND=$PREFIX/backend.sh
PAGE_SOURCE=$PREFIX/domain-vpn-ui.asp
PAGE_SLOT=$PREFIX/page-slot
POLICY_FILE=/jffs/configs/domain_vpn_routing/policy_Blocked_domainlist
ROUTING_SCRIPT=/jffs/scripts/domain_vpn_routing.sh
SERVICE_EVENT=/jffs/scripts/service-event
SERVICES_START=/jffs/scripts/services-start
SETTINGS_FILE=/jffs/addons/custom_settings.txt
MENU_TARGET=/www/require/modules/menuTree.js
MENU_RUNTIME=/tmp/menuTree.js
WEB_LOCK_FILE=/tmp/addonwebui.lock
RUN_DIR=/var/run/domain-vpn-ui
POLICY_LOCK=$RUN_DIR/policy.lock
MARKER_BEGIN='# domain-vpn-ui-native: begin'
MARKER_END='# domain-vpn-ui-native: end'
PAGE_TITLE='Domain VPN'

SCRIPT_DIR=
WEB_ROOT=
STATE_DIR=
PAGE=
PREFERRED_PAGE=
WEB_LOCKED=0
POLICY_LOCKED=0
STAGE=
ADDONS_CREATED=0
MENU_TMP=
MENU_BACKUP=
PAGE_TMP=
TITLE_TMP=
SLOT_TMP=
HOOK_TMP=
HOOK_BACKUP=
EVENT_TMP=
EVENT_BACKUP=
START_TMP=
START_BACKUP=
SETTINGS_TMP=
SETTINGS_BACKUP=
EVENT_COMMITTED=0
START_COMMITTED=0
SETTINGS_COMMITTED=0
EVENT_INSTALLED_HASH=
START_INSTALLED_HASH=
SETTINGS_INSTALLED_HASH=

say() { printf '%s\n' "$*"; }
fail() { printf 'native UI: %s\n' "$*" >&2; return 1; }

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

file_hash() {
    run_tool md5sum "$1" 2>/dev/null | awk 'NR == 1 { print $1; found = 1 } END { exit !found }'
}

is_root() {
    awk '$1 == "Uid:" { found = 1; root = ($2 == 0) } END { exit !(found && root) }' /proc/self/status 2>/dev/null
}

release_web_lock() {
    [ "$WEB_LOCKED" = 1 ] || return 0
    run_tool flock -u 9 >/dev/null 2>&1 || :
    exec 9>&-
    WEB_LOCKED=0
}

acquire_web_lock() {
    [ ! -L "$WEB_LOCK_FILE" ] || return 1
    if [ -e "$WEB_LOCK_FILE" ]; then
        [ -f "$WEB_LOCK_FILE" ] && [ -w "$WEB_LOCK_FILE" ] || return 1
    fi
    exec 9>"$WEB_LOCK_FILE" || return 1
    run_tool flock -x 9 || {
        exec 9>&-
        return 1
    }
    WEB_LOCKED=1
}

release_policy_lock() {
    [ "$POLICY_LOCKED" = 1 ] || return 0
    lock_pid=
    [ -f "$POLICY_LOCK/pid" ] && IFS= read -r lock_pid < "$POLICY_LOCK/pid"
    if [ "$lock_pid" = "$$" ]; then
        rm -f "$POLICY_LOCK/pid"
        rmdir "$POLICY_LOCK" 2>/dev/null || :
    fi
    POLICY_LOCKED=0
}

acquire_policy_lock() {
    [ ! -L "$RUN_DIR" ] || return 1
    mkdir -p "$RUN_DIR" || return 1
    [ -d "$RUN_DIR" ] && [ ! -L "$RUN_DIR" ] || return 1
    chmod 700 "$RUN_DIR" || return 1
    lock_attempts=0
    while [ "$lock_attempts" -lt 5 ]; do
        if mkdir "$POLICY_LOCK" 2>/dev/null; then
            printf '%s\n' "$$" > "$POLICY_LOCK/pid" || {
                rmdir "$POLICY_LOCK" 2>/dev/null || :
                return 1
            }
            POLICY_LOCKED=1
            return 0
        fi
        lock_owner=
        [ -f "$POLICY_LOCK/pid" ] && IFS= read -r lock_owner < "$POLICY_LOCK/pid"
        case $lock_owner in
            ''|*[!0-9]*) ;;
            *)
                if ! kill -0 "$lock_owner" 2>/dev/null; then
                    rm -f "$POLICY_LOCK/pid"
                    rmdir "$POLICY_LOCK" 2>/dev/null || :
                    continue
                fi
                ;;
        esac
        lock_attempts=$((lock_attempts + 1))
        sleep 1
    done
    return 1
}

cleanup() {
    release_policy_lock
    release_web_lock
    for cleanup_file in "$MENU_TMP" "$MENU_BACKUP" "$PAGE_TMP" "$TITLE_TMP" "$SLOT_TMP" \
        "$HOOK_TMP" "$HOOK_BACKUP" "$EVENT_TMP" "$EVENT_BACKUP" "$START_TMP" "$START_BACKUP" \
        "$SETTINGS_TMP" "$SETTINGS_BACKUP"; do
        [ -z "$cleanup_file" ] || discard_temp_file "$cleanup_file" || :
    done
    [ -z "$STAGE" ] || rm -rf "$STAGE"
    [ "$ADDONS_CREATED" != 1 ] || rmdir /jffs/addons 2>/dev/null || :
}
trap cleanup 0
trap 'cleanup; exit 1' 1 2 15

valid_page() {
    case $1 in
        user[1-9].asp|user1[0-9].asp|user20.asp) return 0 ;;
        *) return 1 ;;
    esac
}

resolve_web_root() {
    WEB_ROOT=$(readlink /www/user 2>/dev/null) || return 1
    case $WEB_ROOT in
        /tmp/*) ;;
        *) return 1 ;;
    esac
    case $WEB_ROOT in
        *'/../'*|*/..|*'/./'*|*/.|*'//'*) return 1 ;;
    esac
    [ -d "$WEB_ROOT" ] && [ ! -L "$WEB_ROOT" ] && [ -w "$WEB_ROOT" ] || return 1
    STATE_DIR=$WEB_ROOT/domain-vpn-ui
    [ -f "$MENU_TARGET" ] && [ ! -L "$MENU_TARGET" ] && [ -r "$MENU_TARGET" ] || return 1
}

wait_for_webui() {
    wait_count=0
    while [ "$wait_count" -lt 30 ]; do
        if resolve_web_root; then
            return 0
        fi
        wait_count=$((wait_count + 1))
        sleep 1
    done
    return 1
}

title_is_ours() {
    [ -f "$1" ] && [ ! -L "$1" ] && [ "$(wc -c < "$1" 2>/dev/null | tr -d '[:space:]')" = 11 ] &&
        [ "$(cat "$1" 2>/dev/null)" = "$PAGE_TITLE" ]
}

read_page_slot() {
    [ -f "$PAGE_SLOT" ] && [ ! -L "$PAGE_SLOT" ] && [ -r "$PAGE_SLOT" ] || return 1
    PREFERRED_PAGE=
    IFS= read -r PREFERRED_PAGE < "$PAGE_SLOT" || return 1
    valid_page "$PREFERRED_PAGE"
}

choose_page() {
    source_hash=$(file_hash "$PAGE_SOURCE") || return 1
    first_free=
    preferred_page=
    for page_number in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
        candidate=user$page_number.asp
        candidate_path=$WEB_ROOT/$candidate
        candidate_title=$WEB_ROOT/user$page_number.title
        if [ "$candidate" = "$PREFERRED_PAGE" ]; then
            if [ -e "$candidate_path" ] || [ -L "$candidate_path" ]; then
                [ -f "$candidate_path" ] && [ ! -L "$candidate_path" ] || return 1
                [ "$(file_hash "$candidate_path")" = "$source_hash" ] || return 1
            fi
            if [ -e "$candidate_title" ] || [ -L "$candidate_title" ]; then
                title_is_ours "$candidate_title" || return 1
            fi
            preferred_page=$candidate
        elif [ ! -e "$candidate_path" ] && [ ! -L "$candidate_path" ] &&
            [ ! -e "$candidate_title" ] && [ ! -L "$candidate_title" ]; then
            [ -n "$first_free" ] || first_free=$candidate
        fi
    done
    PAGE=${preferred_page:-$first_free}
    [ -n "$PAGE" ]
}

prepare_state() {
    if [ -e "$STATE_DIR" ] || [ -L "$STATE_DIR" ]; then
        [ -d "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ] && [ -w "$STATE_DIR" ] || return 1
    else
        mkdir "$STATE_DIR" || return 1
    fi
    chmod 755 "$STATE_DIR"
}

copy_runtime_page() {
    page_path=$WEB_ROOT/$PAGE
    page_base=${PAGE%.asp}
    title_path=$WEB_ROOT/$page_base.title
    if [ -e "$page_path" ] || [ -L "$page_path" ]; then
        [ -f "$page_path" ] && [ ! -L "$page_path" ] || return 1
        [ "$(file_hash "$page_path")" = "$(file_hash "$PAGE_SOURCE")" ] || return 1
    fi
    if [ -e "$title_path" ] || [ -L "$title_path" ]; then
        title_is_ours "$title_path" || return 1
    fi

    PAGE_TMP=$(make_temp_file "$WEB_ROOT/.domain-vpn-ui-page.XXXXXX") || return 1
    cp "$PAGE_SOURCE" "$PAGE_TMP" || return 1
    chmod 644 "$PAGE_TMP" || return 1
    mv -f "$PAGE_TMP" "$page_path" || return 1
    discard_temp_file "$PAGE_TMP" || return 1
    PAGE_TMP=

    TITLE_TMP=$(make_temp_file "$WEB_ROOT/.domain-vpn-ui-title.XXXXXX") || return 1
    printf '%s\n' "$PAGE_TITLE" > "$TITLE_TMP" || return 1
    chmod 644 "$TITLE_TMP" || return 1
    mv -f "$TITLE_TMP" "$title_path" || return 1
    discard_temp_file "$TITLE_TMP" || return 1
    TITLE_TMP=
}

menu_transform() {
    menu_mode=$1
    menu_input=$2
    menu_output=$3
    if [ "$menu_mode" = add ]; then
        awk -v page="$PAGE" '
            {
                line = $0
                sub(/^[ \t]*/, "", line)
                sub(/[ \t]*$/, "", line)
                owned = "{url: \"" page "\", tabName: \"Domain VPN\"},"
                has_title = index(line, "tabName: \"Domain VPN\"")
                has_page = index(line, "url: \"" page "\"")
                if (has_title || has_page) {
                    if (line != owned || removed++) exit 2
                    next
                }
                if (line == "menuName: \"VPN\",") {
                    vpn++
                    if (vpn > 1) exit 2
                    in_vpn = 1
                }
                if (in_vpn && line == "{url: \"NULL\", tabName: \"__INHERIT__\"}") {
                    indent = substr($0, 1, index($0, "{") - 1)
                    printf "%s{url: \"%s\", tabName: \"Domain VPN\"},\n", indent, page
                    inserted++
                    in_vpn = 0
                }
                print
            }
            END { if (vpn != 1 || inserted != 1) exit 2 }
        ' "$menu_input" > "$menu_output"
    else
        awk -v page="$PAGE" '
            {
                line = $0
                sub(/^[ \t]*/, "", line)
                sub(/[ \t]*$/, "", line)
                owned = "{url: \"" page "\", tabName: \"Domain VPN\"},"
                has_title = index(line, "tabName: \"Domain VPN\"")
                has_page = index(line, "url: \"" page "\"")
                if (has_title || has_page) {
                    if (line != owned || removed++) exit 2
                    next
                }
                print
            }
        ' "$menu_input" > "$menu_output"
    fi
}

update_menu() {
    menu_mode=$1
    [ ! -L "$MENU_RUNTIME" ] || return 1
    if [ -e "$MENU_RUNTIME" ]; then
        [ -f "$MENU_RUNTIME" ] && [ -r "$MENU_RUNTIME" ] && [ -w "$MENU_RUNTIME" ] || return 1
    else
        cp -p "$MENU_TARGET" "$MENU_RUNTIME" || return 1
    fi

    menu_before=$(file_hash "$MENU_RUNTIME") || return 1
    MENU_TMP=$(make_temp_file /tmp/menuTree.domain-vpn-ui.XXXXXX) || return 1
    menu_transform "$menu_mode" "$MENU_RUNTIME" "$MENU_TMP" || return 1
    chmod 644 "$MENU_TMP" || return 1
    menu_after=$(file_hash "$MENU_TMP") || return 1
    if [ "$menu_after" = "$menu_before" ]; then
        discard_temp_file "$MENU_TMP" || return 1
        MENU_TMP=
        if awk -v target="$MENU_TARGET" '$2 == target { found = 1 } END { exit !found }' /proc/mounts 2>/dev/null; then
            return 0
        fi
        run_tool mount -o bind "$MENU_RUNTIME" "$MENU_TARGET"
        return $?
    fi

    [ "$(file_hash "$MENU_RUNTIME")" = "$menu_before" ] || return 1
    MENU_BACKUP=$(make_temp_file /tmp/menuTree.domain-vpn-ui.backup.XXXXXX) || return 1
    cp -p "$MENU_RUNTIME" "$MENU_BACKUP" || return 1
    mv -f "$MENU_TMP" "$MENU_RUNTIME" || return 1
    discard_temp_file "$MENU_TMP" || return 1
    MENU_TMP=

    run_tool umount "$MENU_TARGET" >/dev/null 2>&1 || :
    if run_tool mount -o bind "$MENU_RUNTIME" "$MENU_TARGET"; then
        discard_temp_file "$MENU_BACKUP" || return 1
        MENU_BACKUP=
        return 0
    fi

    mv -f "$MENU_BACKUP" "$MENU_RUNTIME" || return 1
    discard_temp_file "$MENU_BACKUP" || return 1
    MENU_BACKUP=
    run_tool mount -o bind "$MENU_RUNTIME" "$MENU_TARGET" >/dev/null 2>&1 || :
    return 1
}

write_page_slot() {
    SLOT_TMP=$(make_temp_file "$PREFIX/page-slot.XXXXXX") || return 1
    printf '%s\n' "$PAGE" > "$SLOT_TMP" || return 1
    chmod 600 "$SLOT_TMP" || return 1
    mv -f "$SLOT_TMP" "$PAGE_SLOT" || return 1
    discard_temp_file "$SLOT_TMP" || return 1
    SLOT_TMP=
}

remove_runtime_page() {
    page_path=$WEB_ROOT/$PAGE
    title_path=$WEB_ROOT/${PAGE%.asp}.title
    if [ -e "$page_path" ] || [ -L "$page_path" ]; then
        [ -f "$page_path" ] && [ ! -L "$page_path" ] || return 1
        [ "$(file_hash "$page_path")" = "$(file_hash "$PAGE_SOURCE")" ] || return 1
        rm -f "$page_path" || return 1
    fi
    if [ -e "$title_path" ] || [ -L "$title_path" ]; then
        title_is_ours "$title_path" || return 1
        rm -f "$title_path" || return 1
    fi
}

remove_state() {
    if [ -e "$RUN_DIR/native-token" ] || [ -L "$RUN_DIR/native-token" ]; then
        [ -f "$RUN_DIR/native-token" ] && [ ! -L "$RUN_DIR/native-token" ] || return 1
        rm -f "$RUN_DIR/native-token" || return 1
    fi
    if [ -e "$STATE_DIR" ] || [ -L "$STATE_DIR" ]; then
        [ -d "$STATE_DIR" ] && [ ! -L "$STATE_DIR" ] || return 1
        for state_entry in "$STATE_DIR"/* "$STATE_DIR"/.[!.]* "$STATE_DIR"/..?*; do
            [ -e "$state_entry" ] || [ -L "$state_entry" ] || continue
            state_name=${state_entry##*/}
            case $state_name in
                state.json|state.json.*) ;;
                *) return 1 ;;
            esac
            [ -f "$state_entry" ] && [ ! -L "$state_entry" ] || return 1
            rm -f "$state_entry" || return 1
        done
        rmdir "$STATE_DIR" || return 1
    fi
}

validate_installed() {
    [ -d "$PREFIX" ] && [ ! -L "$PREFIX" ] || return 1
    [ -f "$SELF" ] && [ ! -L "$SELF" ] && [ -x "$SELF" ] || return 1
    [ -f "$BACKEND" ] && [ ! -L "$BACKEND" ] && [ -x "$BACKEND" ] || return 1
    [ -f "$PAGE_SOURCE" ] && [ ! -L "$PAGE_SOURCE" ] && [ -r "$PAGE_SOURCE" ] || return 1
}

validate_prefix_contents() {
    validate_installed || return 1
    for installed_entry in "$PREFIX"/* "$PREFIX"/.[!.]* "$PREFIX"/..?*; do
        [ -e "$installed_entry" ] || [ -L "$installed_entry" ] || continue
        case $installed_entry in
            "$SELF"|"$BACKEND"|"$PAGE_SOURCE"|"$PAGE_SLOT") ;;
            *) return 1 ;;
        esac
    done
}

start_ui() {
    validate_installed || return 1
    wait_for_webui || return 1
    PREFERRED_PAGE=
    if [ -e "$PAGE_SLOT" ] || [ -L "$PAGE_SLOT" ]; then
        read_page_slot || return 1
    fi
    acquire_web_lock || return 1
    choose_page || return 1
    prepare_state || return 1
    "$BACKEND" --native-refresh || return 1
    copy_runtime_page || return 1
    update_menu add || return 1
    write_page_slot || return 1
    release_web_lock
    say "Native Domain VPN UI mounted as $PAGE."
}

stop_ui() {
    validate_installed || return 1
    wait_for_webui || return 1
    if [ -z "$PAGE" ]; then
        read_page_slot || return 1
        PAGE=$PREFERRED_PAGE
    fi
    acquire_web_lock || return 1
    acquire_policy_lock || return 1
    update_menu remove || return 1
    remove_runtime_page || return 1
    remove_state || return 1
    release_policy_lock
    rmdir "$RUN_DIR" 2>/dev/null || :
    release_web_lock
}

remove_prefix() {
    validate_prefix_contents || return 1
    rm -f "$PAGE_SLOT" "$PAGE_SOURCE" "$BACKEND" "$SELF" || return 1
    rmdir "$PREFIX"
}

safe_hook() {
    hook_path=$1
    if [ -e "$hook_path" ] || [ -L "$hook_path" ]; then
        [ -f "$hook_path" ] && [ ! -L "$hook_path" ] && [ -r "$hook_path" ] &&
            [ -w "$hook_path" ] && [ -x "$hook_path" ]
    else
        [ -d "${hook_path%/*}" ] && [ -w "${hook_path%/*}" ]
    fi
}

prepare_hook_add() {
    hook_path=$1
    hook_kind=$2
    HOOK_TMP=
    HOOK_BACKUP=
    HOOK_BEFORE=absent
    HOOK_EXISTED=0
    safe_hook "$hook_path" || return 1
    if [ -e "$hook_path" ]; then
        hook_lines=$(wc -l < "$hook_path" 2>/dev/null | tr -d '[:space:]') || return 1
        hook_records=$(awk 'END { print NR }' "$hook_path") || return 1
        [ "$hook_lines" = "$hook_records" ] || return 1
        grep -Fq "$MARKER_BEGIN" "$hook_path" && return 1
        grep -Fq "$MARKER_END" "$hook_path" && return 1
        grep -Fq 'domain-vpn-ui' "$hook_path" && return 1
        grep -Fq 'domainvpnui' "$hook_path" && return 1
        HOOK_BEFORE=$(file_hash "$hook_path") || return 1
        HOOK_BACKUP=$(make_temp_file "${hook_path}.domain-vpn-ui.backup.XXXXXX") || return 1
        cp -p "$hook_path" "$HOOK_BACKUP" || return 1
        HOOK_EXISTED=1
    fi
    HOOK_TMP=$(make_temp_file "${hook_path}.domain-vpn-ui.XXXXXX") || return 1
    if [ "$HOOK_EXISTED" = 1 ]; then
        cp -p "$hook_path" "$HOOK_TMP" || return 1
    else
        printf '%s\n' '#!/bin/sh' > "$HOOK_TMP" || return 1
        chmod 700 "$HOOK_TMP" || return 1
    fi
    if [ "$hook_kind" = event ]; then
        printf '%s\n%s\n    %s event &\n%s\n%s\n' \
            "$MARKER_BEGIN" 'if [ "$1" = start ] && [ "$2" = domainvpnui ]; then' \
            "$SELF" 'fi' "$MARKER_END" >> "$HOOK_TMP" || return 1
    else
        printf '%s\n%s start &\n%s\n' "$MARKER_BEGIN" "$SELF" "$MARKER_END" >> "$HOOK_TMP" || return 1
    fi
    /bin/sh -n "$HOOK_TMP"
}

prepare_hook_remove() {
    hook_path=$1
    hook_kind=$2
    safe_hook "$hook_path" || return 1
    [ -e "$hook_path" ] || return 1
    HOOK_BEFORE=$(file_hash "$hook_path") || return 1
    HOOK_BACKUP=$(make_temp_file "${hook_path}.domain-vpn-ui.backup.XXXXXX") || return 1
    cp -p "$hook_path" "$HOOK_BACKUP" || return 1
    HOOK_TMP=$(make_temp_file "${hook_path}.domain-vpn-ui.XXXXXX") || return 1
    cp -p "$hook_path" "$HOOK_TMP" || return 1
    event_if='if [ "$1" = start ] && [ "$2" = domainvpnui ]; then'
    awk -v begin="$MARKER_BEGIN" -v end="$MARKER_END" -v kind="$hook_kind" \
        -v self="$SELF" -v event_if="$event_if" '
        $0 == begin {
            if (inside || found) exit 2
            inside = 1
            found = 1
            next
        }
        $0 == end {
            if (!inside) exit 2
            inside = 0
            if (kind == "event") {
                if (count != 3 || block[1] != event_if || block[2] != "    " self " event &" || block[3] != "fi") exit 2
            } else if (count != 1 || block[1] != self " start &") exit 2
            next
        }
        inside { block[++count] = $0; next }
        index($0, "domain-vpn-ui") || index($0, "domainvpnui") { exit 2 }
        { print }
        END { if (inside || !found) exit 2 }
    ' "$hook_path" > "$HOOK_TMP" || return 1
    /bin/sh -n "$HOOK_TMP"
}

commit_prepared() {
    commit_target=$1
    commit_tmp=$2
    commit_before=$3
    if [ "$commit_before" = absent ]; then
        [ ! -e "$commit_target" ] && [ ! -L "$commit_target" ] || return 1
    else
        [ -f "$commit_target" ] && [ ! -L "$commit_target" ] || return 1
        [ "$(file_hash "$commit_target")" = "$commit_before" ] || return 1
    fi
    mv -f "$commit_tmp" "$commit_target" || return 1
    discard_temp_file "$commit_tmp" || return 1
    COMMITTED_HASH=$(file_hash "$commit_target") || return 1
}

restore_prepared() {
    restore_target=$1
    restore_existed=$2
    restore_backup=$3
    restore_expected=$4
    [ -f "$restore_target" ] && [ ! -L "$restore_target" ] || return 1
    [ "$(file_hash "$restore_target")" = "$restore_expected" ] || return 1
    if [ "$restore_existed" = 1 ]; then
        mv -f "$restore_backup" "$restore_target" || return 1
        discard_temp_file "$restore_backup" || return 1
    else
        rm -f "$restore_target"
    fi
}

prepare_settings_remove() {
    SETTINGS_TMP=
    SETTINGS_BACKUP=
    SETTINGS_BEFORE=
    [ -e "$SETTINGS_FILE" ] || return 0
    [ -f "$SETTINGS_FILE" ] && [ ! -L "$SETTINGS_FILE" ] && [ -r "$SETTINGS_FILE" ] && [ -w "$SETTINGS_FILE" ] || return 1
    grep -q '^domainvpnui_' "$SETTINGS_FILE" || return 0
    SETTINGS_BEFORE=$(file_hash "$SETTINGS_FILE") || return 1
    settings_dir=${SETTINGS_FILE%/*}
    SETTINGS_BACKUP=$(make_temp_file "$settings_dir/custom_settings.domain-vpn-ui.backup.XXXXXX") || return 1
    cp -p "$SETTINGS_FILE" "$SETTINGS_BACKUP" || return 1
    SETTINGS_TMP=$(make_temp_file "$settings_dir/custom_settings.domain-vpn-ui.XXXXXX") || return 1
    cp -p "$SETTINGS_FILE" "$SETTINGS_TMP" || return 1
    awk '!/^domainvpnui_/' "$SETTINGS_FILE" > "$SETTINGS_TMP"
}

rollback_installer() {
    rollback_ok=1
    if [ "$START_COMMITTED" = 1 ]; then
        restore_prepared "$SERVICES_START" "$START_EXISTED" "$START_BACKUP" "$START_INSTALLED_HASH" || rollback_ok=0
        [ "$rollback_ok" = 0 ] || START_BACKUP=
    fi
    if [ "$EVENT_COMMITTED" = 1 ]; then
        restore_prepared "$SERVICE_EVENT" "$EVENT_EXISTED" "$EVENT_BACKUP" "$EVENT_INSTALLED_HASH" || rollback_ok=0
        [ "$rollback_ok" = 0 ] || EVENT_BACKUP=
    fi
    if validate_installed; then
        if [ -n "$PAGE" ]; then
            stop_ui >/dev/null 2>&1 || rollback_ok=0
        fi
        [ "$rollback_ok" = 0 ] || remove_prefix || rollback_ok=0
    fi
    [ "$rollback_ok" = 1 ]
}

install_native() {
    [ "${1:-}" = --confirm ] || {
        say 'Usage: native.sh install --confirm' >&2
        return 2
    }
    is_root || fail 'root privileges are required' || return 1
    SCRIPT_DIR=$(CDPATH= cd "$(dirname "$0")" && pwd) || return 1
    for source_file in native.sh native-probe.sh native/domain-vpn-ui.asp www/cgi-bin/domain-vpn.cgi; do
        [ -f "$SCRIPT_DIR/$source_file" ] && [ ! -L "$SCRIPT_DIR/$source_file" ] ||
            { fail "bundle file is missing or unsafe: $source_file"; return 1; }
    done
    /bin/sh -n "$SCRIPT_DIR/native.sh" || return 1
    /bin/sh -n "$SCRIPT_DIR/www/cgi-bin/domain-vpn.cgi" || return 1
    "$SCRIPT_DIR/www/cgi-bin/domain-vpn.cgi" --native-self-check >/dev/null 2>&1 || {
        fail 'native backend self-check failed'
        return 1
    }
    /bin/sh "$SCRIPT_DIR/native-probe.sh" || return 1
    [ ! -e "$PREFIX" ] && [ ! -L "$PREFIX" ] || {
        fail "$PREFIX already exists; uninstall it before reinstalling"
        return 1
    }
    if [ -e /jffs/addons ] || [ -L /jffs/addons ]; then
        [ -d /jffs/addons ] && [ ! -L /jffs/addons ] && [ -w /jffs/addons ] || return 1
    else
        mkdir /jffs/addons || return 1
        ADDONS_CREATED=1
        chmod 755 /jffs/addons || return 1
    fi
    mkdir -p /jffs/scripts || return 1
    [ -d /jffs/scripts ] && [ ! -L /jffs/scripts ] && [ -w /jffs/scripts ] || return 1

    prepare_hook_add "$SERVICE_EVENT" event || { fail 'service-event is unsafe or already contains this add-on'; return 1; }
    EVENT_TMP=$HOOK_TMP; EVENT_BACKUP=$HOOK_BACKUP; EVENT_BEFORE=$HOOK_BEFORE; EVENT_EXISTED=$HOOK_EXISTED
    HOOK_TMP=; HOOK_BACKUP=
    prepare_hook_add "$SERVICES_START" start || { fail 'services-start is unsafe or already contains this add-on'; return 1; }
    START_TMP=$HOOK_TMP; START_BACKUP=$HOOK_BACKUP; START_BEFORE=$HOOK_BEFORE; START_EXISTED=$HOOK_EXISTED
    HOOK_TMP=; HOOK_BACKUP=

    STAGE=$(make_temp_dir /jffs/addons/domain-vpn-ui.install.XXXXXX) || return 1
    cp "$SCRIPT_DIR/native.sh" "$STAGE/native.sh" || return 1
    cp "$SCRIPT_DIR/www/cgi-bin/domain-vpn.cgi" "$STAGE/backend.sh" || return 1
    cp "$SCRIPT_DIR/native/domain-vpn-ui.asp" "$STAGE/domain-vpn-ui.asp" || return 1
    chmod 700 "$STAGE/native.sh" "$STAGE/backend.sh" || return 1
    chmod 644 "$STAGE/domain-vpn-ui.asp" || return 1
    mv "$STAGE" "$PREFIX" || return 1
    STAGE=

    if ! start_ui; then
        fail 'runtime page registration failed; rolling back'
        rollback_installer || fail 'automatic rollback was incomplete'
        return 1
    fi

    if ! commit_prepared "$SERVICE_EVENT" "$EVENT_TMP" "$EVENT_BEFORE"; then
        fail 'service-event changed during installation; rolling back'
        rollback_installer || fail 'automatic rollback was incomplete'
        return 1
    fi
    EVENT_TMP=
    EVENT_INSTALLED_HASH=$COMMITTED_HASH
    EVENT_COMMITTED=1

    if ! commit_prepared "$SERVICES_START" "$START_TMP" "$START_BEFORE"; then
        fail 'services-start changed during installation; rolling back'
        rollback_installer || fail 'automatic rollback was incomplete'
        return 1
    fi
    START_TMP=
    START_INSTALLED_HASH=$COMMITTED_HASH
    START_COMMITTED=1

    discard_temp_file "$EVENT_BACKUP" || :
    discard_temp_file "$START_BACKUP" || :
    EVENT_BACKUP=; START_BACKUP=
    ADDONS_CREATED=0
    say 'Installed and verified the native authenticated Domain VPN UI.'
    say 'Open the router administration UI, then select VPN > Domain VPN.'
    say 'The policy content, routing script, generated rules, and cron configuration were not modified.'
}

rollback_uninstaller() {
    rollback_ok=1
    if [ "$SETTINGS_COMMITTED" = 1 ]; then
        restore_prepared "$SETTINGS_FILE" 1 "$SETTINGS_BACKUP" "$SETTINGS_INSTALLED_HASH" || rollback_ok=0
        [ "$rollback_ok" = 0 ] || SETTINGS_BACKUP=
    fi
    if [ "$START_COMMITTED" = 1 ]; then
        restore_prepared "$SERVICES_START" 1 "$START_BACKUP" "$START_INSTALLED_HASH" || rollback_ok=0
        [ "$rollback_ok" = 0 ] || START_BACKUP=
    fi
    if [ "$EVENT_COMMITTED" = 1 ]; then
        restore_prepared "$SERVICE_EVENT" 1 "$EVENT_BACKUP" "$EVENT_INSTALLED_HASH" || rollback_ok=0
        [ "$rollback_ok" = 0 ] || EVENT_BACKUP=
    fi
    if [ "$rollback_ok" = 1 ] && validate_installed; then
        start_ui >/dev/null 2>&1 || rollback_ok=0
    fi
    [ "$rollback_ok" = 1 ]
}

uninstall_native() {
    [ "${1:-}" = --confirm ] || {
        say 'Usage: native.sh uninstall --confirm' >&2
        return 2
    }
    is_root || fail 'root privileges are required' || return 1
    validate_prefix_contents || { fail 'installed add-on files are missing, unsafe, or ambiguous'; return 1; }
    read_page_slot || { fail 'installed page slot is missing or invalid'; return 1; }
    PAGE=$PREFERRED_PAGE

    prepare_hook_remove "$SERVICE_EVENT" event || { fail 'service-event marker block is missing or malformed'; return 1; }
    EVENT_TMP=$HOOK_TMP; EVENT_BACKUP=$HOOK_BACKUP; EVENT_BEFORE=$HOOK_BEFORE
    EVENT_EXISTED=1; HOOK_TMP=; HOOK_BACKUP=
    prepare_hook_remove "$SERVICES_START" start || { fail 'services-start marker block is missing or malformed'; return 1; }
    START_TMP=$HOOK_TMP; START_BACKUP=$HOOK_BACKUP; START_BEFORE=$HOOK_BEFORE
    START_EXISTED=1; HOOK_TMP=; HOOK_BACKUP=
    prepare_settings_remove || { fail 'custom settings are unsafe'; return 1; }

    if ! commit_prepared "$SERVICE_EVENT" "$EVENT_TMP" "$EVENT_BEFORE"; then
        fail 'service-event changed during uninstall; refusing to replace it'
        return 1
    fi
    EVENT_TMP=
    EVENT_INSTALLED_HASH=$COMMITTED_HASH
    EVENT_COMMITTED=1

    if ! commit_prepared "$SERVICES_START" "$START_TMP" "$START_BEFORE"; then
        fail 'services-start changed during uninstall; rolling back'
        rollback_uninstaller || fail 'automatic rollback was incomplete'
        return 1
    fi
    START_TMP=
    START_INSTALLED_HASH=$COMMITTED_HASH
    START_COMMITTED=1

    if [ -n "$SETTINGS_TMP" ]; then
        if ! commit_prepared "$SETTINGS_FILE" "$SETTINGS_TMP" "$SETTINGS_BEFORE"; then
            fail 'custom settings changed during uninstall; rolling back'
            rollback_uninstaller || fail 'automatic rollback was incomplete'
            return 1
        fi
        SETTINGS_TMP=
        SETTINGS_INSTALLED_HASH=$COMMITTED_HASH
        SETTINGS_COMMITTED=1
    fi

    if ! stop_ui; then
        fail 'runtime cleanup failed; rolling back hooks'
        rollback_uninstaller || fail 'automatic rollback was incomplete'
        return 1
    fi
    if ! remove_prefix; then
        fail 'installed directory contains unexpected state; rolling back hooks'
        rollback_uninstaller || fail 'automatic rollback was incomplete'
        return 1
    fi

    discard_temp_file "$EVENT_BACKUP" || :
    discard_temp_file "$START_BACKUP" || :
    discard_temp_file "$SETTINGS_BACKUP" || :
    EVENT_BACKUP=; START_BACKUP=; SETTINGS_BACKUP=
    say 'Uninstalled the native Domain VPN UI.'
    say 'The domain policy, routing script, generated rules, and cron configuration were preserved.'
}

lifecycle_self_check() (
    check_root=$(make_temp_dir "${TMPDIR:-/tmp}/domain-vpn-ui-lifecycle-check.XXXXXX") || exit 1
    trap 'rm -rf "$check_root"' 0 1 2 15
    PREFIX=$check_root/addon
    SELF=$PREFIX/native.sh
    PAGE=user7.asp
    SETTINGS_FILE=$check_root/custom_settings.txt
    mkdir "$PREFIX" || exit 1

    cat > "$check_root/menu.js" <<'EOF'
var menuList = [
    {
        menuName: "VPN",
        index: "menu_VPN",
        tab: [
            {url: "Advanced_VPNServer_Content.asp", tabName: "Server"},
            {url: "NULL", tabName: "__INHERIT__"}
        ]
    }
];
EOF
    menu_transform add "$check_root/menu.js" "$check_root/menu-added.js" || exit 1
    [ "$(grep -Fxc '            {url: "user7.asp", tabName: "Domain VPN"},' "$check_root/menu-added.js")" -eq 1 ] || {
        fail 'lifecycle self-check failed to add one VPN menu tab'
        exit 1
    }
    menu_transform add "$check_root/menu-added.js" "$check_root/menu-idempotent.js" || exit 1
    [ "$(file_hash "$check_root/menu-added.js")" = "$(file_hash "$check_root/menu-idempotent.js")" ] || {
        fail 'lifecycle self-check found a non-idempotent menu update'
        exit 1
    }
    menu_transform remove "$check_root/menu-added.js" "$check_root/menu-removed.js" || exit 1
    [ "$(file_hash "$check_root/menu.js")" = "$(file_hash "$check_root/menu-removed.js")" ] || {
        fail 'lifecycle self-check failed to remove only its menu tab'
        exit 1
    }

    printf '#!/bin/sh\nprintf "existing event hook\\n"\n' > "$check_root/service-event" || exit 1
    chmod 755 "$check_root/service-event" || exit 1
    cp -p "$check_root/service-event" "$check_root/service-event.expected" || exit 1
    prepare_hook_add "$check_root/service-event" event || exit 1
    mv -f "$HOOK_TMP" "$check_root/service-event" || exit 1
    discard_temp_file "$HOOK_TMP" || exit 1
    HOOK_TMP=
    discard_temp_file "$HOOK_BACKUP" || exit 1
    HOOK_BACKUP=
    prepare_hook_remove "$check_root/service-event" event || exit 1
    mv -f "$HOOK_TMP" "$check_root/service-event" || exit 1
    discard_temp_file "$HOOK_TMP" || exit 1
    HOOK_TMP=
    discard_temp_file "$HOOK_BACKUP" || exit 1
    HOOK_BACKUP=
    [ "$(file_hash "$check_root/service-event")" = "$(file_hash "$check_root/service-event.expected")" ] || {
        fail 'lifecycle self-check did not preserve the existing hook'
        exit 1
    }
    [ -x "$check_root/service-event" ] || {
        fail 'lifecycle self-check did not preserve hook executability'
        exit 1
    }

    cat > "$SETTINGS_FILE" <<'EOF'
other_addon enabled
domainvpnui_future owned
other_value preserved
EOF
    prepare_settings_remove || exit 1
    [ "$(cat "$SETTINGS_TMP")" = 'other_addon enabled
other_value preserved' ] || {
        fail 'lifecycle self-check did not isolate custom-settings cleanup'
        exit 1
    }

    valid_page user1.asp && valid_page user20.asp && ! valid_page user0.asp && ! valid_page user21.asp || {
        fail 'lifecycle self-check page-slot validation failed'
        exit 1
    }

    WEB_ROOT=$check_root/web
    PAGE_SOURCE=$check_root/source.asp
    mkdir "$WEB_ROOT" || exit 1
    printf '%s\n' 'owned page' > "$PAGE_SOURCE" || exit 1
    cp "$PAGE_SOURCE" "$WEB_ROOT/user3.asp" || exit 1
    PREFERRED_PAGE=
    PAGE=
    choose_page && [ "$PAGE" = user1.asp ] || {
        fail 'lifecycle self-check adopted an unowned matching page'
        exit 1
    }
    PREFERRED_PAGE=user3.asp
    PAGE=
    choose_page && [ "$PAGE" = user3.asp ] || {
        fail 'lifecycle self-check did not reclaim the persisted page'
        exit 1
    }
    say 'lifecycle self-check: ok'
)

case ${1:-} in
    install) shift; install_native "$@" ;;
    uninstall) shift; uninstall_native "$@" ;;
    self-check) [ "$#" -eq 1 ] || exit 2; lifecycle_self_check ;;
    start) [ "$#" -eq 1 ] || exit 2; is_root && start_ui ;;
    stop) [ "$#" -eq 1 ] || exit 2; is_root && stop_ui ;;
    event)
        [ "$#" -eq 1 ] || exit 2
        is_root && validate_installed || exit 1
        exec "$BACKEND" --native-event
        ;;
    *)
        say 'Usage: native.sh {install --confirm|uninstall --confirm|self-check|start|stop}' >&2
        exit 2
        ;;
esac
