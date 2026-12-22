"""Quick checks: no containers and no root. The live checks are in e2e.py."""
import json
import os
import re
import stat
import subprocess
import tempfile
import unittest
from pathlib import Path

SERVER = Path(__file__).resolve().parents[1]
NAME = "talk.example.org"


def render(out, *extra, name=NAME):
    return subprocess.run(["python3", SERVER / "render.py", "--server-name", name, "--secrets", out / "secrets",
                           "--out", out / "out", *extra], capture_output=True, text=True)


class Render(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)
        done = render(self.dir)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.files = {p.relative_to(self.dir / "out").as_posix(): p.read_text()
                      for p in (self.dir / "out").rglob("*") if p.is_file()}
        self.caddy = re.sub(r"(?m)^\s*#.*", "", self.files["novrin-talk.caddyfile"])

    def test_no_placeholder_left(self):
        for name, text in self.files.items():
            self.assertNotRegex(text, r"@[A-Z_]+@", name)

    def test_secrets_stay_in_their_folder(self):
        secrets = sorted((self.dir / "secrets").iterdir())
        self.assertEqual(len(secrets), 4)
        for path in secrets:
            self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600, path)
            for value in re.findall(r"[0-9a-f]{64}|(?<=a_.{4} )[\w+/]{43}", path.read_text()):
                for name, text in self.files.items():
                    self.assertNotIn(value, text, name)

    def test_second_run_keeps_secrets(self):
        before = {p.name: p.read_bytes() for p in (self.dir / "secrets").iterdir()}
        self.assertEqual(render(self.dir).returncode, 0)
        self.assertEqual(before, {p.name: p.read_bytes() for p in (self.dir / "secrets").iterdir()})

    def test_bad_names_are_refused(self):
        for bad in ("", "localhost", "192.0.2.7", "Talk.example.org", "talk.example.org:8443", "a.b {", "a.b\nc.d", "-a.org"):
            with self.subTest(bad):
                self.assertNotEqual(render(self.dir, name=bad).returncode, 0)

    def test_homeserver(self):
        config = self.files["conf/synapse/homeserver.yaml"]
        for line in ("registration_requires_token: true", "federation_domain_whitelist: []", "max_upload_size: 100M",
                     "allow_guest_access: false", "url_preview_enabled: false", "enable_metrics: false", "    x_forwarded: true",
                     "      - names: [client, openid]"):
            self.assertIn(line, config.splitlines())

    def test_well_known(self):
        body = json.loads(re.search(r"respond `(\{\"m\.homeserver.*)`", self.caddy).group(1))
        self.assertEqual(body["m.homeserver"]["base_url"], f"https://{NAME}")
        self.assertEqual(body["org.matrix.msc4143.rtc_foci"],
                         [{"type": "livekit", "livekit_service_url": f"https://{NAME}/livekit/jwt"}])

    def test_public_paths(self):
        self.assertNotIn("/_synapse", self.caddy)
        public = self.caddy[self.caddy.index("(novrin_talk_public)"):self.caddy.index(f"https://{NAME}:443")]
        self.assertNotIn("federation", public)
        self.assertNotIn("twirp", public)

    def test_only_loopback_is_published(self):
        for name, text in self.files.items():
            for port in re.findall(r"^PublishPort=(.*)$", text, re.M):
                self.assertTrue(port.startswith("127.0.0.1:"), f"{name}: {port}")
        self.assertIn('bind_addresses: ["127.0.0.1"]', self.files["conf/livekit/livekit.yaml"])
        self.assertIn("Options=no_default_route=true", self.files["quadlets/novrin-talk.network"])


