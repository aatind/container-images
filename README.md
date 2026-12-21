# docker-images
Containing container image builds

## Images

| Directory | Published as | What it is |
|---|---|---|
| [`nextcloud-w-smb`](nextcloud-w-smb) | [`aatind/nextcloud`](https://hub.docker.com/r/aatind/nextcloud) | Nextcloud (Apache) with the `smbclient` PHP extension, running fully non-root (uid/gid 10001). |
| [`vaultwarden-hardened`](vaultwarden-hardened) | [`aatind/vaultwarden`](https://hub.docker.com/r/aatind/vaultwarden) | Vaultwarden, patched at build time and running fully non-root (uid/gid 10001) by default. |
| [`ops-toolbox`](ops-toolbox) | [`aatind/ops-toolbox`](https://hub.docker.com/r/aatind/ops-toolbox) | Minimal Wolfi/`apko` image (ssh, sshpass, ping, socat) for [gitops](../gitops) cronjobs, replacing per-run `apk add` against `alpine:latest`. |
| [`hermes-model-watch`](hermes-model-watch) | [`aatind/hermes-model-watch`](https://hub.docker.com/r/aatind/hermes-model-watch) | Python 3.12 with PyYAML for the prods Hermes model-catalog watch CronJob. |
| [`truenas-zfs-unlock`](truenas-zfs-unlock) | [`aatind/truenas-zfs-unlock`](https://hub.docker.com/r/aatind/truenas-zfs-unlock) | Remotely unlocks passphrase-encrypted TrueNAS datasets over the TrueNAS 26+ WebSocket API; runs once and exits, for use as a `CronJob`/`Job`. |
| [`qwen3-8-flash-next-ultrafast`](qwen3-8-flash-next-ultrafast) | [`aatind/qwen38-flash-dgx`](https://hub.docker.com/r/aatind/qwen38-flash-dgx) | vLLM for Qwen3.8-Flash-Next on a DGX Spark: the [UltraFast](https://github.com/dime-online/qwen3.8-Flash-DGX-UltraFast) v16b recipe's image plus its drafter builder, for [cebra-ai-inference](../cebra-ai-inference). arm64 only. |
| [`nemochonk-nano-spark`](nemochonk-nano-spark) | [`aatind/nemochonk-nano-spark`](https://hub.docker.com/r/aatind/nemochonk-nano-spark) | vLLM for Mistral 5 Nano / NemoChonk 95B-A7B Preview on one DGX Spark: the [tonyd2wild SM121 recipe](https://github.com/tonyd2wild/Mistral5-NemoChonk-Nano-DGX-Spark)'s engine (Mistral fork + SM121 patches, precompiled cu132 wheels), baked. arm64 only. |

Every image here is multi-arch (`linux/amd64` + `linux/arm64`), Trivy-scanned
before every push, and built/published via each directory's own
`scripts/build-and-push.sh` — see each subdirectory's README for specifics.
Exception: `qwen3-8-flash-next-ultrafast` and `nemochonk-nano-spark` are
arm64-only, excluded from CI (multi-GB vLLM builds meant to be built
locally), and their Trivy scans report without blocking (see their READMEs).

## CI pipeline

[`build-images.yml`](.github/workflows/build-images.yml) runs those same
`build-and-push.sh` scripts on GitHub Actions and publishes to the `aatind`
Docker Hub account. It triggers on pushes to `main` that change an image's
directory (so a Renovate version-bump PR rebuilds exactly that image) and on
manual dispatch (pick one image or all; `dry_run` builds and scans without
pushing). The scan gate (`HIGH,CRITICAL`, unfixed ignored) lives in the
scripts, so CI and local runs enforce identical policy. Requires the repo
secrets `DOCKERHUB_USERNAME` and `DOCKERHUB_TOKEN` (a Docker Hub access token
with `repo:write`). `qwen3-8-flash-next-ultrafast` is excluded — a multi-GB
vLLM image that the recipe expects built locally, not on CI runners.
