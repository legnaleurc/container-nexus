#!/bin/sh
# Deploy an issued certificate to Synology DSM with acme.sh's synology_dsm hook.
#
# The hook is saved in the certificate's acme.sh conf, so every later renewal
# deploys again automatically. Also migrates certificates from the legacy
# file-copy hook (deploy-to-synology.sh).
#
# Usage: deploy-domain.sh [--create] [--rsa|--ecc] [--dry-run] <domain> <description>

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/utils.sh"

usage() {
    cat <<EOF
Usage: $0 [--create] [--rsa|--ecc] [--dry-run] <domain> <description>

  <domain>       Primary domain of the acme.sh certificate (first -d when issued)
  <description>  Description of the certificate in DSM
                 (Control Panel > Security > Certificate)

  --create       Create the DSM certificate if no certificate has this description.
                 Without it, the deploy fails unless the description already exists.
  --rsa, --ecc   Choose the key type when both exist for the domain
  --dry-run      Show what would happen without contacting DSM or changing files
EOF
}

CREATE=""
KEY_PREF=""
DRY_RUN=""

while [ $# -gt 0 ]; do
    case "$1" in
        --create) CREATE=1 ;;
        --rsa) KEY_PREF=rsa ;;
        --ecc) KEY_PREF=ecc ;;
        --dry-run) DRY_RUN=1 ;;
        -h|--help) usage; exit 0 ;;
        --) shift; break ;;
        -*) log "error" "Unknown option: $1"; usage; exit 1 ;;
        *) break ;;
    esac
    shift
done

if [ $# -ne 2 ]; then
    usage
    exit 1
fi

DOMAIN_NAME=$1
DESCRIPTION=$2

validate_domain "$DOMAIN_NAME"

if [ -z "$DESCRIPTION" ]; then
    log "error" "Description must not be empty"
    exit 1
fi

case "$DESCRIPTION" in
    *\\*)
        log "error" "Description must not contain a backslash"
        exit 1
        ;;
esac

resolve_cert "$DOMAIN_NAME" "$KEY_PREF"

LOG_PATH="${LOG_FILE:-/logs/acme.log}"
CURRENT_HOOK=$(read_conf_value "$CERT_CONF" Le_DeployHook)
CURRENT_DESC=$(read_conf_value "$CERT_CONF" SAVED_SYNO_CERTIFICATE)

log "info" "Certificate:        $DOMAIN_NAME ($KEY_TYPE)"
log "info" "acme.sh folder:     $CERT_DIR"
log "info" "DSM description:    $DESCRIPTION"
log "info" "Create if missing:  $([ -n "$CREATE" ] && echo yes || echo no)"
log "info" "DSM endpoint:       ${SYNO_SCHEME:-http}://${SYNO_HOSTNAME:-localhost}:${SYNO_PORT:-5000}"
log "info" "Current deploy hook: ${CURRENT_HOOK:-none}"
if [ -n "$CURRENT_DESC" ] && [ "$CURRENT_DESC" != "$DESCRIPTION" ]; then
    log "warn" "Previously deployed to DSM description '$CURRENT_DESC'; switching to '$DESCRIPTION'"
fi
if has_legacy_renew_hook "$CERT_CONF"; then
    log "info" "Legacy renew hook:  present (removed after a successful deploy)"
fi

# Two acme.sh certificates on one DSM description would overwrite each other
# on every renewal. DSM certificates not managed here cannot be checked
# locally; see the README.
OWNER=$(find_description_owner "$DESCRIPTION" "$CERT_CONF")
if [ -n "$OWNER" ]; then
    log "error" "DSM description '$DESCRIPTION' is already used by $OWNER"
    log "error" "Choose a unique description"
    exit 1
fi

if [ -z "$SYNO_USERNAME" ] || [ -z "$SYNO_PASSWORD" ]; then
    if [ -n "$(read_conf_value "$CERT_CONF" SAVED_SYNO_USERNAME)" ]; then
        log "warn" "SYNO_USERNAME/SYNO_PASSWORD not set; using values saved for this certificate"
    else
        log "error" "SYNO_USERNAME and SYNO_PASSWORD must be set in .env"
        exit 1
    fi
fi

if [ -n "$DRY_RUN" ]; then
    log "info" "[DRY RUN] Would run: acme.sh --deploy -d $DOMAIN_NAME ${KEY_FLAG:+$KEY_FLAG }--deploy-hook synology_dsm"
    exit 0
fi

clear_saved_create "$CERT_CONF"

# SYNO_CERTIFICATE and SYNO_CREATE are passed only for this run. acme.sh saves
# SYNO_CERTIFICATE in this certificate's conf; SYNO_CREATE is never saved, so
# renewals only replace the existing DSM certificate.
if (
    export SYNO_CERTIFICATE="$DESCRIPTION"
    if [ -n "$CREATE" ]; then
        export SYNO_CREATE=1
    else
        unset SYNO_CREATE
    fi
    # shellcheck disable=SC2086 # KEY_FLAG is empty or a single flag
    acme.sh --deploy -d "$DOMAIN_NAME" $KEY_FLAG --deploy-hook synology_dsm --log "$LOG_PATH"
); then
    log "info" "✓ Deployed $DOMAIN_NAME to DSM certificate '$DESCRIPTION'"
else
    log "error" "✗ Deploy failed; check $LOG_PATH"
    if [ -z "$CREATE" ]; then
        log "error" "If DSM has no certificate described '$DESCRIPTION', fix the description or pass --create"
    fi
    exit 1
fi

if has_legacy_renew_hook "$CERT_CONF"; then
    remove_legacy_renew_hook "$CERT_CONF"
    log "info" "✓ Removed legacy renew hook ($LEGACY_HOOK_SCRIPT)"
fi
