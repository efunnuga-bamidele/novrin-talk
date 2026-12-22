# Novrin Talk server

Synapse, PostgreSQL, LiveKit and lk-jwt-service as Podman Quadlets, behind the machine's own Caddy.
About 300 MB of memory idle. `dev/` is a separate server for tests.

## Install

You need Podman 5 or later, a public DNS name that points to your router, and Caddy as a system service
with `local_certs` in its global options, as Novrin Server has. Without `local_certs` Caddy refuses the
Talk site, and `install.sh` puts the old configuration back.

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

LiveKit asks for the public address when it starts. If your provider changes the address, calls from
outside fail until `sudo systemctl restart novrin-talk-livekit`.

**At home**, devices use the same public name. Either the router supports NAT loopback (hairpin), or your
home DNS (AdGuard Home, say) answers the name with this machine's LAN address. Both work: Caddy also serves
the Talk site on its normal port 443, inside the home only.

## Manage

`talk-admin invites`, `revoke CODE`, `reset-password USER` (`--keep-devices` to not sign them out).
After failed sign-ins Synapse slows an account down (5 tries, then one per 100 seconds). If fail2ban runs,
10 refused sign-ins in 10 minutes ban an outside address for an hour.

## Backup, restore, move to another machine

```sh
sudo talk-admin backup /path/talk.tar     # accounts, messages, media and keys; mode 0600
sudo talk-admin restore /path/talk.tar    # refuses a server with accounts unless --overwrite
```

The file holds the server's keys: whoever has it can become this server. If Novrin Server's nightly backup
exists, `install.sh` adds a fresh archive to it (`/var/lib/novrin-server/novrin-talk/talk.tar`), which
takes as much disk space as the media again.

To move: back up, run `install.sh` with the **same name** on the new machine, restore there, then change
the router forwards. Turn the old one off first; two servers must not run under one name.

## Uninstall

`sudo server/install.sh --uninstall` removes everything but the data (`/var/lib/novrin-talk`) and
`/etc/novrin-talk`. `--delete-data` removes those too, after you type the name. Remove the router
forwards yourself.

## How it is closed off

- Only the paths in `templates/novrin-talk.caddyfile` answer; the rest is 404, `/_synapse/admin` included.
- Synapse, lk-jwt-service and LiveKit's API are published on 127.0.0.1 only. PostgreSQL is not published.
- The containers' network has no way out. lk-jwt-service looks up any server name a caller gives it, and
  this keeps it from reaching the internet or the home network.
- No HTTP/3 on 8443: SELinux does not let Caddy take 8443/udp, and Caddy would then not start.

Checked on the home server, 22 December 2026, read-only: Caddy runs `/usr/share/novrin-server/caddy/Caddyfile`
(not `/etc/caddy/Caddyfile`), which imports `/etc/novrin-server/caddy/*.caddyfile` and serves the home
dashboard on 443; 8443, 7881, 7882 and 13040-13042 are free, and 8443 is not in the app catalogue.

## Tests

```sh
python3 -m unittest server/tests/test_render.py   # quick, no containers
server/tests/e2e.py                               # everything in rootless containers, about a minute
```
