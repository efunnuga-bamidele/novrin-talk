# Novrin Talk server

Synapse, PostgreSQL, LiveKit and lk-jwt-service as Podman Quadlets, behind the machine's own Caddy.
About 300 MB of memory idle. `dev/` is a separate server for tests.

## Install

You need Podman 5 or later with netavark 1.7 or later, a public DNS name that points to your router, Caddy as a system service, and
firewalld running. The ports are opened in the zone of the network that has the default route, never in
`public`, `novrin-public`, `drop`, `block` or `external`; `--zone` names another one.

**Nothing here reloads firewalld, and you should not either** (`firewall-cmd --reload`): Podman adds its networks
to the running firewall only, so after a reload every container app on the machine loses name lookups and the
network until `sudo podman network reload --all`. fail2ban's current bans are lost too. `install.sh` adds its
rules to the running firewall and, for the next start, to `/etc/firewalld/policies/novrin-talk.xml`. Until
that start they show up under firewalld's own policy `allow-host-ipv6`.

```sh
sudo server/install.sh --server-name talk.example.org --dry-run   # prints the steps, changes nothing
sudo server/install.sh --server-name talk.example.org
sudo talk-admin create-admin YOU          # asks for a password; --generate makes one
sudo talk-admin invite                    # one use, 7 days; --uses, --days
```

The name is part of every account and can never be changed. Run `install.sh` again with the same name to
update: secrets and data stay.

## Router forwards

| Outside | To this machine | For |
|---|---|---|
| 443/tcp | **8443**/tcp | the app, sign-in, media, certificates |
| 7881/tcp | 7881/tcp | calls when UDP is blocked |
| 7882/udp | 7882/udp | calls |

**Never forward to 443 on this machine.** Caddy picks a site by the name the client sends, so that would
offer the home-only sites to anyone. Port 8443 has only the Talk site and hangs up on any other name.
Port 80 is not needed. There is no TURN server: phones connect out to LiveKit's two ports, which works
from mobile networks. A network that allows only port 443 can chat but not call.

LiveKit asks for the public address only when it starts. `novrin-talk-address.timer` asks the same STUN
servers every 5 minutes and restarts LiveKit, and nothing else, when the address is a new one. While
somebody is in a call it waits, for half an hour at most.

**At home**, devices use the same public name. Either the router supports NAT loopback (hairpin), or your
home DNS (AdGuard Home, say) answers the name with this machine's LAN address. Both work: Caddy also serves
the Talk site on its normal port 443, inside the home only: there it hangs up on every address that is not
private, Tailscale's or in `NOVRIN_LAN6_PREFIXES`.

## Manage

`talk-admin invites`, `revoke CODE`, `reset-password USER` (`--keep-devices` to not sign them out).
Everybody with an account can find everybody else by name. One person can invite 40 people at once, then six a minute.
One address gets 10 sign-ins, then one a minute; an account takes 20 wrong passwords, then six a minute. If fail2ban runs,
10 refused sign-ins in 10 minutes ban an outside address for an hour, on Talk's own ports only.
Still, about 7 outside addresses that keep trying wrong passwords can block new sign-ins to an account whose name they
know, for as long as they go on. Devices that are already signed in keep working.
Whether a name is taken is told only after a code that works. The code is then held for that sign-up: choose another
name there. Somebody who closed it instead needs a new code.

## Update

Look first: `sudo server/install.sh --server-name NAME --dry-run` lists every file, port, restart and reload and changes
nothing. It does not check the Caddy configuration, because the Talk site is not in it yet; the real run does, and
takes the site out again if Caddy refuses it. Then run it without `--dry-run`.

It downloads the new images while everything still runs. Then, before it changes anything, it makes a backup in `/var/lib/novrin-talk/before-update/` and reads it to its end. If that
fails, or there is no room for it, it stops and nothing is changed. It keeps the newest 3 of its own and deletes no other
backup. Each takes as much space as the media.

**Going back.** A new version changes the database, and an older Synapse cannot always run on it. So going back means
the old version *and* the backup from before the update; what people sent, uploaded or changed since then is lost on the server.

1. Get the version of this folder that you used before and run its `install.sh --server-name NAME`. If it stops
   because Synapse does not start, go on.
2. `sudo talk-admin restore --overwrite /var/lib/novrin-talk/before-update/update-DATE-TIME.tar`
3. Run the same `install.sh` once more.

install.sh prints these steps with the file's name, also when an update fails. After an update that did not finish it names two
backups with their dates: the one from before that update, for going back, and a newer one that only the new version may be able to use. It refuses another major version of
PostgreSQL, which cannot open the old database: for that, back up, install on an empty machine and restore there.

## Backup, restore, move to another machine

```sh
sudo talk-admin backup /path/talk.tar     # accounts, messages, media and keys; mode 0600
sudo talk-admin restore /path/talk.tar    # refuses a server with accounts unless --overwrite
```

