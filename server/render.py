#!/usr/bin/env python3
"""Render Novrin Talk's server files.

Usage: render.py --server-name NAME --secrets DIR --out DIR [--set KEY=VALUE ...]

Writes OUT/quadlets, OUT/conf (goes to /etc/novrin-talk), OUT/novrin-talk.caddyfile and the firewall
policy OUT/novrin-talk-policy.xml. Creates the secrets that are missing in the secrets
directory, mode 0600, and never changes the value of one that exists.
--set gives the containers' user ids (UID, GID, DB_UID, DB_GID), which differ from machine to machine and have no
default. It also overrides a value of DEFAULTS, for the tests.
"""
import argparse
import base64
import os
import re
import secrets
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
DEFAULTS = {
    "PREFIX": "novrin-talk",
    "STATE": "/var/lib/novrin-talk",
    "SECRETS": "/var/lib/novrin-talk/secrets",
    "CONF": "/etc/novrin-talk",
    "LOG": "/var/log/caddy/novrin-talk/novrin-talk-login.log",
    "SUBNET": "10.189.40",
    "PUBLIC_PORT": "8443",
    "HOME_PORT": "443",
    "INNER_PORT": "8009",  # free on Novrin Server, and SELinux lets Caddy take it
    "SYNAPSE_PORT": "13040",
    "JWT_PORT": "13041",
    "LIVEKIT_PORT": "13042",
    "LIVEKIT_BIND": "127.0.0.1",
    "LIVEKIT_NETWORK": "host",
    "EXTERNAL_IP": "true",
    # Port 80 is not forwarded: only the TLS-ALPN challenge, answered on the public listener.
    "ISSUER": "issuer acme {\n\t\t\tdisable_http_challenge\n\t\t\talt_tlsalpn_port @PUBLIC_PORT@\n\t\t}",
    "ADD_HOST": "AddHost=@SERVER_NAME@:@SUBNET@.1",
    "SYNAPSE_UPSTREAM": "127.0.0.1:@SYNAPSE_PORT@",
    "JWT_UPSTREAM": "127.0.0.1:@JWT_PORT@",
    "LIVEKIT_UPSTREAM": "127.0.0.1:@LIVEKIT_PORT@",
    # The most memory each service may use; then systemd ends it and starts it again, and the machine's other
    # apps go on. At least twice the most that tests/e2e.py measures. Above HIGH it is slowed down and gives memory back
    # first; LiveKit has no HIGH, because slowing it down would spoil a call.
    "POSTGRES_HIGH": "384M",
    "POSTGRES_MAX": "512M",
    "SYNAPSE_HIGH": "3G",  # ten of the largest pictures at once took 1.5G
    "SYNAPSE_MAX": "4G",
    "LIVEKIT_MAX": "768M",
    "LKJWT_MAX": "128M",
    "SWAP_MAX": "256M",  # for each: without it a full service would fill the machine's swap
}
IDS = ("UID", "GID", "DB_UID", "DB_GID")
LABEL = r"[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?"


def valid_name(name):
    """A lowercase DNS name with a dot, no port, and not an IP address."""
    return len(name) <= 253 and re.fullmatch(rf"({LABEL}\.)+[a-z]([a-z0-9-]*[a-z0-9])", name) is not None


# What lkjwt.yaml had before: it let the holder of as_token act as any user, admins included.
EVERY_USER = 'namespaces:\n  users:\n    - exclusive: false\n      regex: ".*"\n'


def new_secrets():
    hexkey = lambda: secrets.token_hex(32)
    signing = base64.b64encode(secrets.token_bytes(32)).decode().rstrip("=")
    password = hexkey()
    return {
        "synapse.yaml": f'macaroon_secret_key: "{hexkey()}"\nregistration_shared_secret: "{hexkey()}"\n'
                        f'form_secret: "{hexkey()}"\nsigning_key: "ed25519 a_{secrets.token_hex(2)} {signing}"\n',
        "postgres.env": f"POSTGRES_PASSWORD={password}\nPGPASSWORD={password}\n",
        "livekit.keys": f"novrin-talk: {hexkey()}\n",
        # No namespace: lk-jwt-service 0.11.0 acts as a user only to look after a delayed "I left the call" event
        # that a client hands over (delay_id, delegate_delayed_leave). The Talk app looks after its own.
        "lkjwt.yaml": f'''id: lk-jwt-service
as_token: "{hexkey()}"
hs_token: "{hexkey()}"
sender_localpart: _lk_jwt_service
namespaces: {{}}
url: null
io.element.msc4502.scopes: ["urn:matrix:client:io.element.msc4502:rooms:is_joined"]
io.element.msc4512.proxy_prefix: "rtc/livekit"
io.element.msc4512.proxy_url: "http://@PREFIX@-lkjwt:8080"
''',
    }


def write_secrets(directory, values):
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    for name, text in new_secrets().items():
        target = directory / name
        if target.exists():
            old = target.read_text() if name == "lkjwt.yaml" else ""
            if EVERY_USER not in old:
                continue
            text = old.replace(EVERY_USER, "namespaces: {}\n")
        tmp = directory / f".{name}.tmp"
        tmp.unlink(missing_ok=True)
        with os.fdopen(os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600), "w") as f:
            f.write(fill(text, values))
        tmp.rename(target)


def fill(text, values):
    for _ in range(3):  # values may contain placeholders themselves
        text = re.sub(r"@([A-Z_]+)@", lambda m: values[m.group(1)], text)
    return text


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--server-name", required=True)
    ap.add_argument("--secrets", required=True, type=Path)
    ap.add_argument("--out", required=True, type=Path)
    ap.add_argument("--set", action="append", default=[], metavar="KEY=VALUE")
    args = ap.parse_args()
    if not valid_name(args.server_name):
        sys.exit("render.py: --server-name must be a lowercase DNS name such as talk.example.org, without a port")
    values = dict(DEFAULTS, SERVER_NAME=args.server_name)
    for item in args.set:
        key, _, value = item.partition("=")
        if key not in DEFAULTS and key not in IDS:
            sys.exit(f"render.py: unknown setting {key}")
        values[key] = value
    for key in IDS:
        if not re.fullmatch(r"[1-9][0-9]*", values.get(key, "")):
            sys.exit(f"render.py: --set {key}=NUMBER is needed, and not 0")
    write_secrets(args.secrets, values)
    out = args.out
    targets = {HERE / "quadlets" / p.name: out / "quadlets" / p.name for p in (HERE / "quadlets").iterdir()}
    targets |= {
        HERE / "templates/homeserver.yaml": out / "conf/synapse/homeserver.yaml",
        HERE / "templates/log.yaml": out / "conf/synapse/log.yaml",
        HERE / "templates/livekit.yaml": out / "conf/livekit/livekit.yaml",
        HERE / "templates/novrin-talk.caddyfile": out / "novrin-talk.caddyfile",
        HERE / "templates/novrin-talk-policy.xml": out / "novrin-talk-policy.xml",
    }
    for source, target in targets.items():
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(fill(source.read_text(), values))


if __name__ == "__main__":
    main()
