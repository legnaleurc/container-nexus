#!/bin/sh
# Stop renewing a certificate and delete its acme.sh files.
# The certificate in DSM is left for you to remove after reassigning services.
#
# Usage: remove-domain.sh [--revoke] [--yes] [--rsa|--ecc] <domain>

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/utils.sh"

usage() {
    cat <<EOF
Usage: $0 [--revoke] [--yes] [--rsa|--ecc] <domain>

  <domain>      Primary domain of the certificate (see: acme.sh --list)
  --revoke      Revoke the certificate with the CA before removing it
  --yes         Do not ask for confirmation
  --rsa, --ecc  Choose the key type when both exist for the domain
EOF
}

REVOKE=""
ASSUME_YES=""
KEY_PREF=""

while [ $# -gt 0 ]; do
    case "$1" in
        --revoke) REVOKE=1 ;;
        --yes) ASSUME_YES=1 ;;
        --rsa) KEY_PREF=rsa ;;
        --ecc) KEY_PREF=ecc ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        -*) log "error" "Unknown option: $1"; usage; exit 1 ;;
        *) break ;;
    esac
    shift
done

if [ $# -ne 1 ]; then
    usage
    exit 1
fi

DOMAIN_NAME=$1
validate_domain "$DOMAIN_NAME"
resolve_cert "$DOMAIN_NAME" "$KEY_PREF"

# Only delete real certificate folders: acme.sh keeps account data in the same
# directory (e.g. ca/), and a symlink could point anywhere.
if [ -L "${CERT_DIR%/}" ]; then
    log "error" "$CERT_DIR is a symlink; refusing to delete it"
    exit 1
fi
if [ -f "$CERT_CONF" ]; then
    INFO_CONF=$CERT_CONF
elif [ -f "$CERT_CONF.removed" ]; then
    INFO_CONF="$CERT_CONF.removed"
else
    log "error" "$CERT_DIR has no $DOMAIN_NAME.conf; it is not an acme.sh certificate folder"
    exit 1
fi

LOG_PATH="${LOG_FILE:-/logs/acme.log}"
DESCRIPTION=$(read_conf_value "$INFO_CONF" SAVED_SYNO_CERTIFICATE)

log "info" "Certificate:     $DOMAIN_NAME ($KEY_TYPE)"
log "info" "Folder to delete: $CERT_DIR"
log "info" "DSM description: ${DESCRIPTION:-unknown}"
log "info" "Revoke with CA:  $([ -n "$REVOKE" ] && echo yes || echo no)"

if [ -z "$ASSUME_YES" ]; then
    if [ ! -t 0 ]; then
        log "error" "Not running in a terminal; use 'docker exec -it' or pass --yes"
        exit 1
    fi
    printf "Remove this certificate? (y/N): "
    read -r REPLY
    case "$REPLY" in
        [Yy]|[Yy][Ee][Ss]) ;;
        *) log "info" "Cancelled"; exit 0 ;;
    esac
fi

if [ -n "$REVOKE" ]; then
    # shellcheck disable=SC2086 # KEY_FLAG is empty or a single flag
    if ! acme.sh --revoke -d "$DOMAIN_NAME" $KEY_FLAG --log "$LOG_PATH"; then
        log "error" "✗ Revocation failed; nothing was removed"
        exit 1
    fi
    log "info" "✓ Certificate revoked"
fi

if [ -f "$CERT_CONF" ]; then
    # shellcheck disable=SC2086 # KEY_FLAG is empty or a single flag
    acme.sh --remove -d "$DOMAIN_NAME" $KEY_FLAG --log "$LOG_PATH"
    log "info" "✓ Removed from renewal"
fi

rm -rf "$CERT_DIR"
log "info" "✓ Deleted $CERT_DIR"

log "info" "Remaining manual step in DSM (Control Panel > Security > Certificate):"
log "info" "  move any services using '${DESCRIPTION:-this certificate}' to another certificate, then delete it."
