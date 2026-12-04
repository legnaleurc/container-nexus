#!/bin/sh
# Shared utility functions for acme.sh automation scripts

# Color codes for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Name of the legacy file-copy hook registered by older versions of this setup
LEGACY_HOOK_SCRIPT="deploy-to-synology.sh"

# acme.sh prefix/suffix for base64-encoded values in domain conf files
B64_START="__ACME_BASE64__START_"
B64_END="__ACME_BASE64__END_"

# Get current log level from environment or default to INFO
get_log_level() {
    case "${SCRIPT_LOG_LEVEL:-info}" in
        debug) echo 0 ;;
        info)  echo 1 ;;
        warn)  echo 2 ;;
        error) echo 3 ;;
        *)     echo 1 ;;
    esac
}

CURRENT_LOG_LEVEL=$(get_log_level)

# log() - Structured logging with timestamps
# Usage: log "info" "message"
log() {
    _log_level=$1
    shift
    _log_message="$*"
    _log_timestamp=$(date '+%Y-%m-%d %H:%M:%S')
    _log_file="${LOG_FILE:-/logs/acme.log}"

    case "$_log_level" in
        debug) _log_level_num=0; _log_color=$BLUE ;;
        info)  _log_level_num=1; _log_color=$GREEN ;;
        warn)  _log_level_num=2; _log_color=$YELLOW ;;
        error) _log_level_num=3; _log_color=$RED ;;
        *)     _log_level_num=1; _log_color=$NC ;;
    esac

    case "$CURRENT_LOG_LEVEL" in
        ''|*[!0-9]*) CURRENT_LOG_LEVEL=1 ;;
    esac

    if [ "$_log_level_num" -ge "$CURRENT_LOG_LEVEL" ]; then
        _log_level_upper=$(echo "$_log_level" | tr '[:lower:]' '[:upper:]')
        _log_msg="[$_log_timestamp] [$_log_level_upper] $_log_message"
        printf "%b\n" "${_log_color}${_log_msg}${NC}"
        echo "$_log_msg" >> "$_log_file"
    fi
}

# validate_env() - Check required environment variables
# Usage: validate_env VAR1 VAR2 VAR3
validate_env() {
    _missing=""

    for _var in "$@"; do
        eval _value=\$$_var
        if [ -z "$_value" ]; then
            _missing="${_missing:+$_missing }$_var"
        fi
    done

    if [ -n "$_missing" ]; then
        log "error" "Missing required environment variables: $_missing"
        return 1
    fi

    return 0
}

# cert_home() - acme.sh data directory holding one folder per certificate
cert_home() {
    printf '%s' "${LE_CONFIG_HOME:-/acme.sh}"
}

