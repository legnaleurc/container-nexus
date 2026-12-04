#!/bin/sh
# Container entrypoint: report certificate status and start the acme.sh daemon.
# The daemon renews every certificate in /acme.sh and runs each one's deploy hook.

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/utils.sh"

log "info" "========================================="
log "info" "acme.sh Container Startup"
log "info" "========================================="

# These select the DSM certificate per domain. Set globally they would override
# every domain's saved value and deploy all certificates onto one DSM entry.
for _var in SYNO_CERTIFICATE SYNO_CREATE; do
    eval _value=\$$_var
    if [ -n "$_value" ]; then
        log "error" "$_var must not be set in the container environment"
        log "error" "Remove it from .env/compose.yaml; it is set per domain by deploy-domain.sh"
        exit 1
    fi
done

if [ -z "$CF_Token" ]; then
    log "warn" "CF_TOKEN is not set; add-domain.sh will not work"
fi
if [ -z "$SYNO_USERNAME" ] || [ -z "$SYNO_PASSWORD" ]; then
    log "warn" "SYNO_USERNAME/SYNO_PASSWORD are not set; new deploys will not work"
fi

CERT_LIST=$(list_cert_confs)

if [ -z "$CERT_LIST" ]; then
    log "info" "No certificates yet. Add one with:"
    log "info" "  docker exec acme /scripts/add-domain.sh <description> <domain> [<domain>...]"
else
    log "info" "Certificates:"
    printf '%s\n' "$CERT_LIST" | while read -r _domain _conf; do
        _dir=$(dirname "$_conf")
        _expiry=$(get_cert_expiry "$_dir/$_domain.cer" || true)
        _hook=$(read_conf_value "$_conf" Le_DeployHook)
        _desc=$(read_conf_value "$_conf" SAVED_SYNO_CERTIFICATE)

        log "info" "  $(basename "$_dir"): expires ${_expiry:-unknown}, deploy hook ${_hook:-none}${_desc:+ -> '$_desc'}"

        if has_legacy_renew_hook "$_conf"; then
            log "warn" "    Uses the removed $LEGACY_HOOK_SCRIPT hook; renewals will not reach DSM."
            log "warn" "    Migrate: docker exec acme /scripts/deploy-domain.sh $_domain '<DSM description>'"
        elif [ -z "$_hook" ]; then
            log "warn" "    No deploy hook; renewals will not reach DSM."
            log "warn" "    Deploy:  docker exec acme /scripts/deploy-domain.sh --create $_domain '<DSM description>'"
        fi
    done
fi

log "info" "Starting acme.sh daemon (renewal checks several times a day)..."
exec /entry.sh daemon
