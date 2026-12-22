#!/usr/bin/env python3
"""The whole rendered server in rootless containers, used through its public port like a phone would.

Needs podman, openssl and curl. Everything is named novrin-talk-test-* on 127.0.0.1 and removed at the end.
"""
import io
import json
import os
import re
import shlex
import shutil
import ssl
import struct
import subprocess
import sys
import tarfile
import tempfile
import time
import urllib.parse
import zlib
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

SERVER = Path(__file__).resolve().parents[1]
NAME, P = "talk.example.org", "novrin-talk-test"
PUBLIC, LAN, SYNAPSE = 18443, 18444, 13940
CADDY_IMAGE = "docker.io/library/caddy:2.11.9@sha256:fc9cbc100585871d18d4e451cca7021785c90a7006087427ae5ceb3e4efe6424"
PEBBLE_IMAGE = "ghcr.io/letsencrypt/pebble:2.10.3"  # Let's Encrypt's own test server
PARTS = ("pebble", "postgres", "synapse", "livekit", "lkjwt", "caddy")
JPEG = os.urandom(200_000)


def run(*args, **kw):
    must = kw.pop("check", True)
    done = subprocess.run([str(a) for a in args], text=True, capture_output=True, **kw)
    if must and done.returncode:
        raise SystemExit(f"FAIL: {' '.join(map(str, args[:4]))}: {done.stderr.strip()[-600:]}")
    return done


def check(ok, text, detail=""):
    if not ok:
        raise SystemExit(f"FAIL: {text} {detail}")
    print(f"ok: {text}", flush=True)


def curl(path, *args, port=PUBLIC, sni=NAME, host=None, data=None, token=None):
    """(status, body) through Caddy. sni is the name asked for in TLS; '' asks for the bare address."""
    where = f"https://{sni}:{port}{path}" if sni else f"https://127.0.0.1:{port}{path}"
    cmd = ["curl", "-sk", "--path-as-is", "--max-time", "30", "-w", "\n%{http_code}", *args, where]
    if sni:
        cmd += ["--resolve", f"{sni}:{port}:127.0.0.1"]
    cmd += ["-H", f"Host: {host or NAME}"]
    if token:
        cmd += ["-H", f"Authorization: Bearer {token}"]
    if data is not None:
        cmd += ["-H", "Content-Type: application/json", "--data-binary", json.dumps(data)]
    out = subprocess.run(cmd, capture_output=True).stdout.decode("latin-1")
    body, _, status = out.rpartition("\n")
    return int(status), body


