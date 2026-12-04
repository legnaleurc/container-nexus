# Automated Let's Encrypt Certificates for Synology NAS

Issues and renews Let's Encrypt certificates for any number of domains on a Synology NAS (DSM 7), using acme.sh in a container with the Cloudflare DNS-01 challenge. Certificates are deployed through the DSM web API with acme.sh's built-in `synology_dsm` hook, so DSM updates its own certificate store, the services assigned to each certificate, and reloads its web server.

## How It Works

- Each certificate lives in its own folder under `ACME_DATA_PATH` (`<domain>/`, or `<domain>_ecc/` for ECC keys).
- The acme.sh daemon checks every certificate several times a day and renews those within 30 days of expiry, like certbot's timer.
- Each certificate remembers its deploy hook and DSM description. After a renewal, acme.sh uploads it to the matching DSM certificate, keeping its default status and service assignments.
- If a deploy fails after a successful renewal, the daemon retries it on later runs.

## Prerequisites

- Synology NAS running DSM 7 with Container Manager
- Domains managed on Cloudflare, and a Cloudflare API token with `Zone:DNS:Edit` and `Zone:Zone:Read` on every zone you use
- A dedicated DSM account in the `administrators` group for deployments

## Setup

1. Create a DSM account for deployments (Control Panel > User & Group) and add it to `administrators`. If 2FA is enforced, enroll the account and keep the base32 secret for `SYNO_TOTP_SECRET`.

2. Create the configuration:
   ```bash
   cp .env.example .env
   chmod 600 .env
   ```
   Set `CF_TOKEN`, `EMAIL`, `SYNO_USERNAME`, `SYNO_PASSWORD`, and optionally `SYNO_TOTP_SECRET`.

3. Create the host directories configured by `ACME_DATA_PATH` and `LOGS_PATH`. Compose does not create missing bind sources.

4. Start the container:
   ```bash
   docker compose up -d
   docker logs acme
   ```

The container runs on a bridge network and reaches the DSM web API at `http://host.docker.internal:5000`. Compose maps that name to the NAS with `extra_hosts: host-gateway`, which needs Docker 20.10 or newer (check with `docker version`). The traffic never leaves the NAS, but DSM sees it coming from the Docker gateway address rather than `127.0.0.1`:

- If the DSM firewall is enabled with a default deny rule, allow the Docker subnets (often `172.16.0.0/12`) to reach port 5000 (Control Panel > Security > Firewall).
- Repeated failed logins can get the gateway address blocked by Auto Block (Control Panel > Security > Protection). Unblock it there after fixing the credentials.
- If DSM redirects HTTP to HTTPS, set `SYNO_SCHEME=https` and `SYNO_PORT=5001`. Certificate verification for `host.docker.internal` then fails unless you also add `HTTPS_INSECURE=1` to the container environment.

## Managing Domains

### Add a domain

```bash
docker exec acme /scripts/add-domain.sh example.org example.org '*.example.org'
```

The first argument is the certificate's description in DSM. The rest are the certificate's domains; the first domain is its primary name. The script issues the certificate, creates it in DSM, and saves the deploy hook for renewals.

The description selects which DSM certificate gets replaced, so it must be unique. The scripts refuse a description already used by another certificate managed here, but they cannot see certificates you imported into DSM by hand: check Control Panel > Security > Certificate first, because a DSM certificate with the same description would be overwritten.

Then assign the certificate to services in DSM: Control Panel > Security > Certificate > Settings.

To use ECC keys, set `CERT_KEY_LENGTH=ec-256` before adding the domain.

### List domains

```bash
docker exec acme acme.sh --list
```

The container log also lists each certificate with its expiry, deploy hook, and DSM description at startup.

### Deploy again or change the DSM certificate

```bash
docker exec acme /scripts/deploy-domain.sh --dry-run example.org 'example.org'
docker exec acme /scripts/deploy-domain.sh example.org 'example.org'
```

Without `--create`, the deploy only replaces an existing DSM certificate with that description and fails otherwise. Pass `--rsa` or `--ecc` if both key types exist for the domain.

### Remove a domain

```bash
docker exec -it acme /scripts/remove-domain.sh example.org
```

