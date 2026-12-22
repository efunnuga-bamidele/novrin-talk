#!/usr/bin/env python3
"""install.sh for real, on a stand-in for the home server: a rootless container with systemd, firewalld,
Caddy and a Podman of its own. Checks what the Talk containers can reach on that machine and beyond it.

Needs podman. Publishes nothing, and removes its container at the end. The images come from this user's Podman.
"""
import json
import os
import re
import subprocess
import tempfile
import time
from pathlib import Path

SERVER = Path(__file__).resolve().parents[1]
BOX, IMAGE, NAME = "novrin-talk-test-host", "localhost/novrin-talk-test-host", "talk.example.org"
GATEWAY, LAN = "10.189.40.1", "192.0.2.10"

SETUP = r"""
set -e
cp -r /server /root/server
# No ACME server here, so Caddy's own CA; lk-jwt-service is told not to check it. All else is as installed.
python3 - <<'PY'
import re
p = "/root/server/render.py"; s = open(p).read()
s = re.sub(r'"ISSUER": ".*",', '"ISSUER": "issuer internal",', s)
s = s.replace('@SUBNET@.1",', '@SUBNET@.1\\nEnvironment=LIVEKIT_INSECURE_SKIP_VERIFY_TLS=YES_I_KNOW_WHAT_I_AM_DOING",', 1)
open(p, "w").write(s)
PY
ip link add lan0 type dummy; ip addr add 192.0.2.10/24 dev lan0; ip link set lan0 up
printf '{\n\tlocal_certs\n\tskip_install_trust\n}\nimport Caddyfile.d/*.caddyfile\nhome.local {\n\trespond "HOME ONLY"\n}\n' >/etc/caddy/Caddyfile
# Zones like Novrin's: unknown networks are dropped by default, the home network is quite open.
echo '<zone target="DROP"><short>p</short></zone>' >/etc/firewalld/zones/novrin-public.xml
device=$(ip -4 route show default | sed 's/.* dev \([^ ]*\).*/\1/')
echo '<zone><short>h</short><interface name="'"$device"'"/><port protocol="tcp" port="1025-65535"/><port protocol="udp" port="1025-65535"/></zone>' >/etc/firewalld/zones/novrin-home.xml
sed -i 's/^DefaultZone=.*/DefaultZone=novrin-public/' /etc/firewalld/firewalld.conf
systemctl restart firewalld
systemctl start caddy
systemd-run -q --unit=other python3 -m http.server 9999
"""


def podman(*args, must=True, **kw):
    done = subprocess.run(["podman", *map(str, args)], text=True, capture_output=True, **kw)
    if must and done.returncode:
        raise SystemExit(f"FAIL: podman {' '.join(map(str, args[:5]))[:200]}: {(done.stdout + done.stderr).strip()[-1500:]}")
    return done


def host(script, must=True):
    return podman("exec", "-i", BOX, "bash", "-c", script, must=must).stdout


def inside(url, *args):
    """The body, or '' when refused, asked for from inside the Synapse container."""
    return podman("exec", BOX, "podman", "exec", "novrin-talk-synapse", "curl", "-sk", "--max-time", "4", *args, url, must=False).stdout


def check(ok, text, detail=""):
    if not ok:
        raise SystemExit(f"FAIL: {text} {detail}")
    print(f"ok: {text}", flush=True)


def matrix(path, data, token=""):
    return json.loads(host(f"curl -sS -H 'Authorization: Bearer {token}' -d '{json.dumps(data)}' http://127.0.0.1:{path}"))


def main():
    images = re.findall(r"^Image=(\S+)$", "\n".join(p.read_text() for p in (SERVER / "quadlets").glob("*.container")), re.M)
    for image in images:
        podman("image", "exists", image, must=False).returncode and podman("pull", "-q", image)
    podman("build", "-q", "-t", IMAGE, "-f", SERVER / "tests/host.Containerfile", SERVER / "tests")
    store = podman("info", "--format", "{{.Store.GraphRoot}}").stdout.strip()
    with tempfile.NamedTemporaryFile("w", suffix=".conf") as conf:
        conf.write('[storage]\ndriver = "overlay"\n[storage.options]\nadditionalimagestores = ["/images"]\n')
        conf.flush()
        os.chmod(conf.name, 0o644)
        try:
            podman("run", "-d", "--name", BOX, "--systemd=always", "--cap-add=NET_ADMIN,NET_RAW,SYS_ADMIN,SYS_PTRACE,SYS_RESOURCE,MKNOD,AUDIT_WRITE",
                   "--security-opt", "label=disable", "--security-opt", "seccomp=unconfined", "--security-opt", "unmask=ALL",
                   "--device", "/dev/fuse", "--tmpfs", "/tmp", "-v", "/var/lib/containers", "-v", f"{store}:/images:ro",
                   "-v", f"{conf.name}:/etc/containers/storage.conf:ro", "-v", f"{SERVER}:/server:ro", IMAGE, "/sbin/init")
            for _ in range(30):
                if host("systemctl is-system-running 2>/dev/null", must=False).strip() in ("running", "degraded"):
                    break
                time.sleep(1)
            host(SETUP)
            print(host(f"/root/server/install.sh --server-name {NAME} 2>&1").strip(), flush=True)
            probe()
            print("PASS")
        finally:
            if not os.environ.get("TALK_TEST_KEEP"):
                podman("rm", "-f", "-v", "-t", "3", BOX, must=False)


def probe():
    check(host("firewall-cmd --get-zone-of-source=10.189.40.0/24", must=False).strip() == "trusted",
          "Podman puts the containers in the trusted zone")
    others = [f"http://{GATEWAY}:9999/", f"http://{LAN}:9999/", f"https://{GATEWAY}:8443/", f"https://{GATEWAY}:8443/_matrix/client/versions",
              f"http://{GATEWAY}:80/", f"http://{GATEWAY}:2019/config/", "http://1.1.1.1/"]
    for url in others:
        check(inside(url, "-w", "%{http_code}") == "000", f"from a container, {url} is refused")
    check(inside("https://home.local/", "--resolve", f"home.local:443:{GATEWAY}") == "", "from a container, the home site is refused")
    ask = lambda path: inside(f"https://{NAME}{path}", "--resolve", f"{NAME}:443:{GATEWAY}", "-w", "%{http_code}")
    check("m.server" in ask("/.well-known/matrix/server"), "from a container, the Talk listener answers")
    check(ask("/_matrix/client/versions") == "404", "and has only what lk-jwt-service needs")
    status = host(f"curl -sk -o /dev/null -w '%{{http_code}}' --resolve {NAME}:8009:{LAN} https://{NAME}:8009/.well-known/matrix/server", must=False)
    check(status == "000", "that listener hangs up on everybody else", status)

    password = re.search(r"only now\): (\S+)", host("talk-admin create-admin boss --generate")).group(1)
    boss = matrix("13040/_matrix/client/v3/login", {"type": "m.login.password", "user": "boss", "password": password})
    room = matrix("13040/_matrix/client/v3/createRoom", {}, boss["access_token"])["room_id"]
    openid = matrix(f"13040/_matrix/client/v3/user/@boss:{NAME}/openid/request_token", {}, boss["access_token"])
    call = matrix("13041/sfu/get", {"room": room, "openid_token": openid, "device_id": boss["device_id"]})
    check("jwt" in call, "lk-jwt-service reaches Synapse and LiveKit through it", call)


if __name__ == "__main__":
    main()