A restore stops Synapse and ends with it running on the restored data or, if anything goes wrong, on the old.
`--overwrite` first writes everything that is here now to `/var/lib/novrin-talk/before-restore/` and prints the
file's name; restoring that file with `--overwrite` undoes the restore. It takes as much space as the media.
Delete it when you no longer need it. If there is not enough room, it says so before it stops anything.

If the power goes during a restore, run the same command again: it first finishes or undoes the one that was cut off and
says which. Until then no backup is made. If Synapse may already have run on the restored data, it deletes neither side:
it names the folder and the database it kept, with the commands to delete them.

**A restore also brings back what you took away since the backup:** revoked invite codes work again, old passwords too, and
devices that were signed out, a stolen phone for example, are signed in again. Repeat it right after:

```sh
sudo talk-admin invites                   # which codes work; then: sudo talk-admin revoke CODE
sudo talk-admin reset-password USER       # a new password, and all their devices are signed out
```

A backup runs while people use the server. It takes only files from Synapse's own media folder: it follows no links,
and says so if it finds any.

The file holds the server's keys: whoever has it can become this server. If Novrin Server's nightly backup
exists, `install.sh` adds a fresh archive to it (`/var/lib/novrin-server/novrin-talk/talk.tar`), which
takes as much disk space as the media again, and for as long as the new one is being written, twice as much. If less than
that and 1 GiB is free, no new archive is made and the last one stays. If the archive fails, for that or any other reason, the other
apps are still backed up and Novrin Server sends its alert, "novrin-talk-backup.service failed". The reason:
`journalctl -u novrin-talk-backup`.

To move: back up, run `install.sh` with the **same name** on the new machine, restore there, then change
the router forwards. Turn the old one off first; two servers must not run under one name.

## Uninstall

`sudo server/install.sh --uninstall` removes everything but the data (`/var/lib/novrin-talk`) and
`/etc/novrin-talk`, and the last nightly archive. `--delete-data` removes those too, with the safety copies and
the sign-in log, and the two users if install.sh made them, after you type the name. It cannot reach older copies: they stay in the restic snapshots and in
every backup file you made. For the snapshots, in each restic repository:

```sh
restic rewrite --forget --exclude /var/lib/novrin-server/novrin-talk   # out of every snapshot; the rest stays
restic prune                                                           # frees the space
```

Remove the router forwards yourself.

## How it is closed off

- Only the paths in `templates/novrin-talk.caddyfile` answer; the rest is 404, `/_synapse/admin` included.
- All four containers run as a system user that nothing else uses, without any capability and without a way to
  gain one: PostgreSQL as `novrin-talk-db`, the others as `novrin-talk`. install.sh makes both, each machine picks
  the numbers, and a restore gives the files to the users of the machine it runs on. An update from a version with
  fixed numbers stops the services and hands the data over; if it is interrupted, run it again.
- Synapse, lk-jwt-service and LiveKit's API are published on 127.0.0.1 only. PostgreSQL is not published.
- The containers' network has no way out. lk-jwt-service looks up any server name a caller gives it, and
  this keeps it from reaching the internet or the home network. On this machine, the firewalld policy
  `novrin-talk` lets the containers reach name lookups and Caddy's port 8009, which has only the three
  paths lk-jwt-service needs, and nothing else. Port 8009 hangs up on everybody else.
- LiveKit is the exception: calls need the host's network. Somebody who took it over could reach the home network, the
  internet and every app on this machine that listens on 127.0.0.1 or trusts the home. It still has no capability,
  a read-only system, and sees none of Talk's files but its own two.
- Each service has a memory limit, so that Talk cannot take the machine's other apps down. The values are in one
  place, `DEFAULTS` in `render.py`; run `install.sh` again after a change.
- lk-jwt-service cannot act as a user. With its token somebody who took it over can still ask Synapse whether a
  user is in a room whose id they know, act as the powerless account `_lk_jwt_service`, and hand out call tokens.
  The price: it cannot look after a client's delayed "I left the call" event, so clients do that themselves.
- Bodies are limited to 2 MiB. Uploads may have 100 MB, after Synapse has accepted the token; each person
  may upload 5 GB a day and 50 GB in 30 days.
- No HTTP/3 on 8443: SELinux does not let Caddy take 8443/udp, and Caddy would then not start.

Checked on the home server, 22 December 2026, read-only: Caddy runs `/usr/share/novrin-server/caddy/Caddyfile`
(not `/etc/caddy/Caddyfile`), which imports `/etc/novrin-server/caddy/*.caddyfile` and serves the home
dashboard on 443; 8443, 8009, 7881, 7882 and 13040-13042 are free, and 8443 is not in the app catalogue.

## Tests

```sh
python3 -m unittest server/tests/test_render.py server/tests/test_address.py   # quick, no containers
server/tests/e2e.py                               # everything in rootless containers, about 3 minutes
server/tests/host.py                              # install.sh for real, in a container that stands in for the server, about 5 minutes; not in CI
```