class Install(unittest.TestCase):
    """install.sh in a scratch folder, with stand-ins for the programs that would change the machine."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "root"
        self.bin = Path(tmp.name) / "bin"
        self.bin.mkdir()
        (self.root / "etc/caddy/Caddyfile.d").mkdir(parents=True)
        (self.root / "etc/caddy/Caddyfile").write_text("import Caddyfile.d/*.caddyfile\n")
        self.calls = Path(tmp.name) / "calls"
        for tool in ("podman", "caddy", "systemctl", "runuser", "firewall-cmd", "fail2ban-client", "ss", "chown",
                     "restorecon"):
            self.stub(tool, "")
        self.stub("systemctl", '[ "$1" = show ] && exit 0; [ "$1" = cat ] && exit 1; [ "$2 $3" = "-q fail2ban.service" ] && exit 1')
        self.stub("firewall-cmd", '[ "$1" = --list-ports ] && echo "1025-8000/tcp 7882/udp"; [ "$1" = --get-default-zone ] && echo home')
        # install(1) without the owner, which needs root; talk-admin is not run for real.
        self.stub("install", 'n=; for a; do shift; case $n in 1) n=; continue;; esac; case $a in -o|-g) n=1; continue;; esac; '
                  'set -- "$@" "$a"; done; /usr/bin/install "$@"; for last; do :; done; '
                  'case $last in */talk-admin) printf "#!/bin/sh\\n" >"$last";; esac')

    def stub(self, tool, body):
        path = self.bin / tool
        path.write_text(f'#!/bin/sh\necho "{tool} $*" >>"{self.calls}"\n{body}\nexit 0\n')
        path.chmod(0o755)

    def install(self, *args):
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}", TALK_ROOT=str(self.root))
        return subprocess.run([SERVER / "install.sh", *args], capture_output=True, text=True, env=env, input="")

    def tree(self):
        return {p.relative_to(self.root).as_posix(): p.read_bytes() for p in self.root.rglob("*") if p.is_file()}

    SITE = "etc/caddy/Caddyfile.d/novrin-talk.caddyfile"

    def test_name_is_required(self):
        self.assertNotEqual(self.install().returncode, 0)

    def test_dry_run_changes_nothing(self):
        before = self.tree()
        done = self.install("--server-name", NAME, "--dry-run")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(self.tree(), before)
        self.assertNotRegex(self.calls.read_text(), r"systemctl (start|restart|reload|daemon-reload)|--add-port|runuser")

    def test_install_again_rename_and_uninstall(self):
        done = self.install("--server-name", NAME)
        self.assertEqual(done.returncode, 0, done.stderr)
        first = self.tree()
        self.assertIn(self.SITE, first)
        self.assertEqual(first["etc/novrin-talk/firewall-ports"], b"home 8443/tcp\n")  # the others were open
        for name, data in first.items():
            if "/secrets/" in name:
                self.assertNotIn(data.decode().split('"')[-2] if '"' in data.decode() else data.decode(), done.stdout + done.stderr)
        self.assertEqual(self.install("--server-name", NAME).returncode, 0)
        self.assertEqual({n: d for n, d in self.tree().items() if "/secrets/" in n},
                         {n: d for n, d in first.items() if "/secrets/" in n})
        other = self.install("--server-name", "other.example.org")
        self.assertNotEqual(other.returncode, 0)
        self.assertIn("cannot be changed", other.stderr)
        self.assertEqual(self.install("--uninstall").returncode, 0)
        left = self.tree()
        self.assertNotIn(self.SITE, left)
        self.assertIn("var/lib/novrin-talk/secrets/synapse.yaml", left)
        self.assertFalse([n for n in left if "containers/systemd" in n])

    def test_refused_site_is_rolled_back(self):
        refusals = {"validate": ("runuser", "exit 1"),
                    "reload": ("systemctl", '[ "$1" = show ] && exit 0; [ "$1" = cat ] && exit 1; [ "$1 $2" = "reload caddy.service" ] && exit 1; [ "$2 $3" = "-q fail2ban.service" ] && exit 1')}
        for old in (None, "# the site before\n"):
            for step, (tool, body) in refusals.items():
                with self.subTest(step=step, old=old):
                    keep = (self.bin / tool).read_text()
                    site = self.root / self.SITE
                    site.unlink(missing_ok=True)
                    if old:
                        site.write_text(old)
                    self.stub(tool, body)
                    done = self.install("--server-name", NAME)
                    (self.bin / tool).write_text(keep)
                    self.assertNotEqual(done.returncode, 0)
                    self.assertIn("old configuration is back", done.stderr)
                    self.assertEqual(site.read_text() if site.exists() else None, old)


if __name__ == "__main__":
    unittest.main()
