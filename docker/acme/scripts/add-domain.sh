#!/bin/sh
# Issue a certificate with Cloudflare DNS-01 and deploy it to Synology DSM.
# After this, the acme.sh daemon renews and redeploys it automatically.
#
# Usage: add-domain.sh <description> <domain> [<domain>...]

set -e

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
. "$SCRIPT_DIR/utils.sh"

usage() {
    cat <<EOF
Usage: $0 <description> <domain> [<domain>...]

  <description>  Description for the certificate in DSM; must be unique
  <domain>       Domains for the certificate. The first is the primary name
                 used by deploy-domain.sh and remove-domain.sh.

Example:
  $0 example.org example.org '*.example.org'
EOF
}

case "$1" in
    -h|--help) usage; exit 0 ;;
esac

if [ $# -lt 2 ]; then
    usage
    exit 1
fi

DESCRIPTION=$1
shift
PRIMARY=$1

validate_env CF_Token

for _d in "$@"; do
    validate_domain "$_d"
done

if [ -d "$(cert_home)/$PRIMARY" ] || [ -d "$(cert_home)/${PRIMARY}_ecc" ]; then
    log "error" "A certificate for $PRIMARY already exists in $(cert_home)"
    log "error" "To deploy it again:  /scripts/deploy-domain.sh $PRIMARY '<description>'"
    log "error" "To start over:       /scripts/remove-domain.sh $PRIMARY"
    exit 1
fi

# Check the description before issuing, so a bad one does not leave an
# issued but undeployed certificate behind.
case "$DESCRIPTION" in
    ''|*\\*)
        log "error" "Description must be non-empty and must not contain a backslash"
        exit 1
        ;;
esac
OWNER=$(find_description_owner "$DESCRIPTION")
if [ -n "$OWNER" ]; then
    log "error" "DSM description '$DESCRIPTION' is already used by $OWNER"
    exit 1
fi
log "warn" "If a DSM certificate not managed here already has the description"
log "warn" "'$DESCRIPTION', it will be replaced. Check Control Panel > Security > Certificate."

LOG_PATH="${LOG_FILE:-/logs/acme.log}"

log "info" "Issuing certificate for: $*"
log "info" "This may take a few minutes while DNS propagates..."

# Build "-d <domain>" pairs without eval: rotate each domain to the end of "$@"
for _d in "$@"; do
    set -- "$@" -d "$_d"
    shift
done

if ! acme.sh --issue --server "${CA_SERVER:-letsencrypt}" --dns dns_cf "$@" \
    --keylength "${CERT_KEY_LENGTH:-2048}" --log "$LOG_PATH"; then
    log "error" "✗ Certificate issuance failed; check $LOG_PATH"
    exit 1
fi
log "info" "✓ Certificate issued for $PRIMARY"

if ! sh "$SCRIPT_DIR/deploy-domain.sh" --create "$PRIMARY" "$DESCRIPTION"; then
    log "error" "The certificate was issued but not deployed. Fix the problem, then run:"
    log "error" "  /scripts/deploy-domain.sh --create $PRIMARY '$DESCRIPTION'"
    exit 1
fi

log "info" "Done. In DSM, assign '$DESCRIPTION' to services under"
log "info" "Control Panel > Security > Certificate > Settings."