This stops renewal and deletes the certificate's folder, including its private key and saved DSM credentials. Add `--revoke` to revoke it with the CA first. Then, in DSM, move any services still using the certificate to another certificate and delete it. The hook does not delete DSM certificates.

### Force a renewal

```bash
docker exec acme acme.sh --renew -d example.org --force
```

Add `--ecc` for ECC certificates.

## Migrating From the File-Copy Setup

Earlier versions copied files into `/usr/syno/etc/certificate` and signaled nginx, using `SYNO_CERT_ID` and a single `DOMAIN`. Existing certificates keep renewing after the update, but they reach DSM only after this migration.

1. In DSM (Control Panel > Security > Certificate), note the description of the certificate you imported. Add one with Edit if it has none. Avoid backslashes.

2. Update `.env` from `.env.example`: add the `SYNO_*` API settings and remove `DOMAIN`, `WILDCARD_DOMAIN`, `SYNO_CERT_ID`, `SYNO_CERT_ROOT`, `SYNO_CERT_ARCHIVE`, `SYNO_CERT_DEFAULT`, and `RENEW_CHECK_DAYS`.

3. Recreate the container so the new environment and mounts apply:
   ```bash
   docker compose up -d
   ```
   The startup log warns about certificates still using the old hook.

4. Check, then deploy to the existing DSM certificate. Do not pass `--create`, so a wrong description fails instead of creating a duplicate:
   ```bash
   docker exec acme /scripts/deploy-domain.sh --dry-run example.com '<DSM description>'
   docker exec acme /scripts/deploy-domain.sh example.com '<DSM description>'
   ```
   On success, the old renew hook is removed from the certificate's conf. DSM keeps the certificate's ID, default status, and service assignments.

5. Confirm in DSM that the certificate shows the expected expiry, and that the sites using it serve the new certificate.

6. Delete the backups the old deploy script left inside DSM's certificate store. Each contains a private key. On the NAS over SSH:
   ```bash
   ls -d /usr/syno/etc/certificate/_archive/*.backup.*
   sudo rm -rf /usr/syno/etc/certificate/_archive/*.backup.*
   ```

## Troubleshooting

### Deploy fails to log in

- Check `SYNO_USERNAME`/`SYNO_PASSWORD`, and that the account is in `administrators`.
- With 2FA, set `SYNO_TOTP_SECRET`. For a one-off login, pass the current code: `docker exec -e SYNO_OTP_CODE=123456 acme /scripts/deploy-domain.sh ...`.
- Check that DSM answers on the configured endpoint: `docker exec acme curl -sS 'http://host.docker.internal:5000/webapi/query.cgi?api=SYNO.API.Info&version=1&method=query'`. A timeout usually means the DSM firewall is blocking the Docker subnet.
- Repeated failures can get the Docker gateway address blocked by Auto Block (Control Panel > Security > Protection).

### "Unable to find certificate"

No DSM certificate has the given description. Fix the description, or pass `--create` to create a new DSM certificate.

### Certificate not issuing

Check that the Cloudflare token covers the domain's zone, and review `./logs/acme.log`. A failed issue leaves the domain's folder behind; remove it with `remove-domain.sh` before running `add-domain.sh` again.

## Security Notes

- `.env` holds the Cloudflare token and DSM password; keep it out of git (it is in `.gitignore`) and `chmod 600`.
- acme.sh saves the DSM credentials base64-encoded (not encrypted) in each certificate's conf under `ACME_DATA_PATH`. Protect that directory and its backups like the private keys it also holds.
- The container runs on a bridge network; it reaches the NAS only through the DSM web port.
- `AUTO_UPGRADE=1` keeps acme.sh and its DSM hook current. Pin the image tag and remove it if you prefer controlled upgrades.

## File Structure

```
docker/acme/
├── .env.example          # Configuration template
├── compose.yaml          # Container definition
└── scripts/
    ├── add-domain.sh     # Issue a certificate and deploy it to DSM
    ├── deploy-domain.sh  # (Re)deploy a certificate to DSM; migrates old setups
    ├── remove-domain.sh  # Stop renewing a certificate and delete its files
    ├── startup.sh        # Entrypoint: status report, then acme.sh daemon
    └── utils.sh          # Shared helpers
```
