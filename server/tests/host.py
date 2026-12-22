#!/usr/bin/env python3
"""install.sh for real, on a stand-in for the home server: a rootless container with systemd, firewalld,
Caddy and a Podman of its own. Checks what the Talk containers can reach on that machine and beyond it, and
that another container app there never notices the install or the uninstall.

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
# Like Novrin's own: a default name, abort first, and a home site that hangs up on outside addresses.
cat >/etc/caddy/Caddyfile <<'CADDY'
{
	local_certs
	skip_install_trust
	default_sni home.local
	order abort first
}
import Caddyfile.d/*.caddyfile
home.local {
	@outside not remote_ip private_ranges
	abort @outside
	respond "HOME ONLY"
}
CADDY
# Zones like Novrin's: unknown networks are dropped by default, the home network is quite open.
echo '<zone target="DROP"><short>p</short></zone>' >/etc/firewalld/zones/novrin-public.xml
device=$(ip -4 route show default | sed 's/.* dev \([^ ]*\).*/\1/')
echo '<zone><short>h</short><interface name="'"$device"'"/><port protocol="tcp" port="1025-65535"/><port protocol="udp" port="1025-65535"/></zone>' >/etc/firewalld/zones/novrin-home.xml
sed -i 's/^DefaultZone=.*/DefaultZone=novrin-public/' /etc/firewalld/firewalld.conf
systemctl restart firewalld
install -d -m 0750 -o caddy -g caddy /var/log/caddy  # as on Novrin
printf '[DEFAULT]\nbanaction = firewallcmd-rich-rules\n' >/etc/fail2ban/jail.d/00-firewalld.local  # what Novrin's own action does too
systemctl start caddy fail2ban
# Stands in for the STUN servers: says that the home's public address is the one in /run/public.
cat >/root/stun.py <<'PY'
import socket, struct
s = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); s.bind(("127.0.0.1", 3478))
while True:
    ask, who = s.recvfrom(2048)
    ip = bytes(a ^ b for a, b in zip(socket.inet_aton(open("/run/public").read().strip()), ask[4:8]))
    s.sendto(struct.pack("!HH", 0x101, 12) + ask[4:20] + struct.pack("!HHBBH", 0x20, 8, 0, 1, 1) + ip, who)
PY
echo 192.0.2.200 >/run/public
systemd-run -q --unit=stun python3 /root/stun.py
for unit in livekit address; do
  mkdir -p /etc/systemd/system/novrin-talk-$unit.service.d
  printf '[Service]\nEnvironment=TALK_STUN=127.0.0.1:3478\n' >/etc/systemd/system/novrin-talk-$unit.service.d/test.conf
done
# Novrin Server's nightly backup and its alert: what matters here is which of them ran.
printf '[Unit]\nOnFailure=novrin-server-alert@%%n.service\n[Service]\nType=oneshot\nExecStart=/bin/sh -c "echo done >>/run/nightly"\n' >/etc/systemd/system/novrin-backup.service
printf '[Service]\nType=oneshot\nExecStart=/bin/sh -c "echo %%i >>/run/alerts"\n' >/etc/systemd/system/novrin-server-alert@.service
mkdir -p /var/lib/novrin-server
systemd-run -q --unit=other python3 -m http.server 9999
"""

