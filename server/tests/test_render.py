"""Quick checks: no containers and no root. The live checks are in e2e.py."""
import errno
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import tarfile
import tempfile
import unittest
from importlib.machinery import SourceFileLoader
from contextlib import redirect_stderr, redirect_stdout
from importlib.util import module_from_spec, spec_from_loader
from io import StringIO
from pathlib import Path
from unittest import mock
from xml.etree import ElementTree

SERVER = Path(__file__).resolve().parents[1]
NAME = "talk.example.org"


IDS = ("--set", "UID=971", "--set", "GID=972", "--set", "DB_UID=973", "--set", "DB_GID=974")
WATCH = []  # called with (event, args); an audit hook cannot be taken out again
sys.addaudithook(lambda event, args: WATCH and WATCH[0](event, args))


def load():
    loader = SourceFileLoader("talk_admin", str(SERVER / "bin/talk-admin"))
    module = module_from_spec(spec_from_loader("talk_admin", loader))
    loader.exec_module(module)
    return module


def render(out, *extra, name=NAME):
    return subprocess.run(["python3", SERVER / "render.py", "--server-name", name, "--secrets", out / "secrets",
                           "--out", out / "out", *IDS, *extra], capture_output=True, text=True)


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

    def test_call_service_cannot_act_as_users(self):
        """Also not after an update of a server, or from a backup, that still has the old registration."""
        path = self.dir / "secrets/lkjwt.yaml"
        new = path.read_text()
        self.assertIn("\nnamespaces: {}\n", new)
        old = new.replace("namespaces: {}\n", 'namespaces:\n  users:\n    - exclusive: false\n      regex: ".*"\n')
        path.write_text(old)
        self.assertEqual(render(self.dir).returncode, 0)
        self.assertEqual(path.read_text(), new)
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        path.write_text(old)
        talk_admin = SourceFileLoader("talk_admin", str(SERVER / "bin/talk-admin"))
        module = module_from_spec(spec_from_loader("talk_admin", talk_admin))
        talk_admin.exec_module(module)
        module.no_other_users(path)
        self.assertEqual(path.read_text(), new)

    def talk_admin(self, *args, answer=None):
        """What talk-admin asks Synapse for: [(method, path, body)]."""
        loader = SourceFileLoader("talk_admin", str(SERVER / "bin/talk-admin"))
        module, asked = module_from_spec(spec_from_loader("talk_admin", loader)), []
        loader.exec_module(module)
        module.SYSTEMD, module.server_name = False, lambda: NAME
        module.admin = lambda method, path, body=None: asked.append((method, path, body)) or answer or body
        old = os.umask(0)
        os.umask(old)
        try:
            with mock.patch("sys.argv", ["talk-admin", *args]), redirect_stdout(StringIO()):
                module.main()
        finally:
            os.umask(old)
        return asked

    def test_revoke_takes_any_code(self):
        for args in (["-aB3-x_"], ["--uses"], ["--", "-aB3-x_"], ["aB3-x_"]):
            with self.subTest(args):
                self.assertEqual(self.talk_admin("revoke", *args), [("DELETE", f"/v1/registration_tokens/{args[-1]}", None)])

    def test_new_codes_are_letters_and_digits(self):
        codes = [self.talk_admin("invite")[0][2].get("token", "") for _ in range(50)]
        self.assertEqual(len(set(codes)), 50)
        for code in codes:
            self.assertRegex(code, r"^[A-Za-z0-9]{16}$")

    def test_containers_have_no_capabilities(self):
        containers = {n: t.splitlines() for n, t in self.files.items() if n.endswith(".container")}
        self.assertEqual(len(containers), 4)
        for name, lines in containers.items():
            with self.subTest(name):
                self.assertIn("DropCapability=all", lines)
                self.assertIn("NoNewPrivileges=true", lines)
                self.assertIn("User=973:974" if "postgres" in name else "User=971:972", lines)
                self.assertFalse([l for l in lines if l.startswith("AddCapability")])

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

    def test_people_find_each_other_and_make_groups(self):
        config = self.files["conf/synapse/homeserver.yaml"]
        self.assertIn("\nuser_directory:\n  search_all_users: true\n", config)
        limits = {k: (float(rate), int(burst)) for k, rate, burst in
                  re.findall(r"(?m)^  (per_\w+): \{ per_second: ([\d.]+), burst_count: (\d+) \}$", config)}
        self.assertEqual(set(limits), {"per_room", "per_issuer", "per_user"})
        for key in ("per_room", "per_issuer"):  # a group of about 30 at once, but not a stream of invites
            self.assertTrue(30 <= limits[key][1] <= 50 and limits[key][0] <= 0.1, limits)
        self.assertTrue(limits["per_user"][1] <= 10 and limits["per_user"][0] <= 0.003, limits)

    def test_well_known(self):
        body = json.loads(re.search(r"respond `(\{\"m\.homeserver.*)`", self.caddy).group(1))
        self.assertEqual(body["m.homeserver"]["base_url"], f"https://{NAME}")
        self.assertEqual(body["org.matrix.msc4143.rtc_foci"],
                         [{"type": "livekit", "livekit_service_url": f"https://{NAME}/livekit/jwt"}])

    def test_public_paths(self):
        self.assertNotIn("/_synapse", self.caddy)
        public = self.caddy[self.caddy.index("(novrin_talk_public)"):self.caddy.index(f"https://{NAME}:8009")]
        self.assertNotIn("federation", public)
        self.assertNotIn("twirp", public)

    def test_only_loopback_is_published(self):
        for name, text in self.files.items():
            for port in re.findall(r"^PublishPort=(.*)$", text, re.M):
                self.assertTrue(port.startswith("127.0.0.1:"), f"{name}: {port}")
        self.assertIn('bind_addresses: ["127.0.0.1"]', self.files["conf/livekit/livekit.yaml"])
        self.assertIn("Options=no_default_route=true", self.files["quadlets/novrin-talk.network"])


    def test_firewall_policy(self):
        policy = ElementTree.fromstring(self.files["novrin-talk-policy.xml"])
        rules = [(int(r.get("priority")), r.find("source").get("address"), [e.tag for e in r][-1]) for r in policy.iter("rule")]
        self.assertEqual({source for _, source, _ in rules}, {"10.189.40.0/24"})
        self.assertEqual(max(rules)[2], "reject")
        self.assertLess(int(policy.get("priority")), 0)  # before the zones: Podman's networks are in "trusted"


