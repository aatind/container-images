#!/bin/sh
# Default command: run `unlock` on the schedule in $CRONTAB.
set -eu

if [ -z "${CRONTAB:-}" ]; then
  echo "Error: Missing 'CRONTAB' environment variable (or run the 'unlock' command once instead)"
  exit 1
fi

printf '%s\n' "${CRONTAB}" > /tmp/crontab.txt
supercronic -test /tmp/crontab.txt
exec supercronic -passthrough-logs /tmp/crontab.txt