class Stack:
    def __init__(self, base, ids):
        self.base, self.limits = base, {}
        self.state, self.conf = base / "state", base / "conf"
        run(SERVER / "render.py", "--server-name", NAME, "--secrets", self.state / "secrets", "--out", base / "out",
            *(a for kv in zip(("UID", "GID", "DB_UID", "DB_GID"), ids) for a in ("--set", "%s=%s" % kv)),
            *(a for kv in {
                "PREFIX": P, "STATE": self.state, "SECRETS": self.state / "secrets", "CONF": self.conf,
                "LOG": "/logs/login.log", "SUBNET": "10.189.41", "PUBLIC_PORT": 8443, "HOME_PORT": 8444, "INNER_PORT": 443, "SYNAPSE_PORT": SYNAPSE,
                "JWT_PORT": 13941, "LIVEKIT_BIND": "0.0.0.0", "LIVEKIT_NETWORK": "novrin-talk.network",
                "EXTERNAL_IP": "false", "SYNAPSE_UPSTREAM": f"{P}-synapse:8008",
                "ADD_HOST": "Environment=LIVEKIT_INSECURE_SKIP_VERIFY_TLS=YES_I_KNOW_WHAT_I_AM_DOING",
                "JWT_UPSTREAM": f"{P}-lkjwt:8080", "LIVEKIT_UPSTREAM": f"{P}-livekit:13042"}.items()
              for a in ("--set", f"{kv[0]}={kv[1]}")))
        shutil.copytree(base / "out/conf", self.conf)
        (self.conf / "server-name").write_text(NAME)
        run("openssl", "req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:P-256", "-nodes", "-days", 9,
            "-subj", "/CN=invalid", "-addext", "subjectAltName=DNS:invalid", "-keyout", self.conf / "refuse.key",
            "-out", self.conf / "refuse.crt")
        for name in ("postgres", "synapse", "logs"):
            (self.state / name).mkdir()
        # As install.sh does; "podman unshare" is root as far as the containers' user ids go.
        run("podman", "unshare", "chown", "-R", "%s:%s" % ids[:2], self.state / "synapse",
            *(self.state / "secrets" / n for n in ("synapse.yaml", "lkjwt.yaml", "livekit.keys")))
        run("podman", "unshare", "chown", "%s:%s" % ids[2:], self.state / "postgres")
        # A small quota, to see it work.
        config = self.conf / "synapse/homeserver.yaml"
        config.write_text(config.read_text().replace("max_size: 5G", "max_size: 20M"))
        # Like the home server's Caddyfile: a default name, a home-only site, and the Talk file imported.
        # Its certificate settings stay as installed; only the ACME server is Pebble instead of Let's Encrypt.
        (base / "Caddyfile").write_text(
            "{\n\tlocal_certs\n\tskip_install_trust\n\tdefault_sni home.local\n\tacme_ca https://pebble:14000/dir\n"
            "\tacme_ca_root /pebble.pem\n}\nimport /talk.caddyfile\nhttps://home.local:8444 {\n\trespond \"HOME ONLY\"\n}\n")
        # Pebble checks the name on 8443, where the router sends the internet's 443.
        (base / "pebble.json").write_text(json.dumps({"pebble": {
            "listenAddress": "0.0.0.0:14000", "managementListenAddress": "0.0.0.0:15000", "httpPort": 80, "tlsPort": 8443,
            "certificate": "test/certs/localhost/cert.pem", "privateKey": "test/certs/localhost/key.pem"}}))
        self.env = dict(os.environ, TALK_CONF=str(self.conf), TALK_STATE=str(self.state), TALK_PREFIX=P,
                        TALK_URL=f"http://127.0.0.1:{SYNAPSE}")

    def quadlet(self, part):
        """The podman run arguments of a rendered quadlet, except what only systemd uses."""
        args, image, command, size = [], None, [], {}
        for line in (self.base / f"out/quadlets/novrin-talk-{part}.container").read_text().splitlines():
            key, _, value = line.partition("=")
            flag = {"Volume": "-v", "User": "--user", "PublishPort": "-p", "EnvironmentFile": "--env-file",
                    "HealthCmd": "--health-cmd", "Sysctl": "--sysctl", "DropCapability": "--cap-drop"}.get(key)
            if flag:
                args += [flag, value]
            elif key == "Environment":
                args += [a for v in shlex.split(value) for a in ("-e", v)]
            elif key == "Network":
                args += ["--network", P]
            elif key == "NoNewPrivileges":
                args += ["--security-opt", "no-new-privileges"]
            elif key == "ReadOnly":
                args += ["--read-only"]
            elif key == "Image":
                image = value
            elif key == "Exec":
                command = shlex.split(value)
            elif key.startswith("Memory"):
                size[key] = mib(value)
        # systemd's limits, as Podman's: there the swap includes the memory.
        args += ["--memory", f"{size['MemoryMax']}m", "--memory-swap", f"{size['MemoryMax'] + size['MemorySwapMax']}m"]
        self.limits[part] = (size.get("MemoryHigh", size["MemoryMax"]), size["MemoryMax"])
        return [*args, image, *command]

    def up(self):
        net = dict(l.split("=", 1) for l in (self.base / "out/quadlets/novrin-talk.network").read_text().splitlines()
                   if "=" in l and not l.startswith("#"))
        run("podman", "network", "create", "--subnet", net["Subnet"], "--gateway", net["Gateway"],
            *(["--opt", net["Options"]] if "Options" in net else []), P)
        caddy = ["--network", f"{P}:alias={NAME}", "-p", f"127.0.0.1:{PUBLIC}:8443", "-p", f"127.0.0.1:{LAN}:8444",
                 "-v", f"{self.base}/pebble.pem:/pebble.pem:ro,z",
                 "-v", f"{self.base}/Caddyfile:/etc/caddy/Caddyfile:ro,z", "-v", f"{self.conf}:{self.conf}:ro,z",
                 "-v", f"{self.base}/out/novrin-talk.caddyfile:/talk.caddyfile:ro,z",
                 "-v", f"{self.state}/logs:/logs:z", CADDY_IMAGE]
        pebble = ["--network", f"{P}:alias=pebble", "-e", "PEBBLE_VA_NOSLEEP=1", "-v",
                  f"{self.base}/pebble.json:/pebble.json:ro,z", PEBBLE_IMAGE, "-config", "/pebble.json"]
        run("podman", "create", "--name", f"{P}-validate", PEBBLE_IMAGE)
        run("podman", "cp", f"{P}-validate:/test/certs/pebble.minica.pem", self.base / "pebble.pem")
        run("podman", "rm", f"{P}-validate")
        print("caddy validate:", run("podman", "run", "--rm", "--name", f"{P}-validate", *caddy[6:], "caddy", "validate",
                                     "--config", "/etc/caddy/Caddyfile").stdout.strip() or "ok", flush=True)
        for part in PARTS:
            run("podman", "run", "-d", "--name", f"{P}-{part}", *({"caddy": caddy, "pebble": pebble}.get(part) or self.quadlet(part)))
            if part == "postgres":
                self.wait(lambda: run("podman", "exec", f"{P}-postgres", "pg_isready", "-h", "127.0.0.1", "-U", "synapse",
                                      check=False).returncode == 0, part)
            if part == "synapse":
                self.wait_synapse()
        self.wait(lambda: curl("/_matrix/client/versions")[0] == 200, "the public port")
        self.admin("setup")

    def fresh_limits(self):
        """Synapse keeps its rate limits in memory; every request here comes from one address."""
        run("podman", "restart", "-t", "5", f"{P}-synapse")
        self.wait_synapse()
        self.wait(lambda: curl("/_matrix/client/versions")[0] == 200, "the public port")

    def wait_synapse(self):
        self.wait(lambda: run("curl", "-fsS", f"http://127.0.0.1:{SYNAPSE}/health", check=False).returncode == 0, "synapse")

    def wait(self, ready, what):
        for _ in range(90):
            if ready():
                return
            time.sleep(1)
        raise SystemExit(f"FAIL: {what} did not start\n" + run("podman", "logs", "--tail", "20", f"{P}-synapse", check=False).stderr)

    def admin(self, *args, ok=True):
        done = run("podman", "unshare", SERVER / "bin/talk-admin", *args, env=self.env, check=False, input="")
        if ok and done.returncode:
            raise SystemExit(f"FAIL: talk-admin {args[0]}: {done.stderr}")
        return done

    def down(self):
        for part in ("validate", *reversed(PARTS)):
            run("podman", "rm", "-f", "-v", "-t", "2", f"{P}-{part}", check=False)
        run("podman", "network", "rm", "-f", P, check=False)
        # Files made by the containers' users belong to other user ids here.
        run("podman", "unshare", "rm", "-rf", self.base, check=False)