# Another container app, used without a pause: by name, its way to this machine, and its published port.
# Like on Novrin, some rules are only in the running firewall: Podman's, a VPN interface and a ban.
NEIGHBOUR = r"""
set -e
image=$(sed -n 's/^Image=//p' /server/quadlets/novrin-talk-synapse.container)
podman network create --subnet 10.89.0.0/24 apps >/dev/null
podman run -d --name app --network apps -p 8123:8000 --entrypoint python3 $image -m http.server 8000 >/dev/null
podman run -d --name user --network apps --entrypoint sh $image -c 'sleep 2; get() { curl -s -o /dev/null --max-time 2 "$1"; }
  while :; do if get http://app:8000/ && get http://10.89.0.1:9999/; then echo fine; else echo CUT; fi; sleep 0.2; done' >/dev/null
sleep 2
systemd-run -q --unit=published bash -c 'while :; do if curl -s -o /dev/null --max-time 2 http://192.0.2.10:8123/; then echo fine; else echo CUT; fi; sleep 0.2; done >/run/published'
firewall-cmd -q --zone=trusted --add-interface=wg0
firewall-cmd -q --zone=novrin-home --add-rich-rule='rule family=ipv4 source address=203.0.113.9 reject'
sleep 4
"""
FIREWALL = "firewall-cmd --list-all-zones; firewall-cmd --list-all-policies"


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
            host(NEIGHBOUR)
            before = host(FIREWALL)
            print(install(), flush=True)
            probe()
            memory_limits()
            sign_in_log()
            outside()
            restores()
            nightly()
            own_users()
            updates()
            controls()
            new_address()
            print(host("/root/server/install.sh --uninstall 2>&1").strip(), flush=True)
            check(host(FIREWALL) == before, "after the uninstall the running firewall is as it was before the install")
            check(host("systemctl start novrin-backup; cat /run/nightly").split() == ["done"] * 3 and
                  not host("ls -d /etc/systemd/system/novrin-*/*talk* /etc/systemd/system/novrin-talk-*.service", must=False),
                  "and the nightly backup goes on without Talk")
            neighbour_unharmed()
            after_a_restart()
            print("PASS")
        finally:
            if not os.environ.get("TALK_TEST_KEEP"):
                podman("rm", "-f", "-v", "-t", "3", BOX, must=False)


def install():
    return host(f"/root/server/install.sh --server-name {NAME} 2>&1").strip()


def other_service():
    """What a Talk container gets from a service of this machine that is none of its business."""
    return inside(f"http://{GATEWAY}:9999/", "-o", "/dev/null", "-w", "%{http_code}")


def controls():
    """Without the policy the same request does get through, so it is the policy that refuses it."""
    host("firewall-cmd --policy=allow-host-ipv6 --list-rich-rules | grep 10.189.40.0/24 | while IFS= read -r rule; do "
         "firewall-cmd -q --policy=allow-host-ipv6 --remove-rich-rule=\"$rule\"; done")
    check(other_service() == "200", "control: without the policy a container does reach the other service")
    install()
    check(other_service() == "000", "installing again puts the policy back")


def restores():
    """talk-admin with the real services: a restore, its undoing, and a Synapse that will not start on the backup."""
    names = lambda: host("podman exec novrin-talk-postgres psql -U synapse -qAtc 'SELECT name FROM users ORDER BY name'").split()
    up = lambda: host("systemctl is-active novrin-talk-{postgres,synapse,livekit,lkjwt}", must=False).split() == ["active"] * 4
    version = lambda to: host(f"podman exec novrin-talk-postgres psql -U synapse -qc 'UPDATE schema_compat_version SET compat_version = {to}'")
    before = names()
    host("talk-admin backup /root/one.tar; talk-admin create-admin later --generate")
    safety = re.search(r"Safety copy.*: (\S+)", host("talk-admin restore --overwrite /root/one.tar")).group(1)
    check(names() == before and up(), "restore --overwrite, and all four services run")
    host(f"talk-admin restore --overwrite {safety}")
    check(len(names()) == len(before) + 1 and up(), "the safety copy undoes it")
    old = host("podman exec novrin-talk-postgres psql -U synapse -qAtc 'SELECT compat_version FROM schema_compat_version'").strip()
    version(9999)
    host("talk-admin backup /root/newer.tar")
    version(old)
    said = host("talk-admin restore --overwrite /root/newer.tar 2>&1", must=False)
    check("runs as before" in said and len(names()) == len(before) + 1 and up(), "a backup Synapse cannot start on: the old data is back", said[-600:])


