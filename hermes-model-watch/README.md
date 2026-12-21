# hermes-model-watch

Minimal Python image for the prods `hermes-model-watch` CronJob. It adds the
PyYAML dependency required by `apps/hermes-webui/model-watch.py` to the
Alpine Python 3.12 base. The script itself is mounted from the GitOps
ConfigMap, so this image only supplies the runtime and dependency.

Published as `aatind/hermes-model-watch:1.0.0` (multi-arch). The CronJob uses
the versioned tag, not `latest`.

## Build, scan, and publish

```sh
scripts/build-and-push.sh
```

The script builds and scans both `linux/amd64` and `linux/arm64` before pushing
the manifest. Use `--dry-run` to build and scan without publishing, or
`--help` for the other options.