def mib(size):
    return int(size[:-1]) * {"M": 1, "G": 1024}[size[-1]]


def memory(stack, when):
    """What each service holds now, apart from file cache, against its limit; and that none was ever killed."""
    for part, (high, limit) in stack.limits.items():
        group = Path("/sys/fs/cgroup" + run("podman", "inspect", "--format", "{{.State.CgroupPath}}", f"{P}-{part}").stdout.strip())
        stat = lambda name: dict(l.split() for l in (group / name).read_text().splitlines())
        held = (int(stat("memory.stat")["anon"]) + int(stat("memory.stat")["shmem"])) >> 20
        peak = int((group / "memory.peak").read_text()) >> 20
        check(stat("memory.events")["oom_kill"] == "0" and held * 2 < limit and held < high,
              f"memory {when}: {part} holds {held} MiB of {limit}, at most {peak} with file cache", stat("memory.events"))


def picture(side):
    """A PNG of side x side pixels, small as a file and large once it is opened."""
    chunk = lambda kind, data: struct.pack("!I", len(data)) + kind + data + struct.pack("!I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack("!IIBBBBB", side, side, 8, 2, 0, 0, 0)) +
            chunk(b"IDAT", zlib.compress(bytes((side * 3 + 1) * side), 1)) + chunk(b"IEND", b""))


def large_pictures(stack, base, token):
    """Synapse opens each picture to make small ones of it: that is what takes the most memory. It opens 10 at a time."""
    photo = base / "large.png"
    photo.write_bytes(picture(5600))  # Synapse refuses to open more than 32 million pixels
    send = lambda _: curl("/_matrix/media/v3/upload", "--data-binary", f"@{photo}", "-H", "Content-Type: image/png", token=token)
    with ThreadPoolExecutor(10) as pool:
        codes = [status for status, _ in pool.map(send, range(10))]
    check(codes == [200] * 10, "ten of the largest pictures at once", codes)


def login(user, password):
    return curl("/_matrix/client/v3/login", data={"type": "m.login.password", "password": password,
                                                  "identifier": {"type": "m.id.user", "user": user}})


def register(user, password, code):
    account = {"username": user, "password": password}
    session = json.loads(curl("/_matrix/client/v3/register", data=account)[1])["session"]
    for stage in ({"type": "m.login.registration_token", "token": code}, {"type": "m.login.dummy"}):
        status, body = curl("/_matrix/client/v3/register", data=account | {"auth": stage | {"session": session}})
    return status, json.loads(body)


def taken_name(stack, password):
    """Only somebody with a code that works learns that a name is taken, and the code is then still good."""
    code = re.search(r"Invite code: (\S+)", stack.admin("invite").stdout).group(1)
    stack.fresh_limits()
    ask = lambda name, **auth: curl("/_matrix/client/v3/register", data={"username": name, "password": password} | ({"auth": auth} if auth else {}))
    free, taken = (curl(f"/_matrix/client/v3/register/available?username={name}") for name in ("zed", "ann"))
    check(free == taken, "without a code, a taken name looks like a free one", (free, taken))
    status, body = ask("ann")
    session = json.loads(body).get("session")
    check(status == 401 and session, "and signing up with it starts like any other", (status, body))
    status, body = ask("ann", type="m.login.registration_token", token="nonsense", session=session)
    check(status == 401 and "IN_USE" not in body, "a wrong code does not tell either", (status, body))
    ask("ann", type="m.login.registration_token", token=code, session=session)
    status, body = ask("ann", type="m.login.dummy", session=session)
    check(status == 400 and "M_USER_IN_USE" in body, "with a code that works, one learns that the name is taken", (status, body))
    status, body = register("cat", password, code)
    check(status == 401, "the code is then held for that sign-up, so a new one with it is refused", (status, body))
    status, body = ask("cat", type="m.login.dummy", session=session)
    check(status == 200, "and the same sign-up goes on with another name", (status, body))
    stack.fresh_limits()