def nightly():
    """The nightly backup makes a Talk archive first. When that fails the owner hears it, and the rest is still backed up."""
    file = "/var/lib/novrin-server/novrin-talk/talk.tar"
    alerts = lambda: host("sleep 1; cat /run/alerts", must=False).split()
    host("systemctl start novrin-backup")
    check(host(f"stat -c '%a %U' {file}").split() == ["600", "root"] and host("cat /run/nightly").split() == ["done"] and not alerts(),
          "the nightly backup has a Talk archive, and no alert", alerts())
    host(f"mount -t tmpfs -o size=1m none {os.path.dirname(file)}")
    done = podman("exec", BOX, "systemctl", "start", "novrin-backup", must=False)
    check(alerts() == ["novrin-talk-backup.service"], "no room for the archive: one alert, about Talk",
          (alerts(), host("journalctl -u novrin-talk-backup -n 5", must=False)))
    check(done.returncode == 0 and host("cat /run/nightly").split() == ["done"] * 2, "and the other apps are backed up all the same", done.stderr)
    host(f"umount {os.path.dirname(file)}; tar -tf {file} >/dev/null; systemctl reset-failed novrin-talk-backup")


def own_users():
    """The containers' own users: an update from the fixed ids of earlier versions, and a move to a machine with other ids."""
    names = lambda: host("podman exec novrin-talk-postgres psql -U synapse -qAtc 'SELECT name FROM users ORDER BY name'").split()
    ids = lambda: host("id -u novrin-talk; id -u novrin-talk-db").split()

    def theirs(text):
        talk, db = ids()
        folders = host("cd /var/lib/novrin-talk; find synapse secrets/{synapse.yaml,lkjwt.yaml,livekit.keys} -printf '%u:%g\\n' | sort -u; "
                       "find postgres -printf '%u:%g\\n' | sort -u").split()
        run = host("for c in synapse livekit lkjwt postgres; do stat -c %u /proc/$(podman inspect -f '{{.State.Pid}}' novrin-talk-$c); done").split()
        check(folders == ["novrin-talk:novrin-talk", "novrin-talk-db:novrin-talk-db"] and run == [talk] * 3 + [db], text, (folders, run, talk, db))
    theirs("the containers and their files belong to users of their own")
    people = names()
    host("""set -e; systemctl stop novrin-talk-{lkjwt,livekit,synapse,postgres}
cd /var/lib/novrin-talk; chown -R 991:991 synapse secrets/{synapse.yaml,lkjwt.yaml,livekit.keys}; chown -R 999:999 postgres
cd /etc/containers/systemd; sed -i 's/^User=.*/User=991:991/' novrin-talk-{synapse,livekit,lkjwt}.container
sed -i 's/^User=.*/User=999:999/' novrin-talk-postgres.container
userdel novrin-talk; userdel novrin-talk-db; rm /etc/sysusers.d/novrin-talk.conf
systemctl daemon-reload; systemctl start novrin-talk-{postgres,synapse,livekit,lkjwt}""")
    check(names() == people, "control: an install with the old ids runs")
    install()
    theirs("an update hands its files over")
    check(names() == people, "and it has its accounts")
    host("systemctl stop novrin-talk-{lkjwt,synapse,postgres}; chown 999:999 /var/lib/novrin-talk/postgres{,/base}; "
         "cd /var/lib/novrin-talk; ls -d $PWD/before-update/update-* | tail -n 1 >updating")
    install()
    theirs("one that was interrupted is finished by the next run")
    check(names() == people, "and it has its accounts")

    old = ids()
    host(f"talk-admin backup /root/move.tar; echo {NAME} | /root/server/install.sh --uninstall --delete-data")
    check(not host("getent passwd novrin-talk novrin-talk-db; getent group novrin-talk novrin-talk-db; ls /etc/sysusers.d/novrin-talk.conf", must=False),
          "--delete-data removes the users")
    host(f"useradd -r -u {old[0]} other-one; useradd -r -u {old[1]} other-two")
    install()
    check(not set(ids()) & set(old), "on the next machine the users have other ids", (old, ids()))
    host("talk-admin restore /root/move.tar")
    theirs("a restore there gives the files to its own users")
    check(names() == people, "and it has the accounts")


