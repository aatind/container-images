# truenas-zfs-unlock

Unlocks passphrase-encrypted TrueNAS datasets from another machine, so the
passphrases never have to be stored on the NAS. A port of
[ThorpeJosh/truenas-zfs-unlock](https://github.com/ThorpeJosh/truenas-zfs-unlock)
(MIT) from the REST API, which TrueNAS 27 removed, to the JSON-RPC WebSocket
API, using the official
[`truenas_api_client`](https://github.com/truenas/api_client).

Published as [`aatind/truenas-zfs-unlock`](https://hub.docker.com/r/aatind/truenas-zfs-unlock)
on Docker Hub. The tag is the TrueNAS release its API client comes from; use
the one matching your server.

## What's different from upstream

- **Needs `TRUENAS_USERNAME`** — the user that owns the API key. The key is
  used for SCRAM login, so it is never sent over the network. Requires
  TrueNAS 26 or later.
- **Reports the real result** — waits for the unlock job and logs TrueNAS's
  own error. Exits 1 if any dataset is not unlocked.
- **Nested datasets work** — `ZFS__tank__a__b` is `tank/a/b` (upstream turned
  it into `tank/b`), and `ZFS__tank` is the pool's root dataset.
- **Passphrases may contain `=` and spaces.**
- **Runs non-root, uid/gid 10001.** Only `/tmp` is written to, and only when
  `CRONTAB` is used.

As upstream, unlocking uses `force`: if the mount path already exists and
isn't empty, TrueNAS renames it out of the way.

## Configuration

| Variable | Meaning |
|---|---|
| `TRUENAS_HOST` | `host` or `host:port`, without `https://`. |
| `TRUENAS_USERNAME` | User that owns the API key. Needs the `DATASET_WRITE` role. |
| `TRUENAS_API_KEY` | API key, `<id>-<key>`. |
| `ZFS__<pool>__<dataset>` | Passphrase for `pool/dataset`. Repeat per dataset; add `__<child>` for nested ones. |
| `CRONTAB` | Schedule for the default command, e.g. `*/30 * * * * * * unlock` (first field is seconds). |
| `SKIP_CERT_VERIFY` | `true` accepts a self-signed certificate. Default `false`. |
| `WEBSOCKET_CLIENT_CA_BUNDLE` | Path to a CA file to verify against; better than `SKIP_CERT_VERIFY`. |
| `CHANNEL_BINDING` | `false` is needed behind a TLS-terminating proxy such as Traefik. Default `true`. |
| `TIMEOUT` | Seconds to wait per dataset. Default `300`. |
| `TZ` | Time zone for the schedule. Default `UTC`. |

Any variable can be read from a file by prefixing it with `FILE__`, e.g.
`FILE__ZFS__tank__photos=/run/secrets/photos_key`.

**Don't schedule it more often than every 30 seconds.** TrueNAS allows 20
login attempts or unauthenticated requests per 60 seconds and then blocks for
10 minutes. Each run uses about 7, so upstream's 10-second example is too fast.

## Run

Once:

```sh
docker run --rm \
  -e TRUENAS_HOST=10.0.0.1 \
  -e TRUENAS_USERNAME=unlocker \
  -e TRUENAS_API_KEY=<id>-<key> \
  -e SKIP_CERT_VERIFY=true \
  -e ZFS__tank__photos='<passphrase>' \
  aatind/truenas-zfs-unlock:27.0.1 unlock
```

On a schedule, with secrets from files:

```yaml
services:
  truenas-unlock:
    image: aatind/truenas-zfs-unlock:27.0.1
    restart: unless-stopped
    read_only: true
    tmpfs: [/tmp]
    secrets: [api_key, photos_key]
    environment:
      TRUENAS_HOST: 10.0.0.1
      TRUENAS_USERNAME: unlocker
      SKIP_CERT_VERIFY: "true"
      FILE__TRUENAS_API_KEY: /run/secrets/api_key
      FILE__ZFS__tank__photos: /run/secrets/photos_key
      CRONTAB: "*/30 * * * * * * unlock"

secrets:
  api_key:
    file: ./.secrets/api_key
  photos_key:
    file: ./.secrets/photos_key
```

The secret files must be readable by uid `10001`.

## Build, scan, and publish

Same flow as [`vaultwarden-hardened`](../vaultwarden-hardened): every platform
is built and Trivy-scanned locally, and pushed only if all are clean.

```sh
docker build -t aatind/truenas-zfs-unlock:dev .   # local architecture only

scripts/build-and-push.sh --dry-run               # build and scan, no push
scripts/build-and-push.sh                         # build, scan, push
```

Run `scripts/build-and-push.sh --help` for all flags.

## Bumping the TrueNAS version

Pass `--version <release>` for any release with a matching `TS-<release>` tag
in [truenas/api_client](https://github.com/truenas/api_client/tags). Renovate
proposes minor and patch releases; major ones are left to you, to go with the
server upgrade.