# validate_domain() - Reject names that could escape the certificate directory
# Usage: validate_domain example.com || exit 1
validate_domain() {
    case "$1" in
        ''|*/*|.*|*..*|-*)
            log "error" "Invalid domain: '$1'"
            return 1
            ;;
    esac
    return 0
}

# resolve_cert() - Locate the acme.sh certificate folder for a domain
# Usage: resolve_cert <domain> [rsa|ecc]
# Sets: CERT_DIR, CERT_CONF, KEY_FLAG ("" or "--ecc"), KEY_TYPE (RSA or ECC)
resolve_cert() {
    _rc_domain=$1
    _rc_pref=$2
    _rc_rsa="$(cert_home)/$_rc_domain"
    _rc_ecc="$(cert_home)/${_rc_domain}_ecc"

    CERT_DIR=""
    CERT_CONF=""
    KEY_FLAG=""
    KEY_TYPE=""

    case "$_rc_pref" in
        rsa)
            [ -d "$_rc_rsa" ] && CERT_DIR=$_rc_rsa
            ;;
        ecc)
            [ -d "$_rc_ecc" ] && CERT_DIR=$_rc_ecc
            ;;
        *)
            if [ -d "$_rc_rsa" ] && [ -d "$_rc_ecc" ]; then
                log "error" "Both RSA and ECC certificates exist for $_rc_domain"
                log "error" "Pass --rsa or --ecc to choose one"
                return 1
            elif [ -d "$_rc_rsa" ]; then
                CERT_DIR=$_rc_rsa
            elif [ -d "$_rc_ecc" ]; then
                CERT_DIR=$_rc_ecc
            fi
            ;;
    esac

    if [ -z "$CERT_DIR" ]; then
        log "error" "No ${_rc_pref:+$_rc_pref }certificate found for $_rc_domain in $(cert_home)"
        return 1
    fi

    if [ "$CERT_DIR" = "$_rc_ecc" ]; then
        KEY_FLAG="--ecc"
        KEY_TYPE="ECC"
    else
        KEY_TYPE="RSA"
    fi
    CERT_CONF="$CERT_DIR/$_rc_domain.conf"
    return 0
}

# read_conf_value() - Read a key from an acme.sh conf file, decoding base64 values
# Usage: value=$(read_conf_value /path/to/domain.conf Le_DeployHook)
read_conf_value() {
    _rv_conf=$1
    _rv_key=$2

    [ -f "$_rv_conf" ] || return 0

    _rv_value=$(grep "^${_rv_key}=" "$_rv_conf" | tail -n 1)
    _rv_value=${_rv_value#*=}
    _rv_value=$(printf '%s' "$_rv_value" | sed "s/^'//; s/'\$//")

    case "$_rv_value" in
        "$B64_START"*"$B64_END")
            _rv_value=${_rv_value#"$B64_START"}
            _rv_value=${_rv_value%"$B64_END"}
            _rv_value=$(printf '%s\n' "$_rv_value" | openssl base64 -d -A 2>/dev/null)
            ;;
    esac

    printf '%s' "$_rv_value"
}

# has_legacy_renew_hook() - True if the conf still runs the old file-copy hook
# Usage: if has_legacy_renew_hook /path/to/domain.conf; then ...
has_legacy_renew_hook() {
    case "$(read_conf_value "$1" Le_RenewHook)" in
        *"$LEGACY_HOOK_SCRIPT"*) return 0 ;;
    esac
    return 1
}

# remove_legacy_renew_hook() - Drop the old file-copy renew hook from a conf file
# Only removes Le_RenewHook when it points at the legacy script.
remove_legacy_renew_hook() {
    _rl_conf=$1

    has_legacy_renew_hook "$_rl_conf" || return 0

    sed '/^Le_RenewHook=/d' "$_rl_conf" > "$_rl_conf.tmp" &&
        cat "$_rl_conf.tmp" > "$_rl_conf" &&
        rm -f "$_rl_conf.tmp"
}

# clear_saved_create() - Drop saved "create if missing" settings from a conf file
# The synology_dsm hook reads SAVED_SYNO_CREATE and migrates legacy SYNO_Create
# keys. Clearing them keeps creation limited to runs that export SYNO_CREATE.
clear_saved_create() {
    _cc_conf=$1

    [ -f "$_cc_conf" ] || return 0
    grep -q -e '^SAVED_SYNO_CREATE=' -e '^SAVED_SYNO_Create=' -e '^SYNO_Create=' "$_cc_conf" || return 0

    sed -e '/^SAVED_SYNO_CREATE=/d' -e '/^SAVED_SYNO_Create=/d' -e '/^SYNO_Create=/d' \
        "$_cc_conf" > "$_cc_conf.tmp" &&
        cat "$_cc_conf.tmp" > "$_cc_conf" &&
        rm -f "$_cc_conf.tmp"
}

# find_description_owner() - Print the domain whose saved DSM description matches
# Usage: owner=$(find_description_owner "<description>" [<conf to skip>])
find_description_owner() {
    _fd_desc=$1
    _fd_skip=$2

    list_cert_confs | while read -r _fd_domain _fd_conf; do
        [ "$_fd_conf" = "$_fd_skip" ] && continue
        if [ "$(read_conf_value "$_fd_conf" SAVED_SYNO_CERTIFICATE)" = "$_fd_desc" ]; then
            printf '%s\n' "$(basename "$(dirname "$_fd_conf")")"
            break
        fi
    done
}

# list_cert_confs() - Print "<domain> <conf path>" for every active certificate
list_cert_confs() {
    for _lc_dir in "$(cert_home)"/*/; do
        [ -d "$_lc_dir" ] || continue
        _lc_name=$(basename "$_lc_dir")
        _lc_domain=${_lc_name%_ecc}
        _lc_conf="$_lc_dir$_lc_domain.conf"
        [ -f "$_lc_conf" ] || continue
        printf '%s %s\n' "$_lc_domain" "$_lc_conf"
    done
}

# get_cert_expiry() - Parse certificate expiration date
# Usage: expiry=$(get_cert_expiry /path/to/cert.pem)
get_cert_expiry() {
    [ -f "$1" ] || return 1
    openssl x509 -in "$1" -noout -enddate 2>/dev/null | cut -d= -f2
}
