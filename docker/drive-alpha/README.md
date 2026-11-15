# Drive (alpha)

Internal test deployment of `wcpan.drive.server`, built from the wcpan.drive
workspace instead of PyPI. It runs alongside the stable `drive` project.

## Setup

Copy `.env.example` to `.env` and configure the source, host paths and
listening address. `DRIVE_REF` is the wcpan.drive branch, tag or full commit
hash to build; the build clones it from GitHub, so unpushed changes are not
included. Create the
`DRIVE_DATA_PATH` directory and the config file before starting. Give the
container user write access to `DRIVE_DATA_PATH` and read access to the
configuration file. All bind sources
must already exist; Compose will fail instead of creating missing directories.

The container uses the host timezone through a read-only `/etc/localtime` mount.

## Configuration

Build the image, then write a starting config to `DRIVE_CONFIG_FILE`:

```sh
docker compose build
docker compose run --rm -T drive-alpha init --plugin synology \
    > /docker/config/drive-alpha.yaml
```

`init` does not read the config, and the shell creates the file before Compose
checks that the bind source exists. The redirect overwrites the file, so do
not run it again after filling in the config. `-T` keeps the output free of
terminal line endings.

Paths in the config are container paths:

- `server.host: 0.0.0.0` (the default `127.0.0.1` is unreachable from the host)
- `server.database_url: /mnt/data/mirror.db`

Media is probed with the image's `mediainfo` over ranged Drive API downloads,
so no NAS share is mounted; the Synology backend rejects the old
`local_paths` setting. Probing a large video can transfer most of it from the
NAS.

To run next to the stable server against the same NAS:

- use a separate `DRIVE_DATA_PATH`; the alpha database schema is not
  compatible with the stable one
- set `webhook_callback_url` to the URL that reaches this project's
  `DRIVE_PORT`
- set a distinct `webhook_app_id` (for example `wcpan-drive-alpha`) so the two
  webhook registrations do not replace each other

## Usage

From this project directory:

```sh
docker compose config --quiet
docker compose build
docker compose up -d
docker compose logs --tail=100
```

The build log prints the commit being built. A branch is fetched only when
that build step is not cached, so to test newer code on the same branch,
rebuild without cache (or pin a commit hash in `DRIVE_REF`):

```sh
docker compose build --no-cache && docker compose up -d
```

Maintenance commands must run while the server is stopped:

```sh
docker compose stop
docker compose run --rm drive-alpha gc
docker compose run --rm drive-alpha backend synology backfill /photos
docker compose start
```