def updates():
    """The backup before an update: no update without it, and it brings the old data back."""
    state = lambda: host("cd /; find etc var/lib/novrin-talk/{secrets,synapse,before-update*} usr/local -type f -exec md5sum {} + | grep -v homeserver.pid | sort; "
                         "for s in postgres synapse livekit lkjwt; do systemctl show -p InvocationID --value novrin-talk-$s; done")
    host("cd /var/lib/novrin-talk; mkdir -p before-update; mv before-update kept; touch before-update")
    before = state()
    done = podman("exec", BOX, "/root/server/install.sh", "--server-name", NAME, must=False)
    check(done.returncode and "nothing was changed" in done.stderr and state() == before, "no backup: no update, and nothing is changed or restarted", done.stderr[-600:])
    host("cd /var/lib/novrin-talk; rm before-update; mv kept before-update")
    before = state()  # without the file that was in the way
    plan = host(f"/root/server/install.sh --server-name {NAME} --dry-run 2>&1")
    check(state() == before and "would make a backup" in plan, "a dry run changes and restarts nothing", plan[-600:])
    file = re.search(r"restore --overwrite (\S+/before-update/\S+)", install()).group(1)
    host("talk-admin create-admin after --generate")
    host(f"talk-admin restore --overwrite {file}")
    check("@after:" not in host("podman exec novrin-talk-postgres psql -U synapse -qAtc 'SELECT name FROM users'"), "the backup from before an update brings that state back")
    host("/root/server/install.sh --uninstall")
    check("Backup, read to its end" in install(), "after an uninstall, the kept data is backed up before a new install touches it")


def memory_limits():
    """systemd's limits hold for the containers themselves, not only for Podman's own process."""
    for name in ("postgres", "synapse", "livekit", "lkjwt"):
        show = lambda what: host(f"systemctl show -p {what} --value novrin-talk-{name}").strip()
        group, limit = show("ControlGroup"), show("MemoryMax")
        own = host(f"cat /proc/$(podman inspect -f '{{{{.State.Pid}}}}' novrin-talk-{name})/cgroup").strip()
        real = host(f"cat /sys/fs/cgroup{group}/memory.max").strip()
        check(group in own and limit == real != "max", f"{name} may use {int(real) >> 20} MiB", (group, limit, own, real))


def sign_in_log():
    mode = lambda: host("stat -c '%a %U' /var/log/caddy").strip()
    log = "/var/log/caddy/novrin-talk/novrin-talk-login.log"
    host(f"curl -sk --resolve {NAME}:8443:{LAN} -d '{{}}' https://{NAME}:8443/_matrix/client/v3/login")
    check(mode() == "750 caddy" and "/login" in host(f"cat {log}"), "Caddy's log folder is as before, and sign-ins are logged", mode())
    check(log in host("fail2ban-client status novrin-talk"), "fail2ban watches that log")
    host(f"mv {log} /var/log/caddy/ && rmdir /var/log/caddy/novrin-talk && chmod 755 /var/log/caddy")
    install()
    check(mode() == "750 caddy" and "/login" in host(f"cat {log}"), "after an older version, the mode is put back and the log moved", mode())