def certificate():
    shown = run("openssl", "s_client", "-connect", f"127.0.0.1:{PUBLIC}", "-servername", NAME, check=False, input="").stdout
    return run("openssl", "x509", "-noout", "-issuer", "-serial", check=False, input=shown).stdout


def certificates(stack):
    first = certificate()
    check("Pebble" in first, "ACME: a certificate over TLS-ALPN on the public port", first)
    run("podman", "restart", "-t", "5", f"{P}-caddy")
    stack.wait(lambda: certificate(), "Caddy after a restart")
    check(certificate() == first, "ACME: kept over a restart")
    run("podman", "exec", f"{P}-caddy", "sh", "-c", "rm -r /data/caddy/certificates/pebble*")
    run("podman", "restart", "-t", "5", f"{P}-caddy")
    stack.wait(lambda: "Pebble" in certificate(), "a new certificate")
    check(certificate() != first, "ACME: issued again when it is gone")


def powerless(stack):
    for part in ("postgres", "synapse", "livekit", "lkjwt"):
        rows = run("podman", "top", f"{P}-{part}", "user", "capeff", "capbnd").stdout.splitlines()[1:]
        check(rows and all(r.split()[0] != "root" and r.split()[1:] == ["none", "none"] for r in rows),
              f"no process of {part} is root or has a capability", rows)


def people(stack, ann, boss):
    """Finding each other, making groups, and calls started by people without any power in the room."""
    post = lambda path, data, token: curl(f"/_matrix/client/v3/{path}", data=data, token=token)
    found = lambda text: [r["user_id"] for r in json.loads(post("user_directory/search", {"search_term": text}, ann)[1])["results"]]
    stack.wait(lambda: found("bos"), "the user directory")  # Synapse fills it in the background
    check(found("bos") == [f"@boss:{NAME}"], "people find each other before they share a room", found("bos"))
    check(f"@talk-admin:{NAME}" not in found("talk"), "but not the account talk-admin works with", found("talk"))
    guests = [f"@guest{n}:{NAME}" for n in range(60)]
    status, body = post("createRoom", {"invite": guests[:30]}, boss)
    check(status == 200, "a group of 30 at once", (status, body))
    status, body = post("createRoom", {"invite": guests}, boss)
    check(status == 400 and "so many" in body, "a group of 60 at once is refused", (status, body))

    call, legacy = "org.matrix.msc3401.call.member", "m.call.member"
    room = json.loads(post("createRoom", {"power_level_content_override": {"events": {call: 0, legacy: 0}}}, boss)[1])["room_id"]
    codes = [post(f"rooms/{room}/invite", {"user_id": u}, boss)[0] for u in [f"@ann:{NAME}", *guests[:29]]]
    check(set(codes) == {200}, "30 people added one by one", codes)
    check(post(f"rooms/{room}/join", {}, ann)[0] == 200, "ann joins, with power level 0")
    key = urllib.parse.quote(f"_@ann:{NAME}_PHONE_m.call", safe="")
    send = lambda kind: curl(f"/_matrix/client/v3/rooms/{room}/state/{kind}/{key}", "-X", "PUT", data={}, token=ann)
    for kind in (call, legacy):
        check(send(kind)[0] == 200, f"she can send {kind} where the room allows it", send(kind))
    check(send("org.example.other")[0] == 403, "and nothing that the room does not allow")


def raw_paths(token, room):
    """Requests go on exactly as sent, so what Caddy lets through must be what Synapse will match."""
    attack = "/_synapse/admin/v2/users/..%2f..%2f..%2f..%2f_matrix%2fclient%2fx"
    direct = run("curl", "-sS", "--path-as-is", f"http://127.0.0.1:{SYNAPSE}{attack}").stdout
    check("M_MISSING_TOKEN" in direct, "Synapse itself takes the disguised path as its admin API", direct[:200])
    for port in (PUBLIC, LAN):
        for path in (attack, attack.replace("%2f", "%2F"), "/_synapse/admin/v1/register/..%2f..%2f..%2f..%2f_matrix/client/x",
                     "/_synapse/admin/v1/register/%2e%2e/%2e%2e/%2e%2e/%2e%2e/_matrix/client/x",
                     "/_synapse/admin/v1/register/../../../../_matrix/media/x", "/_synapse%2f..%2f_matrix/client/versions",
                     "/_matrix/client/..%2f..%2f_synapse/admin/v1/register", "/_matrix/client/../../_synapse/admin/v1/register",
                     "/_matrix/client/%2e%2e%2f%2e%2e%2f_synapse/admin/v1/register", "/_matrix/client/..%5c..%5c_synapse/admin/v1/register",
                     "/_matrix/client//versions", "//_matrix/client/versions", "/_matrix/client/./versions", "/x/../_matrix/client/versions",
                     "/_matrix%2fclient/versions", "/%5fmatrix/client/versions", "/livekit/jwt/..%2f..%2f_matrix/client/versions",
                     "/livekit/sfu/rtc/..%2ftwirp/livekit.RoomService/ListRooms", "/livekit/sfu/rtc/../twirp/livekit.RoomService/ListRooms"):
            status, body = curl(path, port=port)
            check(status in (400, 404) and "nonce" not in body and "errcode" not in body and "versions" not in body,
                  f"{port} {path} stops at Caddy", (status, body[:200]))
    quote = lambda text: urllib.parse.quote(text, safe="")
    alias = f"/_matrix/client/v3/directory/room/{quote(f'#a/b//c:{NAME}')}"
    check(curl(alias, "-X", "PUT", data={"room_id": room}, token=token)[0] == 200 and room in curl(alias, token=token)[1],
          "a room alias with slashes works")
    state = f"/_matrix/client/v3/rooms/{quote(room)}/state/org.example.test/{quote('/a//b %$@!')}"
    check(curl(state, "-X", "PUT", data={"x": "y"}, token=token)[0] == 200 and curl(state, token=token) == (200, '{"x":"y"}'),
          "a state key with slashes works")
    old = json.loads(curl("/_matrix/client/v3/createRoom", data={"room_version": "3"}, token=token)[1])["room_id"]
    for n in range(40):  # a "/" is in about half of the event ids of room version 3
        event = json.loads(curl(f"/_matrix/client/v3/rooms/{quote(old)}/send/m.room.message/{n}", "-X", "PUT",
                                data={"msgtype": "m.text", "body": "x"}, token=token)[1])["event_id"]
        if "/" in event:
            break
    check("/" in event and curl(f"/_matrix/client/v3/rooms/{quote(old)}/event/{quote(event)}", token=token)[0] == 200,
          "an event id with a slash works", event)


