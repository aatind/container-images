# truenas-zfs-unlock

Unlocks passphrase-encrypted TrueNAS datasets from another machine, so the
passphrases never have to be stored on the NAS. A port of
[ThorpeJosh/truenas-zfs-unlock](https://github.com/ThorpeJosh/truenas-zfs-unlock)
(MIT) from the REST API, which TrueNAS 27 removed, to the JSON-RPC WebSocket
API, using the official
[`truenas_api_client`](https://github.com/truenas/api_client).

Published as [`aatind/truenas-zfs-unlock`](https://hub.docker.com/r/aatind/truenas-zfs-unlock)
on Docker Hub. The tag is the TrueNAS release its API client comes from; use
the one matching your server. Code-only updates that keep the same client are
tagged with the build date instead, e.g. `:20261215`.

## What's different from upstream

- **Needs `TRUENAS_USERNAME`** — the user that owns the API key. The default
  SCRAM login (TrueNAS 26+) never sends the key over the network; servers
  without SCRAM (before 26) need `AUTH_MECHANISM=PLAIN`, which sends the raw
  key protected only by TLS.
- **Reports the real result** — waits for the unlock job and logs TrueNAS's
  own error. Exits 1 if any dataset is not unlocked.
- **Nested datasets work** — `ZFS__tank__a__b` is `tank/a/b` (upstream turned
  it into `tank/b`), and `ZFS__tank` is the pool's root dataset.
- **Passphrases may contain `=` and spaces.**
- **No built-in scheduler** — it unlocks once and exits, so run it as a
  Kubernetes `CronJob` or `Job`. Upstream's `CRONTAB` and `TZ` are gone.
- **Runs non-root, uid/gid 10001**, and works with a read-only root filesystem.

As upstream, unlocking uses `force`: if the mount path already exists and
isn't empty, TrueNAS renames it out of the way.

## Configuration

| Variable | Meaning |
|---|---|
| `TRUENAS_HOST` | `host` or `host:port`, without `https://`. |
| `TRUENAS_USERNAME` | User that owns the API key. Needs the `DATASET_WRITE` role. |
| `TRUENAS_API_KEY` | API key, `<id>-<key>`. |
| `AUTH_MECHANISM` | `SCRAM` (default; TrueNAS 26+, the key is never sent) or `PLAIN` (sends the raw key, protected only by TLS; for servers without SCRAM, before 26). |
| `ZFS__<pool>__<dataset>` | Passphrase for `pool/dataset`. Repeat per dataset; add `__<child>` for nested ones. |
| `SKIP_CERT_VERIFY` | `true` accepts a self-signed certificate. Default `false`. |
| `WEBSOCKET_CLIENT_CA_BUNDLE` | Path to a CA file to verify against; better than `SKIP_CERT_VERIFY`. |
| `CHANNEL_BINDING` | `false` is needed behind a TLS-terminating proxy such as Traefik. Default `true`. |
| `TIMEOUT` | Seconds to wait per dataset. Default `300`. |

Any variable can be read from a file by prefixing it with `FILE__`, e.g.
`FILE__ZFS__tank__photos=/run/secrets/photos_key`.

## Run

As a `CronJob`, with every variable that is a secret in one `Secret`:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: truenas-zfs-unlock
stringData:
  TRUENAS_API_KEY: <id>-<key>
  ZFS__tank__photos: <passphrase>
---
apiVersion: batch/v1
kind: CronJob
metadata:
  name: truenas-zfs-unlock
spec:
  schedule: "* * * * *"
  concurrencyPolicy: Forbid
  successfulJobsHistoryLimit: 1
  failedJobsHistoryLimit: 1
  jobTemplate:
    spec:
      backoffLimit: 0   # the next run is the retry
      template:
        spec:
          restartPolicy: Never
          automountServiceAccountToken: false
          securityContext:
            runAsNonRoot: true
            runAsUser: 10001
            runAsGroup: 10001
            seccompProfile:
              type: RuntimeDefault
          containers:
            - name: unlock
              image: aatind/truenas-zfs-unlock:27.0.1
              envFrom:
                - secretRef:
                    name: truenas-zfs-unlock
              env:
                - name: TRUENAS_HOST
                  value: 10.0.0.1
                - name: TRUENAS_USERNAME
                  value: unlocker
                - name: SKIP_CERT_VERIFY
                  value: "true"
              securityContext:
                allowPrivilegeEscalation: false
                readOnlyRootFilesystem: true
                capabilities:
                  drop: [ALL]
```

Don't run this on a cluster that needs the locked datasets to start: it
couldn't unlock them after a full power loss.

Keep `backoffLimit: 0`. TrueNAS allows 20 login attempts or unauthenticated
requests per 60 seconds and then blocks for 10 minutes; each run uses about 7,
so one run a minute is fine but quick retries on top are not.

Once, with Docker:

```sh
docker run --rm \
  -e TRUENAS_HOST=10.0.0.1 \
  -e TRUENAS_USERNAME=unlocker \
  -e TRUENAS_API_KEY=<id>-<key> \
  -e SKIP_CERT_VERIFY=true \
  -e ZFS__tank__photos='<passphrase>' \
  aatind/truenas-zfs-unlock:27.0.1
```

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