class Backup(unittest.TestCase):
    """What a Synapse that was taken over, or just works on, does to its media folder during a backup."""

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.addCleanup(WATCH.clear)
        self.dir, self.module = Path(tmp.name), load()
        self.module.STATE, self.module.SECRETS = self.dir / "state", self.dir / "state/secrets"
        self.module.server_name = lambda: NAME
        self.media = self.dir / "state/synapse/media_store"
        self.file = self.media / "local_content/aa/one"
        self.file.parent.mkdir(parents=True)
        self.file.write_bytes(b"photo")
        self.module.SECRETS.mkdir()
        for name in self.module.SECRET_FILES:
            (self.module.SECRETS / name).write_text("ours")
        self.outside = self.dir / "outside"
        (self.outside / "aa").mkdir(parents=True)
        (self.outside / "aa/one").write_text("SECRET")
        self.during_dump = lambda: None

    def backup(self):
        self.module.postgres = lambda *_, stdout: (stdout.write(b"dump"), self.during_dump())
        with redirect_stderr(StringIO()) as said:
            self.module.write_archive(self.dir / "talk.tar")
        self.assertFalse((self.dir / "state/.backup").exists())
        with tarfile.open(self.dir / "talk.tar") as tar:
            self.assertFalse([i.name for i in tar if not (i.isfile() or i.isdir())])
            return {i.name.removeprefix("media_store/"): tar.extractfile(i).read() for i in tar
                    if i.isfile() and i.name.startswith("media_store/")}, said.getvalue()

    def test_links_are_left_out(self):
        (self.media / "file").symlink_to(self.outside / "aa/one")
        (self.media / "folder").symlink_to(self.outside)
        os.mkfifo(self.media / "fifo")
        found, said = self.backup()
        self.assertEqual(found, {"local_content/aa/one": b"photo"})
        self.assertIn("left out 3", said)

    def test_a_folder_swapped_for_a_link(self):
        for when in (("os.listdir", "os.scandir"), ("open",)):
            with self.subTest(when):
                folder, away = self.media / "local_content", self.media.parent / "away"

                def swap(event, args):
                    if event not in when:
                        return
                    name = os.readlink(f"/proc/self/fd/{args[0]}") if isinstance(args[0], int) else str(args[0])
                    if name.endswith("local_content"):
                        WATCH.clear()
                        folder.rename(away)
                        folder.symlink_to(self.outside)
                WATCH.append(swap)
                found, _ = self.backup()
                self.assertTrue(folder.is_symlink())  # the attack did happen
                self.assertNotIn(b"SECRET", found.values())
                folder.unlink()
                away.rename(folder)

    def test_media_deleted_or_added_during_the_dump(self):
        self.during_dump = lambda: (self.file.unlink(), (self.media / "new").write_bytes(b"later"))
        self.assertEqual(self.backup()[0], {"local_content/aa/one": b"photo", "new": b"later"})

    def test_media_that_changes_while_it_is_copied(self):
        for size in (2, 9):
            with self.subTest(size):
                self.file.write_bytes(b"photo")
                real = tarfile.TarFile.addfile

                def addfile(tar, info, file=None):
                    if info.name.endswith("aa/one"):
                        os.truncate(self.file, size)
                    return real(tar, info, file)
                with mock.patch.object(tarfile.TarFile, "addfile", addfile):
                    self.assertEqual(self.backup()[0], {"local_content/aa/one": b"photo"[:size].ljust(5, b"\0")})

    def before_update(self, *, reader="exit 0", free=1 << 40, keep=None):
        tool = self.dir / "podman"
        tool.write_text(f"#!/bin/sh\ncat >/dev/null\n{reader}\n")
        tool.chmod(0o755)
        self.module.postgres = lambda *_, stdout: stdout.write(b"dump")
        self.module.sql = lambda *_: "1000"
        with mock.patch.dict(os.environ, PATH=f"{self.dir}:{os.environ['PATH']}"), redirect_stdout(StringIO()) as said, \
                mock.patch.object(self.module.shutil, "disk_usage", lambda _: mock.Mock(free=free)):
            self.module.cmd_before_update(mock.Mock(keep=keep))
        return Path(said.getvalue().strip())

    def test_the_backup_before_an_update(self):
        folder = self.dir / "state/before-update"
        folder.mkdir()
        old = [folder / f"update-2026010{n}-000000.tar" for n in range(1, 6)]
        for path in (*old, folder / "mine.tar", folder / "update-holiday.tar"):
            path.write_text("x")
        for refused in ({"reader": "exit 1"}, {"free": 1 << 20}):
            with self.subTest(refused), self.assertRaises(SystemExit):
                self.before_update(**refused)
            self.assertEqual(len(list(folder.iterdir())), 7)  # none lost, no broken one left
        new = self.before_update(keep=old[0])
        self.assertEqual({p.name for p in folder.iterdir()}, {p.name for p in (old[0], *old[3:], new)} | {"mine.tar", "update-holiday.tar"})
        whole = new.read_bytes()
        new.write_bytes(whole[:len(whole) // 2])
        with mock.patch.dict(os.environ, PATH=f"{self.dir}:{os.environ['PATH']}"), self.assertRaises((SystemExit, tarfile.TarError)):
            self.module.check_archive(new)

    def test_setup_waits_for_the_user_directory(self):
        left = ["4", "1", "0"]
        self.module.sql = lambda _, text: left.pop(0) if "background_updates" in text else "0"
        with mock.patch.object(self.module.time, "sleep"):
            self.module.cmd_setup(None)
        self.assertEqual(left, [])

    def test_media_on_a_disk_of_its_own(self):
        with mock.patch("os.link", side_effect=OSError(errno.EXDEV, "")):
            self.assertEqual(self.backup()[0], {"local_content/aa/one": b"photo"})

    def test_data_changes_hands_and_can_be_resumed(self):
        """Links are not followed, and the folder itself goes last: it says whether everything is done."""
        (self.dir / "state/postgres").mkdir()
        (self.media / "link").symlink_to(self.outside / "aa/one")
        done, real = [], os.chown
        for fail in (True, False):
            def chown(name, uid, gid, *, dir_fd, follow_symlinks):
                self.assertFalse(follow_symlinks)
                done.append((name, uid, gid))
                if fail and name == "media_store":
                    raise KeyboardInterrupt
            top = lambda fd, uid, gid: done.append((os.readlink(f"/proc/self/fd/{fd}").rpartition("/")[2], uid, gid))
            with mock.patch("os.chown", chown), mock.patch("os.fchown", top), mock.patch("os.sync"):
                try:
                    self.module.cmd_own(mock.Mock(talk="971:972", db="973:974"))
                except KeyboardInterrupt:
                    self.assertNotIn("synapse", [d[0] for d in done])
                    done.clear()
        self.assertEqual(done[0], ("postgres", 973, 974))
        self.assertEqual(done[-1], ("synapse", 971, 972))
        self.assertEqual({d[0] for d in done}, {"postgres", "one", "aa", "local_content", "link", "media_store", "synapse"})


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
        # The backup is made with the talk-admin beside install.sh, so that one gets a stand-in.
        self.server = Path(tmp.name) / "server"
        shutil.copytree(SERVER, self.server, ignore=shutil.ignore_patterns("dev", "tests"))
        self.backup_does('mkdir -p "$TALK_STATE/before-update"; f=$TALK_STATE/before-update/update-20261222-010203.tar; echo tar >"$f"; echo "$f"')
        for tool in ("podman", "caddy", "systemctl", "runuser", "firewall-cmd", "fail2ban-client", "ss", "chown",
                     "restorecon"):
            self.stub(tool, "")
        self.stub("systemctl", '[ "$1" = show ] && exit 0; [ "$1" = cat ] && exit 1; [ "$2 $3" = "-q fail2ban.service" ] && exit 1')
        self.stub("ip", 'echo "default via 192.0.2.9 dev vpn0 metric 700"; echo "default via 192.0.2.1 dev wlan0 proto dhcp metric 600"')
        self.live = Path(tmp.name) / "live"  # the rules in the running firewall, a file for each policy
        self.live.mkdir()
        (self.live / "allow-host-ipv6").write_text(self.OTHER)
        self.policies = "allow-host-ipv6"
        self.firewall()
        self.stub("firewall-offline-cmd", f"echo '{self.RULES[0]}'; echo '{self.RULES[1]}'")
        # install(1) without the owner, which needs root; talk-admin is not run for real.
        self.stub("install", 'n=; for a; do shift; case $n in 1) n=; continue;; esac; case $a in -o|-g) n=1; continue;; esac; '
                  'set -- "$@" "$a"; done; /usr/bin/install "$@"; for last; do :; done; '
                  f'case $last in */talk-admin) printf "#!/bin/sh\\necho talk-admin \\$* >>{self.calls}\\n" >"$last";; esac')
        # The machine's users, and who owns the two data folders.
        self.users, self.owners = Path(tmp.name) / "users", Path(tmp.name) / "owners"
        self.users.write_text("systemd-network:x:991:991:\npolkitd:x:999:999:\n")
        self.owners.mkdir()
        self.own("971:972", "973:974")
        self.stub("getent", f'grep -E "^$2:|^[^:]*:x:([0-9]+:)?$2:" "{self.users}" | if [ $1 = group ]; then '
                  "awk -F: -v q=$2 '$1 == q || $4 == q {print $1\":x:\"$4\":\"}'; else awk -F: -v q=$2 '$1 == q || $3 == q'; fi | grep .; exit $?")
        self.stub("systemd-sysusers", f'grep -q "^u novrin-talk " "$1" && echo novrin-talk:x:971:972: >>"{self.users}"; '
                  f'grep -q "^u novrin-talk-db " "$1" && echo novrin-talk-db:x:973:974: >>"{self.users}"')
        self.stub("userdel", f'sed -i "/^$1:/d" "{self.users}"')
        self.stub("stat", f'[ "$2" != %u:%g ] || exec cat "{self.owners}/${{3##*/}}"; exec /usr/bin/stat "$@"')

    def backup_does(self, body):
        (self.server / "bin/talk-admin").write_text(f'#!/bin/sh\necho "backup-tool $*" >>"{self.calls}"\n{body}\n')

    def lived_in(self, version="16"):
        """An install with a database, running."""
        self.assertEqual(self.install("--server-name", NAME).returncode, 0)
        (self.root / "var/lib/novrin-talk/postgres/PG_VERSION").write_text(version + "\n")
        self.stub("podman", '[ "$1" != inspect ] || echo true')
        self.calls.write_text("")

    def everything(self):
        """Names, kinds, modes, times and contents, of folders too."""
        found = {}
        for path in (self.root, *self.root.rglob("*")):
            seen = path.lstat()
            found[path.relative_to(self.root).as_posix()] = (seen.st_mode, seen.st_mtime_ns, seen.st_ino,
                                                             path.read_bytes() if path.is_file() else None)
        return found

    CHANGES = r"systemctl (start|stop|restart|reload|enable|daemon-reload)|(add|remove)-(port|rich-rule)|runuser|podman (run|stop|rm)|chown|userdel|sysusers|backup-tool"

    def test_an_update_starts_with_a_backup(self):
        self.lived_in()
        done = self.install("--server-name", NAME)
        self.assertEqual(done.returncode, 0, done.stderr)
        calls = self.calls.read_text()
        self.assertLess(calls.index("backup-tool before-update"), re.search(self.CHANGES.replace("|backup-tool", ""), calls).start())
        file = self.root / "var/lib/novrin-talk/before-update/update-20261222-010203.tar"
        self.assertIn(f"sudo talk-admin restore --overwrite {file}\n", done.stdout)
        self.assertIn("lost on the server", done.stdout)
        self.assertFalse((self.root / "var/lib/novrin-talk/updating").exists())

    def test_an_update_stops_when_the_backup_fails(self):
        self.lived_in()
        for body in ("echo no room >&2; exit 1", "exit 0"):
            with self.subTest(body):
                self.backup_does(body)
                before = self.everything()
                self.calls.write_text("")
                done = self.install("--server-name", NAME)
                self.assertNotEqual(done.returncode, 0)
                self.assertIn("nothing was changed", done.stderr)
                self.assertEqual(self.everything(), before)
                self.assertNotRegex(self.calls.read_text().replace("backup-tool", ""), self.CHANGES.replace("|backup-tool", ""))

    def test_a_failed_update_says_how_to_go_back_and_can_be_finished(self):
        self.lived_in()
        self.stub("systemctl", '[ "$1" = show ] && exit 0; [ "$1 $2" = "restart novrin-talk-synapse.service" ] && exit 1')
        done = self.install("--server-name", NAME)
        self.assertNotEqual(done.returncode, 0)
        file = self.root / "var/lib/novrin-talk/before-update/update-20261222-010203.tar"
        self.assertIn(f"sudo talk-admin restore --overwrite {file}\n", done.stderr)
        self.stub("systemctl", '[ "$1" = show ] && exit 0; [ "$1" = cat ] && exit 1; [ "$2 $3" = "-q fail2ban.service" ] && exit 1')
        self.backup_does("exit 1")  # half an update may not be able to make one
        done = self.install("--server-name", NAME)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn(f"before-update --keep {file}", self.calls.read_text())
        self.assertIn(f"--overwrite {file}\n", done.stdout)

    def test_another_major_postgresql_is_refused(self):
        self.lived_in("15")
        before = self.everything()
        for extra in ((), ("--dry-run",)):
            done = self.install("--server-name", NAME, *extra)
            self.assertNotEqual(done.returncode, 0)
            self.assertIn("from PostgreSQL 15 and this version brings PostgreSQL 16", done.stderr)
            self.assertEqual(self.everything(), before)
        self.assertNotRegex(self.calls.read_text(), self.CHANGES)

    def own(self, talk, db):
        (self.owners / "synapse").write_text(talk)
        (self.owners / "postgres").write_text(db)

    def test_containers_get_users_of_their_own(self):
        self.assertEqual(self.install("--server-name", NAME, "--dry-run").returncode, 0)
        self.assertNotIn("novrin-talk", self.users.read_text())
        done = self.install("--server-name", NAME)
        self.assertEqual(done.returncode, 0, done.stderr)
        units = self.root / "etc/containers/systemd"
        for part, user in (("synapse", "971:972"), ("livekit", "971:972"), ("lkjwt", "971:972"), ("postgres", "973:974")):
            self.assertIn(f"\nUser={user}\n", (units / f"novrin-talk-{part}.container").read_text())
        self.assertNotIn("talk-admin own", self.calls.read_text())
        self.assertEqual(self.install("--uninstall").returncode, 0)
        self.assertIn("novrin-talk-db", self.users.read_text())
        self.assertEqual(self.install("--uninstall", "--delete-data", answer=NAME + "\n").returncode, 0)
        self.assertEqual(self.users.read_text(), "systemd-network:x:991:991:\npolkitd:x:999:999:\n")

    def test_users_that_were_there_stay(self):
        ours = self.users.read_text() + "novrin-talk:x:961:961:\n"
        self.users.write_text(ours)
        self.own("961:961", "973:974")
        self.assertEqual(self.install("--server-name", NAME).returncode, 0)
        self.assertEqual(self.install("--uninstall", "--delete-data", answer=NAME + "\n").returncode, 0)
        self.assertEqual(self.users.read_text(), ours)

    def test_unsuitable_users_are_refused(self):
        before = self.tree()
        for line in ("novrin-talk:x:1000:1000:", "novrin-talk:x:991:991:", "novrin-talk:x:0:0:"):
            with self.subTest(line):
                self.users.write_text("systemd-network:x:991:991:\n" + line + "\n")
                self.assertIn("ids of its own", self.install("--server-name", NAME).stderr)
                self.assertEqual(self.tree(), before)

    def test_an_older_install_changes_hands_while_stopped(self):
        self.assertEqual(self.install("--server-name", NAME).returncode, 0)
        self.own("991:991", "999:999")
        self.calls.write_text("")
        done = self.install("--server-name", NAME)
        self.assertEqual(done.returncode, 0, done.stderr)
        calls = self.calls.read_text()
        order = [calls.index(c) for c in ("systemctl stop novrin-talk-postgres", "systemctl stop novrin-talk-lkjwt",
                                          "talk-admin own 971:972 973:974", "systemctl restart novrin-talk-postgres")]
        self.assertEqual(order, sorted(order))

    def stub(self, tool, body):
        path = self.bin / tool
        path.write_text(f'#!/bin/sh\necho "{tool} $*" >>"{self.calls}"\n{body}\nexit 0\n')
        path.chmod(0o755)

    def firewall(self, home="novrin-home", ports="1025-8000/tcp 7882/udp"):
        """The default zone is the one for strangers' networks, as on Novrin."""
        self.stub("firewall-cmd", f"""case "$*" in
            *--get-default-zone) echo novrin-public;;
            *--get-zone-of-interface=wlan0) {f'echo {home}' if home else 'echo "no zone" >&2; exit 2'};;
            *--get-zone-of-interface=*) echo trusted;;
            *--get-zones) echo "block drop external home novrin-home novrin-public public trusted";;
            *--zone=home*--list-ports) ;;
            *--zone=novrin-home*--list-ports) echo "{ports}";;
            *--list-ports) echo "wrong zone" >&2; exit 1;;
            *--get-active-policies) for p in {self.policies}; do printf '%s\\n  ingress-zones: ANY\\n  egress-zones: HOST\\n' $p; done;;
            --policy=*--list-rich-rules) p=${{1#--policy=}}; cat "{self.live}/$p" 2>/dev/null;;
            *--add-rich-rule=*) p=${{2#--policy=}}; echo "${{3#--add-rich-rule=}}" >>"{self.live}/$p";;
            *--remove-rich-rule=*) f="{self.live}/${{2#--policy=}}"; grep -vxF "${{3#--remove-rich-rule=}}" "$f" >"$f.new"; mv "$f.new" "$f";;
            esac""")

    def install(self, *args, answer=""):
        env = dict(os.environ, PATH=f"{self.bin}:{os.environ['PATH']}", TALK_ROOT=str(self.root))
        return subprocess.run([self.server / "install.sh", *args], capture_output=True, text=True, env=env, input=answer)

    def tree(self):
        return {p.relative_to(self.root).as_posix(): p.read_bytes() for p in self.root.rglob("*") if p.is_file()}

    OTHER = 'rule family="ipv6" icmp-type name="redirect" accept\n'
    RULES = [f'rule priority="{n}" family="ipv4" source address="10.189.40.0/24" {what}' for n, what in ((-10, "accept"), (10, "reject"))]
    SITE = "etc/caddy/Caddyfile.d/novrin-talk.caddyfile"

    def test_name_is_required(self):
        self.assertNotEqual(self.install().returncode, 0)

    def test_dry_run_changes_nothing(self):
        for state in ("new", "installed"):
            with self.subTest(state):
                if state == "installed":
                    self.lived_in()
                    (self.root / self.SITE).write_text("an older site\n")
                before, live = self.everything(), (self.live / "allow-host-ipv6").read_text()
                self.calls.write_text("")
                done = self.install("--server-name", NAME, "--dry-run")
                self.assertEqual(done.returncode, 0, done.stderr)
                self.assertEqual(self.everything(), before)
                self.assertEqual((self.live / "allow-host-ipv6").read_text(), live)
                self.assertNotRegex(self.calls.read_text(), self.CHANGES)
                self.assertEqual("would make a backup" in done.stdout, state == "installed")
                self.assertEqual("-an older site" in done.stdout, state == "installed")

    def test_dry_run_names_all_that_a_real_run_makes(self):
        self.stub("systemctl", '[ "$1" = show ] && exit 0; exit 0')  # fail2ban runs, and there is a nightly backup
        (self.root / "etc/fail2ban/jail.d").mkdir(parents=True)
        (self.root / "etc/fail2ban/filter.d").mkdir()
        before = set(self.everything())
        said = self.install("--server-name", NAME, "--dry-run").stdout
        done = self.install("--server-name", NAME)
        self.assertEqual(done.returncode, 0, done.stderr)
        made = {n for n in set(self.everything()) - before if (self.root / n).is_file()}
        self.assertEqual([n for n in made if f"{self.root}/{n}" not in said and n != "etc/novrin-talk/firewall-ports"], [])
        for text in ("system user and group novrin-talk-db", "--add-port=8443/tcp", "reload Caddy, which also serves", "reload fail2ban, which also",
                     "systemctl restart novrin-talk-synapse", "+++ "):
            self.assertIn(text, said)

    def test_install_again_rename_and_uninstall(self):
        done = self.install("--server-name", NAME)
        self.assertEqual(done.returncode, 0, done.stderr)
        first = self.tree()
        self.assertIn(self.SITE, first)
        self.assertEqual(first["etc/novrin-talk/firewall-ports"], b"novrin-home 8443/tcp\n")  # the others were open
        self.assertIn("etc/firewalld/policies/novrin-talk.xml", first)
        calls = self.calls.read_text()
        self.assertLess(calls.index("--add-rich-rule="), calls.index("systemctl restart novrin-talk"))
        self.assertEqual((self.live / "allow-host-ipv6").read_text(), self.OTHER + "\n".join(self.RULES) + "\n")
        for name, data in first.items():
            if "/secrets/" in name:
                self.assertNotIn(data.decode().split('"')[-2] if '"' in data.decode() else data.decode(), done.stdout + done.stderr)
        self.assertEqual(self.install("--server-name", NAME).returncode, 0)
        self.assertEqual({n: d for n, d in self.tree().items() if "/secrets/" in n},
                         {n: d for n, d in first.items() if "/secrets/" in n})
        other = self.install("--server-name", "other.example.org")
        self.assertNotEqual(other.returncode, 0)
        self.assertIn("cannot be changed", other.stderr)
        self.assertEqual(self.calls.read_text().count("--add-rich-rule="), 2)  # not again when nothing changed
        self.assertEqual(self.install("--uninstall").returncode, 0)
        self.assertEqual((self.live / "allow-host-ipv6").read_text(), self.OTHER)
        self.assertNotRegex(self.calls.read_text(), r"firewall-cmd .*reload")  # it would cut off every other container app
        self.assertIn("systemctl stop novrin-talk-network.service", self.calls.read_text())
        left = self.tree()
        self.assertNotIn("etc/firewalld/policies/novrin-talk.xml", left)
        self.assertNotIn(self.SITE, left)
        self.assertIn("var/lib/novrin-talk/secrets/synapse.yaml", left)
        self.assertFalse([n for n in left if "containers/systemd" in n])

    def test_delete_data_leaves_nothing_here_and_says_what_is_left_elsewhere(self):
        self.assertEqual(self.install("--server-name", NAME).returncode, 0)
        nightly = self.root / "var/lib/novrin-server"
        (nightly / "novrin-talk").mkdir(parents=True)
        for name in ("novrin-talk/talk.tar", "novrin-talk/.talk.tar.partial", "novrin-talk/.talk.tar.db", "other-app.sql"):
            (nightly / name).write_text("data")
        (self.root / "var/log/caddy/novrin-talk/novrin-talk-login-2026-12-01.log").write_text("old sign-ins")
        before = self.tree()
        for answer in ("", "\n", "yes\n", "talk.example.com\n"):
            with self.subTest(answer):
                self.assertNotEqual(self.install("--uninstall", "--delete-data", answer=answer).returncode, 0)
                self.assertEqual(self.tree(), before)
        done = self.install("--uninstall", "--delete-data", answer=NAME + "\n")
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([n for n in self.tree() if "talk" in n], [])
        self.assertTrue((nightly / "other-app.sql").exists())
        self.assertFalse((nightly / "novrin-talk").exists())
        self.assertIn("NOT deleted", done.stdout)
        self.assertIn("restic rewrite --forget --exclude /var/lib/novrin-server/novrin-talk\n", done.stdout)

    def test_delete_data_does_not_follow_a_link(self):
        self.assertEqual(self.install("--server-name", NAME).returncode, 0)
        state, elsewhere = self.root / "var/lib/novrin-talk", self.root / "elsewhere"
        state.rename(elsewhere)
        state.symlink_to(elsewhere)
        done = self.install("--uninstall", "--delete-data", answer=NAME + "\n")
        self.assertIn("is a link", done.stderr)
        self.assertTrue((elsewhere / "secrets/synapse.yaml").exists())

    def caddy_logs(self, mode):
        logs = self.root / "var/log/caddy"
        logs.mkdir(parents=True, exist_ok=True)
        logs.chmod(mode)
        return logs, lambda: stat.S_IMODE(logs.stat().st_mode)

    def test_caddys_log_folder_keeps_its_mode(self):
        for mode in (0o750, 0o700, 0o755):
            with self.subTest(oct(mode)):
                logs, now = self.caddy_logs(mode)
                for args in (["--server-name", NAME], ["--server-name", NAME], ["--uninstall"]):
                    self.assertEqual(self.install(*args).returncode, 0)
                    self.assertEqual(now(), mode)
                self.assertEqual(stat.S_IMODE((logs / "novrin-talk").stat().st_mode), 0o750)

    def test_caddys_log_folder_is_private_when_it_is_new(self):
        self.assertEqual(self.install("--server-name", NAME).returncode, 0)
        self.assertEqual(stat.S_IMODE((self.root / "var/log/caddy").stat().st_mode), 0o750)

    def test_the_mode_an_older_install_changed_is_put_back(self):
        """Its sign-in log straight in Caddy's folder shows that it was there; it set 0755."""
        for args in (["--server-name", NAME], ["--uninstall"]):
            for mode, after in ((0o755, 0o750), (0o700, 0o700)):
                with self.subTest(args=args, mode=oct(mode)):
                    logs, now = self.caddy_logs(mode)
                    for name in ("novrin-talk-login.log", "novrin-talk-login-2026-12-01.log", "access.log"):
                        (logs / name).write_text(name)
                    dry = self.install(*args, "--dry-run")
                    self.assertEqual((dry.returncode, now()), (0, mode), dry.stderr)
                    self.assertTrue((logs / "novrin-talk-login.log").exists())
                    done = self.install(*args)
                    self.assertEqual((done.returncode, now()), (0, after), done.stderr)
                    self.assertEqual(sorted(p.name for p in logs.iterdir()), ["access.log", "novrin-talk"])
                    self.assertEqual((logs / "novrin-talk/novrin-talk-login.log").read_text(), "novrin-talk-login.log")
                    logs.chmod(0o755)  # by somebody else, later
                    self.assertEqual(self.install(*args).returncode, 0)
                    self.assertEqual(now(), 0o755)

    def test_policy_loaded_at_boot_is_changed_in_place(self):
        self.policies = "novrin-talk allow-host-ipv6"
        self.firewall()
        (self.live / "novrin-talk").write_text(self.RULES[0] + "\n" + self.RULES[1].replace("reject", "drop") + "\n")
        done = self.install("--server-name", NAME)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual((self.live / "novrin-talk").read_text().splitlines(), self.RULES)
        self.assertEqual((self.live / "allow-host-ipv6").read_text(), self.OTHER)

    def test_no_place_for_the_live_rules(self):
        self.policies = ""
        self.firewall()
        done = self.install("--server-name", NAME)
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("nothing was started", done.stderr)
        self.assertNotIn("systemctl restart novrin-talk", self.calls.read_text())

    def test_ports_already_open_are_left_alone(self):
        self.firewall(ports="1025-65535/tcp 1025-65535/udp")  # Novrin's home zone
        done = self.install("--server-name", NAME)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("Firewall zone: novrin-home", done.stdout)
        self.assertNotIn("--add-port", self.calls.read_text())

    def test_untrusted_zone_is_refused(self):
        before = self.tree()
        for home in ("public", "novrin-public", "drop", "block", "external", None):
            with self.subTest(home):
                self.firewall(home=home)
                done = self.install("--server-name", NAME)
                self.assertNotEqual(done.returncode, 0)
                self.assertIn("do not trust", done.stderr)
        for zone in ("public", "nonsense"):
            self.assertNotEqual(self.install("--server-name", NAME, "--zone", zone).returncode, 0)
        self.assertEqual(self.tree(), before)
        done = self.install("--server-name", NAME, "--zone", "home")
        self.assertEqual(done.returncode, 0, done.stderr)
        calls = self.calls.read_text()
        self.assertIn("--zone=home --add-port=8443/tcp", calls)
        self.assertNotIn("public --add-port", calls)

    def test_firewalld_is_required(self):
        self.stub("firewall-cmd", "exit 252")
        done = self.install("--server-name", NAME)
        self.assertNotEqual(done.returncode, 0)
        self.assertIn("firewalld is not running", done.stderr)

    def test_refused_policy_is_taken_out(self):
        script = (self.bin / "firewall-cmd").read_text()
        (self.bin / "firewall-cmd").write_text(script.replace('case "$*" in', 'case "$*" in *--check-config) exit 1;;', 1))
        done = self.install("--server-name", NAME)
        self.assertNotEqual(done.returncode, 0)
        self.assertNotIn("etc/firewalld/policies/novrin-talk.xml", self.tree())
        self.assertNotIn("systemctl restart novrin-talk", self.calls.read_text())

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