def big_bodies(base, token):
    big, huge = base / "big", base / "huge"
    big.write_bytes(os.urandom(3 << 20))
    huge.write_bytes(bytes(90 << 20))
    send = lambda path, file, *args, token=None: curl(path, "--data-binary", f"@{file}", "-H", "Expect:", *args, token=token)
    for path in ("/_matrix/client/v3/login", "/_matrix/media/v3/upload", "/livekit/jwt/sfu/get"):
        status, body = send(path, big)
        check(status == 413, f"3 MiB to {path} without signing in is refused", (status, body[:200]))
    check(send("/_matrix/client/v3/login", big, token=token)[0] == 413, "3 MiB is too much for anything but an upload")
    started = time.time()
    status, _ = send("/_matrix/media/v3/upload", huge, "--limit-rate", "10M", token="x")
    check(status in (0, 401) and time.time() - started < 5, "a large upload with a wrong token is not read", (status, time.time() - started))
    check(send("/_matrix/media/v3/upload", big, token=token)[0] == 200, "3 MiB upload")
    status, body = json.loads(curl("/_matrix/media/v1/create", "-X", "POST", token=token)[1])["content_uri"].removeprefix("mxc://"), ""
    check(send(f"/_matrix/media/v3/upload/{status}", big, "-X", "PUT", token=token)[0] == 200, "3 MiB upload in two steps")
    big.write_bytes(bytes(18 << 20))
    status, body = send("/_matrix/media/v3/upload", big, token=token)
    check(status == 403 and "M_USER_LIMIT_EXCEEDED" in body, "the upload quota", (status, body[:200]))


def sign_in_limits(stack):
    source = "from synapse.rest.client.login import LoginRestServlet as L; print(*(p.pattern for p in L.PATTERNS))"
    pattern = run("podman", "exec", f"{P}-synapse", "python", "-c", source).stdout.strip()
    versions = re.fullmatch(r"\^/_matrix/client/\((.*)\)/login\$", pattern).group(1).split("|")
    check("unstable" in versions, f"Synapse signs people in under {versions}")
    stack.fresh_limits()
    for version in versions:
        status, _ = curl(f"/_matrix/client/{version}/login", data={"type": "m.login.password", "password": "wrong", "user": version[:2]})
        log = run("podman", "exec", f"{P}-caddy", "cat", "/logs/login.log").stdout
        check(status == 403 and f"/_matrix/client/{version}/login" in log, f"a refused sign-in under {version} is in the login log", status)

    def attempt(address, password):  # past Caddy, which would put in the real address
        return int(run("curl", "-s", "-o", "/dev/null", "-w", "%{http_code}", "-H", f"X-Forwarded-For: {address}", "-d",
                       json.dumps({"type": "m.login.password", "password": password, "user": "ann"}),
                       f"http://127.0.0.1:{SYNAPSE}/_matrix/client/v3/login").stdout)
    codes = [attempt("203.0.113.1", "wrong") for _ in range(30)]
    check(codes.count(403) in range(8, 13) and codes[-1] == 429, "a stranger is slowed down", codes)
    check(attempt("198.51.100.7", "correct horse") == 200, "and does not lock the owner out")