def outside():
    """What an address outside the home gets. Here a request to LAN also comes from there, which is no home address."""
    def get(address, port, name, path="/_matrix/client/versions"):
        return host(f"curl -sk --max-time 5 -w '%{{http_code}}' --resolve {name or 'x.y'}:{port}:{address} https://{name or address}:{port}{path}", must=False).strip()
    check(get("127.0.0.1", 443, NAME).endswith("200"), "at home, Talk answers on 443", get("127.0.0.1", 443, NAME))
    check(get(LAN, 443, NAME) == "000", "on 443 it hangs up on everybody outside", get(LAN, 443, NAME))
    check(get(LAN, 8443, NAME).endswith("200"), "and answers them on 8443", get(LAN, 8443, NAME))
    for port in (8443, 8009):
        for name in ("", "home.local", "other.example.net"):
            shown = host(f"openssl s_client -connect {LAN}:{port} {'-servername ' + name if name else '-noservername'} </dev/null 2>/dev/null "
                         "| openssl x509 -noout -subject -issuer -ext subjectAltName", must=False)
            check("invalid" in shown and NAME not in shown and "home.local" not in shown and get(LAN, port, name) == "000",
                  f"{port} with {name or 'no name'}: a certificate that says nothing, and no answer", (shown, get(LAN, port, name)))
    check(get("127.0.0.1", 443, "home.local", "/") == "HOME ONLY200", "the home site still works", get("127.0.0.1", 443, "home.local", "/"))

    rules = lambda: set(host("firewall-cmd --list-all-zones; firewall-cmd --list-all-policies").splitlines())
    before = rules()
    host("fail2ban-client set novrin-talk banip 203.0.113.50")
    for _ in range(20):
        banned = {tuple(re.findall(r'port="(\d+)" protocol="(\w+)"', r)[0]) for r in rules() - before if "203.0.113.50" in r}
        if len(banned) == 4:
            break
        time.sleep(1)
    check(banned == {("8443", "tcp"), ("8009", "tcp"), ("7881", "tcp"), ("7882", "udp")}, "a ban covers Talk's own ports and nothing else", banned)
    host("fail2ban-client set novrin-talk unbanip 203.0.113.50; sleep 3")
    check(rules() == before, "and goes away again", rules() ^ before)


def new_address():
    started = lambda: host("for s in livekit synapse lkjwt postgres; do systemctl show -p InvocationID --value novrin-talk-$s; done").split()
    look = lambda: host("systemctl start novrin-talk-address.service") or started()
    check(host("systemctl is-active novrin-talk-address.timer", must=False).strip() == "active", "the address timer runs")
    before = started()
    check(look() == before, "the same public address: nothing is restarted")
    host("echo 192.0.2.201 >/run/public")
    after = look()
    check(after[0] != before[0] and after[1:] == before[1:], "a new public address: LiveKit is restarted, and only LiveKit")
    check(look() == after, "and only once")
    host("until curl -s -o /dev/null http://127.0.0.1:13042/; do sleep 1; done")
    people = """python3 -c 'import runpy; print(runpy.run_path("/usr/local/libexec/novrin-talk-address")["people_in_calls"]())'"""
    check(host(people).strip() == "0", "LiveKit says how many people are in calls")


def neighbour_unharmed():
    used, published = host("podman logs user").split(), host("cat /run/published").split()
    check(len(used) > 50 and len(published) > 50 and "CUT" not in used + published,
          f"the other app worked all the time ({len(used)} and {len(published)} requests)", (used.count("CUT"), published.count("CUT")))


def after_a_restart():
    """firewalld loads the policy file when it starts. A reload stands in for that, and shows why install.sh does none."""
    install()
    host("firewall-cmd -q --reload; sleep 5")
    check("CUT" in host("podman logs --tail 3 user"), "control: a reload of firewalld does cut the other app off")
    host("podman network reload --all; sleep 5")
    check("CUT" not in host("podman logs --tail 3 user"), "and podman network reload --all brings it back")
    check("novrin-talk" in host("firewall-cmd --get-active-policies").split() and "10.189.40" not in
          host("firewall-cmd --policy=allow-host-ipv6 --list-rich-rules"), "firewalld has the policy from its file")
    check(other_service() == "000", "which refuses the other service just the same")
    host("/root/server/install.sh --uninstall")
    check("10.189.40" not in host(FIREWALL), "an uninstall takes the rules out of that one too")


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
    for _ in range(20):  # LiveKit takes a room only about 7 seconds after it started
        call = matrix("13041/sfu/get", {"room": room, "openid_token": openid, "device_id": boss["device_id"]})
        if "jwt" in call:
            break
        time.sleep(1)
    check("jwt" in call, "lk-jwt-service reaches Synapse and LiveKit through it", call)


if __name__ == "__main__":
    main()
