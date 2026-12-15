#!/usr/bin/env python3
"""Unlock passphrase-encrypted TrueNAS datasets over the JSON-RPC WebSocket API.

Port of https://github.com/ThorpeJosh/truenas-zfs-unlock (MIT, see LICENSE) from
the REST API, which TrueNAS 27 removed, to the official truenas_api_client.

Exits 0 when every configured dataset is unlocked, 1 otherwise.
"""
import os
import signal
import sys
from contextlib import contextmanager

from truenas_api_client import APIKeyAuthMech, Client


class ConfigError(Exception):
    pass


def log(message):
    print(message, flush=True)


def load_secrets(env):
    """Return env with every FILE__NAME=/path resolved to NAME=<file contents>."""
    resolved = dict(env)
    for key, path in env.items():
        if not key.startswith("FILE__"):
            continue
        try:
            with open(path, encoding="utf-8") as secret:
                # Only newlines are stripped: spaces can be part of a passphrase.
                resolved[key.removeprefix("FILE__")] = secret.read().rstrip("\n")
        except OSError as e:
            raise ConfigError(f"cannot read secret file for {key}: {path} ({e.strerror})") from e
    return resolved


def require(env, name):
    value = env.get(name, "").strip()
    if not value:
        raise ConfigError(f"'{name}' has not been set as env var or docker secret")
    return value


def flag(env, name, default):
    value = env.get(name, "").strip().lower()
    if not value:
        return default
    if value not in ("true", "false"):
        raise ConfigError(f"'{name}' must be 'true' or 'false'")
    return value == "true"


def load_datasets(env):
    """Map 'pool/dataset' to its passphrase from ZFS__pool__dataset variables."""
    datasets = {}
    for key, passphrase in env.items():
        if not key.startswith("ZFS__"):
            continue
        parts = key.removeprefix("ZFS__").split("__")
        if not all(parts):
            raise ConfigError(f"'{key}' is not of the form ZFS__<pool>__<dataset>")
        if not passphrase:
            raise ConfigError(f"'{key}' has an empty passphrase")
        datasets["/".join(parts)] = passphrase
    if not datasets:
        raise ConfigError("missing 'ZFS__<pool>__<dataset>' environment variables")
    # Parents first: a child cannot be unlocked while its parent is locked.
    return dict(sorted(datasets.items(), key=lambda item: (item[0].count("/"), item[0])))


@contextmanager
def time_limit(seconds):
    """Bound a block of work; the client itself waits for jobs forever."""
    def expired(signum, frame):
        raise TimeoutError(f"no answer from TrueNAS within {seconds}s")

    signal.signal(signal.SIGALRM, expired)
    signal.alarm(seconds)
    try:
        yield
    finally:
        signal.alarm(0)


def unlock(client, dataset, passphrase):
    """Unlock one dataset if it is locked. Return True if it ends up unlocked."""
    found = client.call("pool.dataset.query", [["id", "=", dataset]])
    if not found:
        log(f"{dataset}: ERROR not found, or not visible to this API user")
        return False
    if not found[0]["locked"]:
        log(f"{dataset}: already unlocked")
        return True

    log(f"{dataset}: locked, unlocking...")
    result = client.call(
        "pool.dataset.unlock",
        dataset,
        {
            "key_file": False,
            "recursive": False,
            "force": True,
            "toggle_attachments": True,
            "datasets": [{"name": dataset, "passphrase": passphrase}],
        },
        job=True,
    )
    if dataset in result["unlocked"]:
        log(f"{dataset}: unlocked")
        return True
    reason = result["failed"].get(dataset, "TrueNAS did not report it as unlocked")
    if isinstance(reason, dict):
        reason = reason.get("error", reason)
    log(f"{dataset}: ERROR {reason}")
    return False


def main():
    try:
        env = load_secrets(os.environ)
        host = require(env, "TRUENAS_HOST")
        if "/" in host:
            raise ConfigError("'TRUENAS_HOST' must be host or host:port, without https:// or a path")
        username = require(env, "TRUENAS_USERNAME")
        api_key = require(env, "TRUENAS_API_KEY")
        verify_ssl = not flag(env, "SKIP_CERT_VERIFY", False)
        channel_binding = flag(env, "CHANNEL_BINDING", True)
        mechanism_name = env.get("AUTH_MECHANISM", "").strip().upper() or "SCRAM"
        try:
            mechanism = APIKeyAuthMech(mechanism_name)
        except ValueError:
            raise ConfigError("'AUTH_MECHANISM' must be 'SCRAM' or 'PLAIN'") from None
        try:
            timeout = int(env.get("TIMEOUT") or 300)
        except ValueError:
            timeout = 0
        if timeout < 1:
            raise ConfigError("'TIMEOUT' must be a whole number of seconds")
        datasets = load_datasets(env)
    except ConfigError as e:
        log(f"ERROR {e}")
        return 1

    failed = []
    try:
        with time_limit(60):
            client = Client(f"wss://{host}/api/current", verify_ssl=verify_ssl)
        with client:
            with time_limit(60):
                # SCRAM: proves possession of the key without ever sending it.
                # PLAIN: explicit opt-in for servers before TrueNAS 26 that lack
                # SCRAM; sends the raw key, protected only by TLS.
                client.login_with_api_key(
                    username, api_key,
                    auth_mechanism=mechanism,
                    channel_binding=channel_binding,
                )
            for dataset, passphrase in datasets.items():
                try:
                    with time_limit(timeout):
                        unlocked = unlock(client, dataset, passphrase)
                except Exception as e:  # one bad dataset must not block the others
                    log(f"{dataset}: ERROR {e}")
                    unlocked = False
                if not unlocked:
                    failed.append(dataset)
    except Exception as e:
        log(f"ERROR cannot log in to TrueNAS at {host}: {e}")
        return 1

    if failed:
        log(f"Not unlocked: {', '.join(failed)}")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