def isolation():
    subject = lambda sni: run("openssl", "s_client", "-connect", f"127.0.0.1:{PUBLIC}",
                              *(("-servername", sni) if sni else ("-noservername",)), check=False, input="").stdout
    for label, sni, host in (("another site", "home.local", "home.local"), ("the Talk name, then another site", NAME, "home.local"),
                             ("a bare address", "", "127.0.0.1"), ("an unknown name", "other.example.net", "other.example.net")):
        status, body = curl("/", sni=sni, host=host)
        check(status == 0 and body == "", f"public port: {label} gets no answer", (status, body))
    for sni in ("home.local", "", "other.example.net"):
        shown = subject(sni)
        check("CN=invalid" in shown.replace(" ", "") and "home.local" not in shown,
              f"public port: the certificate for {sni or 'no name'} says nothing", shown[:300])
    shown = subject(NAME)
    check("BEGIN CERTIFICATE" in shown and "invalid" not in shown, "public port: the Talk name has its own certificate", shown[:300])
    check(curl("/", sni="home.local", host="home.local", port=LAN)[1] == "HOME ONLY", "the home site still works on the home port")
    for path in ("/", "/_synapse/admin/v1/register", "/_synapse/admin/v1/server_version", "/_synapse/metrics", "/health",
                 "/_synapse/client/", "/_matrix/federation/v1/version", "/_matrix/federation/v1/openid/userinfo",
                 "/_matrix/key/v2/server", "/.well-known/matrix/server", "/livekit/sfu/twirp/livekit.RoomService/ListRooms",
                 "/livekit/sfu/", "/livekit/jwt/healthz", "/livekit/jwt/sfu_webhook", "/_matrix/app/v1/ping",
                 "//_synapse/admin/v1/server_version", "/%5fsynapse/admin/v1/server_version"):
        for port in (PUBLIC, LAN):
            status, body = curl(path, port=port)
            check(status in (400, 404) and "server_version" not in body and "nonce" not in body, f"{port} {path} is {status}", (status, body))


# What a taken-over Synapse could do during a restore: put a link where root is about to write.
ATTACK = """
import os
print("ready", flush=True)
while True:
    try:
        os.rename("/data/.restore", "/data/.taken")
        os.symlink("%s", "/data/.restore")
    except OSError:
        pass
"""


# Runs talk-admin, and ends it at once before the first step that fits: as when the power goes there.
CUT = r"""
import os, re, runpy, sys
step = sys.argv.pop(1)
def watch(event, args):
    if event in ("os.link", "os.rename", "subprocess.Popen") and re.search(step, " ".join([event, *map(str, args)])):
        os._exit(99)
sys.addaudithook(watch)
sys.argv.pop(0)
runpy.run_path(sys.argv[0], run_name="__main__")
"""
CUTS = {  # the step before which it ends: does the restore that was cut off count?
    r"os\.link .*/old/": False,  # the old database has given up its name, the keys are still the old ones
    r"os\.rename \S*/\.restore-[^/ ]*/media_store ": False,  # the old media are away, the new ones not there yet
    r"ALTER DATABASE synapse_restore ": False,  # all is in place but the restored database's name
    r"DROP DATABASE IF EXISTS synapse_before": True}  # Synapse runs on the restored data


def cut_off(stack, archive, accounts):
    """The power goes in the middle of a restore, with a real PostgreSQL; then the same command again."""
    names = lambda: run("podman", "exec", f"{P}-postgres", "psql", "-U", "synapse", "-d", "postgres", "-qAtc",
                        "SELECT datname FROM pg_database WHERE NOT datistemplate AND datname <> 'postgres' ORDER BY 1").stdout.split()
    for step, counts in CUTS.items():
        done = run("podman", "unshare", sys.executable, "-c", CUT, step, SERVER / "bin/talk-admin", "restore", "--overwrite", archive,
                   env=stack.env, check=False, input="")
        check(done.returncode == 99 and "synapse_before" in names(), f"a restore cut off before {step}", (done.returncode, done.stderr, names()))
        run("podman", "kill", f"{P}-postgres")
        run("podman", "start", f"{P}-postgres")
        stack.wait(lambda: run("podman", "exec", f"{P}-postgres", "pg_isready", "-h", "127.0.0.1", "-U", "synapse",
                               check=False).returncode == 0, "postgres after the cut")
        done = stack.admin("restore", "--overwrite", archive)
        check(("it counts" if counts else "It is undone") in done.stdout, "the same command puts that in order first", done.stdout)
        stack.fresh_limits()
        check(accounts() == [200, 403], "and restores")
        safety = re.search(r"Safety copy.*: (\S+)", done.stdout).group(1)
        kept = [n for n in names() if n != "synapse"]
        check(len(kept) == counts and all(n.startswith("synapse_cut_off_") for n in kept), "no database is left that it did not name", kept)
        for name in kept:
            check(name in done.stdout, "it says where the old data is", done.stdout)
            check(run("podman", "exec", f"{P}-postgres", "psql", "-U", "synapse", "-d", name, "-qAtc",
                      f"SELECT count(*) FROM users WHERE name = '@carl:{NAME}'").stdout.strip() == "1", "and the old data is in it")
        stack.admin("restore", "--overwrite", safety)
        stack.fresh_limits()
        check(accounts() == ([200, 403] if counts else [200, 200]), "what it had after putting that in order was the " +
              ("restored" if counts else "old") + " data")


def restore_over(stack, base, archive, password):
    """restore --overwrite: safe from Synapse, can be undone, and undoes itself when it fails."""
    accounts = lambda: [login(user, password)[0] for user in ("ann", "carl")]
    code = re.search(r"Invite code: (\S+)", stack.admin("invite").stdout).group(1)
    check(register("carl", password, code)[0] == 200, "an account made after the backup")
    victim = base / "victim"
    victim.mkdir()
    run("podman", "exec", "-d", f"{P}-synapse", "python", "-c", ATTACK % victim)
    done = stack.admin("restore", "--overwrite", archive)
    check(not list(victim.iterdir()), "Synapse cannot make a restore write outside its folder", list(victim.iterdir()))
    safety = re.search(r"Safety copy.*: (\S+)", done.stdout).group(1)
    stack.fresh_limits()
    check(accounts() == [200, 403], "restore --overwrite replaces the accounts")
    stack.admin("restore", "--overwrite", safety)
    stack.fresh_limits()
    check(accounts() == [200, 200], "the safety copy brings them back")

    # A dump that is cut off, and one that this Synapse refuses because a newer one wrote it.
    damaged, newer = base / "damaged.tar", base / "newer.tar"
    version = lambda n: run("podman", "exec", f"{P}-postgres", "psql", "-U", "synapse", "-qc", f"UPDATE schema_compat_version SET compat_version = {n}")
    old = run("podman", "exec", f"{P}-postgres", "psql", "-U", "synapse", "-qAtc", "SELECT compat_version FROM schema_compat_version").stdout.strip()
    version(9999)
    stack.admin("backup", newer)
    version(old)
    with tarfile.open(archive) as source, tarfile.open(damaged, "w") as target:
        for item in source:
            data = source.extractfile(item).read() if item.isfile() else b""
            if item.name == "db.dump":
                item.size //= 2
            target.addfile(item, io.BytesIO(data[:item.size]))
    for file, why in ((damaged, "pg_restore"), (newer, "newer version")):
        done = stack.admin("restore", "--overwrite", file, ok=False)
        check(done.returncode and why in done.stderr and "runs as before" in done.stderr, f"{file.name} is refused", done.stderr)
        stack.fresh_limits()
        check(accounts() == [200, 200], "and the server still has its own accounts")
    cut_off(stack, archive, accounts)
    left = run("podman", "unshare", "ls", "-A", stack.state).stdout.split()
    check(not [n for n in left if n.startswith(".restore")], "nothing is left behind", left)


def main():
    base = Path(tempfile.mkdtemp(prefix=f"{P}-", dir=os.environ.get("TALK_TEST_DIR")))
    stacks = [Stack(base / "one", (971, 972, 973, 974)), Stack(base / "two", (961, 962, 963, 964))] if not (base / "one").mkdir() and not (base / "two").mkdir() else []
    one, two = stacks
    try:
        one.up()
        isolation()
        certificates(one)
        well_known = json.loads(curl("/.well-known/matrix/client")[1])
        check(well_known["m.homeserver"]["base_url"] == f"https://{NAME}", "well-known names the server")

        code = re.search(r"Invite code: (\S+)", one.admin("invite").stdout).group(1)
        revoked = re.search(r"Invite code: (\S+)", one.admin("invite").stdout).group(1)
        one.admin("revoke", revoked)
        # As Synapse itself made them for earlier versions of talk-admin.
        service = run("podman", "unshare", "cat", one.state / "secrets/admin_token").stdout.strip()
        tokens = f"http://127.0.0.1:{SYNAPSE}/_synapse/admin/v1/registration_tokens"
        run("curl", "-fsS", "-H", f"Authorization: Bearer {service}", "-d", '{"token": "-a.B~3_x-"}', f"{tokens}/new")
        one.admin("revoke", "-a.B~3_x-")
        check("-a.B~3_x-" not in one.admin("invites").stdout, "a code that starts with - can be revoked")
        password = "correct horse"
        check(register("eve", password, revoked)[0] == 401, "a revoked code is refused")
        status, ann = register("ann", password, code)
        check(status == 200, "register with an invite", ann)
        check(register("bob", password, code)[0] == 401, "a used code is refused")
        check(f"{code}  used" in one.admin("invites").stdout, "talk-admin invites shows it as used")
        taken_name(one, password)
        generated = re.search(r"only now\): (\S+)", one.admin("create-admin", "boss", "--generate").stdout).group(1)
        check(login("boss", generated)[0] == 200, "create-admin")
        generated = re.search(r"only now\): (\S+)", one.admin("reset-password", "boss", "--generate").stdout).group(1)
        status, body = login("boss", generated)
        check(status == 200, "reset-password")
        boss = json.loads(body)["access_token"]

        status, body = login("ann", password)
        token = json.loads(body)["access_token"]
        check(status == 200, "log in")
        photo = base / "photo"
        photo.write_bytes(JPEG)
        status, body = curl("/_matrix/media/v3/upload", "--data-binary", f"@{photo}", token=token)
        media = json.loads(body)["content_uri"].removeprefix("mxc://")
        download = lambda t: curl(f"/_matrix/client/v1/media/download/{media}", token=t)
        check(download(token) == (200, JPEG.decode("latin-1")), "upload and download media")

        room = json.loads(curl("/_matrix/client/v3/createRoom", data={}, token=token)[1])["room_id"]
        user = f"@ann:{NAME}"
        openid = json.loads(curl(f"/_matrix/client/v3/user/{user}/openid/request_token", data={}, token=token)[1])
        ask = lambda t: curl("/livekit/jwt/sfu/get", data={"room": room, "openid_token": t, "device_id": ann["device_id"]})
        status, body = ask(openid)
        check(status == 200 and json.loads(body)["url"] == f"wss://{NAME}/livekit/sfu", "a call token", (status, body))
        jwt = json.loads(body)["jwt"]
        check(curl(f"/livekit/sfu/rtc/validate?access_token={jwt}")[0] == 200, "LiveKit accepts it on the public port")
        check(curl("/livekit/sfu/rtc/validate?access_token=x")[0] == 401, "LiveKit refuses a wrong one")
        check(ask(openid | {"access_token": "x"})[0] == 401, "no call token for a wrong identity")
        service = re.search(r'as_token: "(\w+)"', run("podman", "unshare", "cat", one.state / "secrets/lkjwt.yaml").stdout).group(1)
        for who, path in (("boss", "/_synapse/admin/v2/users"), ("ann", "/_matrix/client/v3/account/whoami")):
            said = run("curl", "-sS", "-H", f"Authorization: Bearer {service}", f"http://127.0.0.1:{SYNAPSE}{path}?user_id=@{who}:{NAME}").stdout
            check("cannot masquerade" in said, f"lk-jwt-service cannot act as {who}", said[:200])
        # The caller names the server to ask. Nothing in the stack may reach one outside it.
        started = time.time()
        check(ask(openid | {"matrix_server_name": "matrix.org"})[0] >= 400, f"no call token for another server ({time.time() - started:.1f} s)")
        # An answer that is late proves nothing, so look at the routes too.
        routes = run("podman", "exec", f"{P}-synapse", "cat", "/proc/net/route").stdout
        check("Destination" in routes and not re.search(r"^\S+\s+00000000\s", routes, re.M), "the containers have no way out", routes)
        out = run("podman", "exec", f"{P}-synapse", "curl", "-sS", "--max-time", "5", "http://1.1.1.1/", check=False)
        check(out.returncode != 0, "the containers cannot call out", out.stdout[:80])

        powerless(one)
        people(one, token, boss)
        raw_paths(token, room)
        big_bodies(base, token)
        large_pictures(one, base, token)
        memory(one, "after the uploads")
        sign_in_limits(one)
        codes = [login("ann", "wrong")[0] for _ in range(12)]
        check(codes[0] == 403 and codes[-1] == 429, "password guessing is slowed down", codes)
        log = (one.state / "logs/login.log").read_text() if os.access(one.state / "logs/login.log", os.R_OK) else ""
        check('"status":403' in log and "openid" not in log and token not in log, "the login log has sign-ins only, and no tokens", log[:300])
        if os.environ.get("TALK_TEST_LOG"):
            shutil.copy(one.state / "logs/login.log", os.environ["TALK_TEST_LOG"])
        logs = "".join(run("podman", "logs", f"{P}-{p}").stdout + run("podman", "logs", f"{P}-{p}").stderr for p in PARTS)
        values = re.findall(r"[0-9a-f]{64}", run("podman", "unshare", "cat", *(one.state / "secrets").iterdir()).stdout)
        check(len(values) >= 6 and not [v for v in values if v in logs], "no secret in the container logs")
        memory(one, "at the end")

        archive = base / "talk.tar"
        one.admin("backup", archive)
        check(archive.stat().st_mode & 0o777 == 0o600, "the backup is private")
        refused = one.admin("restore", archive, ok=False)
        check("already has 3 account(s)" in refused.stderr and download(token)[0] == 200,
              "restore refuses a server with accounts", refused.stderr)
        one.down()
        two.up()
        (two.conf / "server-name").write_text("other.example.org")
        refused = two.admin("restore", archive, ok=False)
        check("this server is other.example.org" in refused.stderr, "restore refuses another server's backup", refused.stderr)
        (two.conf / "server-name").write_text(NAME)
        two.admin("restore", archive)
        two.wait_synapse()
        two.wait(lambda: curl("/_matrix/client/versions")[0] == 200, "the public port")
        status, body = login("ann", password)
        check(status == 200, "after restore, the same user logs in", body)
        check(download(json.loads(body)["access_token"]) == (200, JPEG.decode("latin-1")), "after restore, the media bytes match")
        owners = run("podman", "unshare", "find", two.state / "synapse", *(two.state / "secrets" / n for n in ("synapse.yaml", "lkjwt.yaml", "livekit.keys")),
                     "-printf", "%U:%G\n").stdout.split()
        check(set(owners) == {"961:962"}, "a restore gives the files to this machine's user", set(owners))
        check("used" in two.admin("invites").stdout, "after restore, talk-admin still works")
        memory(two, "after a restore")
        restore_over(two, base, archive, password)
        print("PASS")
    finally:
        if os.environ.get("TALK_TEST_KEEP"):
            sys.exit(f"kept: {base}")
        one.down()
        two.down()
        shutil.rmtree(base, ignore_errors=True)


if __name__ == "__main__":
    main()
