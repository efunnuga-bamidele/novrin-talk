#!/usr/bin/env bash
# Install, update or remove the Novrin Talk server on this machine. Run it with sudo.
#
# Usage: install.sh --server-name NAME [--zone ZONE] [--dry-run]
#        install.sh --uninstall [--delete-data] [--dry-run]
#
# NAME is the public DNS name. It becomes part of every account and can never be changed afterwards.
# Safe to run again: secrets and data are kept, and the files are written again.
# --zone: the firewalld zone that gets the ports, instead of the one your home network is in.
# With data here, it first makes a backup in /var/lib/novrin-talk/before-update and reads it; if that fails, nothing
# is changed. The newest 3 are kept. A new version can change the database for good: see "Update" in README.md.
# --dry-run prints every step and changes nothing. --uninstall keeps /var/lib/novrin-talk (messages,
# media, secrets) and the archive for the nightly backup; --delete-data removes those too, after you type
# the server name, and the users this script made. Copies in restic snapshots and elsewhere stay: it says how to remove them.
set -euo pipefail

HERE=$(cd -P "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=${TALK_ROOT:-} # the tests install into a scratch directory
STATE=$ROOT/var/lib/novrin-talk
CONF=$ROOT/etc/novrin-talk
UNITS=$ROOT/etc/containers/systemd
CADDY_LOGS=$ROOT/var/log/caddy
LOG=$CADDY_LOGS/novrin-talk/novrin-talk-login.log
JAIL=$ROOT/etc/fail2ban/jail.d/novrin-talk.local
FILTER=$ROOT/etc/fail2ban/filter.d/novrin-talk.conf
BACKUP_DROPIN=$ROOT/etc/systemd/system/novrin-backup.service.d/50-novrin-talk.conf
NIGHTLY=$ROOT/var/lib/novrin-server/novrin-talk # talk.tar, for the nightly backup
POLICY=$ROOT/etc/firewalld/policies/novrin-talk.xml
ADMIN=$ROOT/usr/local/bin/talk-admin
ADDRESS=$ROOT/usr/local/libexec/novrin-talk-address
TIMER=$ROOT/etc/systemd/system/novrin-talk-address
USERS=(novrin-talk novrin-talk-db) # Synapse and calls; PostgreSQL
SYSUSERS=$ROOT/etc/sysusers.d/novrin-talk.conf # those of them that this script made, and no others
SERVICES=(novrin-talk-postgres novrin-talk-synapse novrin-talk-livekit novrin-talk-lkjwt)
PORTS=(8443/tcp 7881/tcp 7882/udp)

UPDATES=$STATE/before-update
UPDATING=$STATE/updating # there while an install or update is not finished: the backup from before it, or nothing

die() { echo "install.sh: $*" >&2; exit 1; }
say() { echo "==> $*"; }
run() { # run a command, or print it with --dry-run
  if ((dry)); then printf '    would run:'; printf ' %q' "$@"; echo; else "$@"; fi
}
usage() { sed -n '4,5p' "$0" | cut -c3- >&2; exit 2; }

name='' zone='' dry=0 uninstall=0 delete=0
while (($#)); do
  case $1 in
    --server-name) [[ $# -ge 2 ]] || usage; name=$2; shift ;;
    --zone) [[ $# -ge 2 ]] || usage; zone=$2; shift ;;
    --dry-run) dry=1 ;;
    --uninstall) uninstall=1 ;;
    --delete-data) delete=1 ;;
    *) usage ;;
  esac
  shift
done
if ((uninstall)); then [[ -z $name$zone ]] || usage; else [[ -n $name && $delete == 0 ]] || usage; fi
((dry)) || [[ -n $ROOT || $EUID -eq 0 ]] || die "run it with sudo (or add --dry-run)"
installed=$(cat "$CONF/server-name" 2>/dev/null || true)

# The Caddyfile that the service really runs, and the folder of site files it imports.
caddyfile=$(systemctl show caddy.service -p ExecStart --value 2>/dev/null | sed -n 's/.*--config \([^ ;]*\).*/\1/p' | head -n 1)
case $caddyfile in
  /usr/share/novrin-server/*) sites=$ROOT/etc/novrin-server/caddy ;;
  *)
    caddyfile=${caddyfile:-/etc/caddy/Caddyfile}
    sites=$ROOT/etc/caddy/Caddyfile.d
    ((uninstall)) || grep -Eq '^import (/etc/caddy/)?Caddyfile\.d/\*\.caddyfile' "$ROOT$caddyfile" 2>/dev/null ||
      die "$caddyfile does not import Caddyfile.d/*.caddyfile; add that line first"
    ;;
esac
SITE=$sites/novrin-talk.caddyfile

caddy_check() { # as the caddy user: as root it would create root-owned log files that Caddy cannot open
  (
    env_file=$ROOT/var/lib/novrin-server/caddy.env
    if [[ -f $env_file ]]; then
      while IFS= read -r line; do [[ $line != [A-Za-z_]*=* ]] || export "${line?}"; done <"$env_file"
    fi
    runuser -u caddy -- caddy validate --config "$ROOT$caddyfile" --adapter caddyfile >/dev/null
  )
}

# Put the site file FILE in place ('' removes it) and load it. If Caddy does not accept it, put back
# what was there: a file Caddy cannot load would keep every other site down after the next restart.
activate_site() {
  local new=$1 old=''
  if [[ -f $SITE ]]; then old=$(mktemp); cp -p "$SITE" "$old"; fi
  mkdir -p "$sites"
  if [[ -n $new ]]; then install -m 0644 "$new" "$SITE"; else rm -f "$SITE"; fi
  if caddy_check && { ! systemctl is-active -q caddy.service || systemctl reload caddy.service; }; then
    [[ -z $old ]] || rm -f "$old"
    return 0
  fi
  if [[ -n $old ]]; then cp -p "$old" "$SITE"; rm -f "$old"; else rm -f "$SITE"; fi
  systemctl try-reload-or-restart caddy.service || true
  die "Caddy did not accept the Talk site, so the old configuration is back. See: journalctl -u caddy -n 30"
}

# The zone the home network is in. Not the default zone: on Novrin that is the one for strangers' Wi-Fi.
find_zone() {
  local device='' from="--zone"
  if [[ -z $zone ]]; then
    device=$(ip -4 route show default | awk '{m = 0; for (i = 1; i < NF; i++) { if ($i == "dev") d = $(i + 1); if ($i == "metric") m = $(i + 1) }
      if (best == "" || m + 0 < low) { best = d; low = m + 0 } } END { print best }')
    [[ -n $device ]] || die "this machine has no default route, so its home network is unknown. Name the zone with --zone"
    zone=$(firewall-cmd --get-zone-of-interface="$device" 2>/dev/null) || zone=$(firewall-cmd --get-default-zone)
    from="the zone of $device, which has the default route"
  fi
  case $zone in
    public | novrin-public | drop | block | external)
      die "firewalld zone $zone ($from) is for networks you do not trust, so no port is opened there. Connect to your home network, or name its zone with --zone" ;;
  esac
  [[ " $(firewall-cmd --get-zones) " == *" $zone "* ]] || die "firewalld has no zone $zone"
  echo "    Firewall zone: $zone ($from)"
}

port_open() { # PORT/PROTO [--permanent]: does the zone already let it in?
  local range low high
  for range in $(firewall-cmd ${2:+"$2"} --zone="$zone" --list-ports); do
    [[ ${range#*/} == "${1#*/}" ]] || continue
    low=${range%/*} high=${low#*-} low=${low%-*}
    ((${1%/*} < low || ${1%/*} > high)) || return 0
  done
  return 1
}

# The rules about the Talk containers that are in force now in the firewalld policy $1.
live_rules() { firewall-cmd --policy="$1" --list-rich-rules 2>/dev/null | grep -F "source address=\"$subnet\"" || true; }

# Make $1 (one rule a line, '' for none) the rules in force for the Talk containers. Never by reloading firewalld:
# a reload drops what others added only to the running firewall. Podman's entries for every container network are
# such, so all the other apps here would lose name lookups and the network; so are fail2ban's bans. But firewalld
# cannot take up a new policy while it runs. Until its next start loads novrin-talk.xml, the rules therefore go
# into allow-host-ipv6, firewalld's own policy with the same reach: from anywhere to this machine.
set_live_rules() {
  local want=$1 policy rule rules
  for policy in novrin-talk allow-host-ipv6; do
    firewall-cmd --get-active-policies | awk -v p="$policy" '/^[^ ]/ { on = ($1 == p) }
      on && /ingress-zones: ANY$/ { i = 1 } on && /egress-zones: HOST$/ { e = 1 } END { exit !(i && e) }' || continue
    rules=$(live_rules "$policy")
    while IFS= read -r rule; do
      [[ -z $rule ]] || grep -qxF -- "$rule" <<<"$rules" || firewall-cmd -q --policy="$policy" --add-rich-rule="$rule" || return 1
    done <<<"$want"
    while IFS= read -r rule; do
      [[ -z $rule ]] || grep -qxF -- "$rule" <<<"$want" || firewall-cmd -q --policy="$policy" --remove-rich-rule="$rule" || return 1
    done <<<"$rules"
    [[ $(live_rules "$policy" | sort) == "$(sort <<<"$want")" ]] || return 1
    [[ -n $want ]] || continue
    return 0
  done
  [[ -z $want ]]
}
policy_subnet() { sed -n 's/.*<source address="\([^"]*\)".*/\1/p' "$1" | head -n 1; }

# The sign-in log has its own folder in Caddy's, where SELinux lets Caddy write and fail2ban read. Earlier versions
# put the log straight into Caddy's folder and set that to 0755. Such a log there shows that this happened: move it,
# and take back what 0755 added to Novrin's 0750. Without one, the folder's mode is not this script's business.
tidy_caddy_logs() {
  local old
  [[ -f $CADDY_LOGS/novrin-talk-login.log ]] || return 0
  [[ $(stat -c %a "$CADDY_LOGS") != 755 ]] || run chmod 0750 "$CADDY_LOGS"
  [[ -d $(dirname "$LOG") ]] || run install -d -m 0750 -o caddy -g caddy "$(dirname "$LOG")"
  for old in "$CADDY_LOGS"/novrin-talk-login.log "$CADDY_LOGS"/novrin-talk-login-*; do
    [[ ! -f $old ]] || run mv -f -- "$old" "$(dirname "$LOG")/"
  done
}

made_user() { grep -qs "^u $1 " "$SYSUSERS"; }

user_ids() { # UID:GID of $1, which must be a system user that shares them with nobody
  local uid='' gid=''
  IFS=: read -r _ _ uid gid _ < <(getent passwd "$1") || die "there is no user $1"
  if ((uid < 1 || uid > 999 || gid < 1 || gid > 999)) || [[ $(getent passwd "$uid" | cut -d: -f1) != "$1" ||
    $(getent group "$gid" | cut -d: -f1) != "$1" ]]; then die "the user $1 is not a system user with ids of its own"; fi
  echo "$uid:$gid"
}

check_users() { # before anything is changed
  local user
  for user in "${USERS[@]}"; do
    if getent passwd "$user" >/dev/null; then user_ids "$user" >/dev/null
    elif ! made_user "$user" && getent group "$user" >/dev/null; then die "there is a group $user, but no such user"; fi
  done
}

make_users() { # systemd picks free ids. The line is written first, so no user of ours is ever without one
  local user missing=0
  for user in "${USERS[@]}"; do
    ! getent passwd "$user" >/dev/null || continue
    missing=1
    made_user "$user" || { install -d -m 0755 "$(dirname "$SYSUSERS")"; echo "u $user - \"Novrin Talk\"" >>"$SYSUSERS"; }
  done
  ((!missing)) || systemd-sysusers "$SYSUSERS"
}

delete_users() {
  local user
  [[ -f $SYSUSERS ]] || return 0
  for user in "${USERS[@]}"; do
    made_user "$user" || continue
    ! getent passwd "$user" >/dev/null || run userdel "$user" || { echo "    delete the user $user yourself" >&2; return 0; }
    ((dry)) || ! getent group "$user" >/dev/null || groupdel "$user"
  done
  run rm -f "$SYSUSERS"
}

delete_folder() { # one of this script's own folders, and never through a link
  case $1 in "$STATE" | "$CONF") ;; *) die "not a folder of Novrin Talk: $1" ;; esac
  [[ ! -L $1 ]] || die "$1 is a link. Look at it and delete it yourself"
  [[ ! -d $1 ]] || run rm -r --one-file-system --interactive=never -- "$1"
}

plan_folder() { # --dry-run: FOLDER...
  local f
  for f in "$@"; do [[ -d $f ]] || echo "    would make the folder $f"; done
}
plan_file() { # --dry-run: NEW TARGET [diff]
  if [[ ! -e $2 ]]; then echo "    would write (new): $2"
  elif [[ ! -r $2 ]]; then echo "    would write: $2 (only root can compare it)"
  elif cmp -s "$1" "$2"; then echo "    unchanged: $2"
  else echo "    would change: $2"; fi
  [[ ${3:-} != diff ]] || diff -u --label "$2 (now)" --label "$2 (new)" "$([[ -r $2 ]] && echo "$2" || echo /dev/null)" "$1" | sed 's/^/      /' || true
}

image_of() { sed -n 's/^Image=//p' "$1" 2>/dev/null || true; }

rollback() { # what to do when an update went wrong
  cat <<TEXT
The backup from before this update: $backup
To go back:
 1. Get the version of this server folder that you used before${old_images:+. It has these images:
$old_images
   }, and run its install.sh --server-name $name.
    Synapse cannot always run on a database that a newer version changed. If that run stops there, go on.
 2. sudo talk-admin restore --overwrite $backup
 3. Run the same install.sh once more.
What people sent, uploaded or changed since that backup is then lost on the server.
TEXT
}

finish() { # on every exit
  local code=$?
  [[ -z ${helper:-} ]] || podman rm -f -i -t 60 novrin-talk-postgres >/dev/null 2>&1 || true
  rm -rf "$work"
  ((code)) && [[ -n $backup ]] || return 0
  echo >&2
  if ((started)); then echo "The update did not finish. Fix the cause and run install.sh again, or go back." >&2; rollback >&2
  else echo "The update stopped before a new version ran, so the messages are as they were. Fix the cause and run install.sh again. A backup is in $backup" >&2; fi
}

# Before anything is changed. PostgreSQL must run for a backup; if it does not (after --uninstall, say), a container
# of the version that is here, or of the new one with the same major version, runs just for this.
backup_first() {
  local image earlier='' i
  if [[ -f $UPDATING ]]; then
    earlier=$(<"$UPDATING")
    [[ -n $earlier || -f $STATE/secrets/admin_token ]] || return 0 # the first install never finished: nobody has an account
  fi
  if [[ $(podman inspect -f '{{.State.Running}}' novrin-talk-postgres 2>/dev/null) != true ]]; then
    image=$(image_of "$UNITS/novrin-talk-postgres.container")
    helper=1
    podman run -d --rm --name novrin-talk-postgres --network none --cap-drop all --security-opt no-new-privileges \
      --user "$(stat -c %u:%g "$STATE/postgres")" --env-file "$STATE/secrets/postgres.env" \
      -v "$STATE/postgres:/var/lib/postgresql/data:Z" "${image:-$new_postgres}" >/dev/null || true
    for ((i = 0; i < 60; i++)); do
      ! podman exec novrin-talk-postgres pg_isready -q -h 127.0.0.1 -U synapse 2>/dev/null || break
      sleep 1
    done
  fi
  if backup=$(TALK_STATE=$STATE TALK_CONF=$CONF "$HERE/bin/talk-admin" before-update ${earlier:+--keep "$earlier"}) && [[ -n $backup ]]; then
    echo "    Backup, read to its end: $backup"
  elif [[ -n $earlier ]] && [[ -f $earlier ]]; then
    echo "    No new backup is possible, because the last update did not finish. The one from before it is used."
  else backup=''; die "the backup failed, so nothing was changed. The reason is above"; fi
  if [[ -n $helper ]]; then podman rm -f -i -t 60 novrin-talk-postgres >/dev/null; helper=''; fi
  # After an unfinished update, only the backup from before it fits the old version.
  if [[ -n $earlier && -f $earlier ]]; then backup=$earlier; fi
  echo "$backup" >"$UPDATING"
}

if ((uninstall)); then
  say "Remove Novrin Talk${installed:+ ($installed)}"
  if ((delete && !dry)); then
    [[ -n $installed ]] || die "no server name is recorded in $CONF; delete $STATE yourself"
    read -rp "This deletes every account, message and file, the server's keys, the safety copies and the nightly archive on this machine. It cannot be undone. Type $installed: " answer
    [[ $answer == "$installed" ]] || die "nothing was removed"
  fi
  say "Caddy: take the Talk site out"
  if ((dry)); then echo "    would remove: $SITE and reload Caddy"; elif [[ -f $SITE ]]; then activate_site ''; fi
  tidy_caddy_logs
  say "Services: ${SERVICES[*]}"
  [[ ! -f $TIMER.timer ]] || run systemctl disable --now novrin-talk-address.timer || true
  for s in "${SERVICES[@]}"; do run systemctl stop "$s.service" || true; done
  # It would otherwise count as started for ever, and the next install would find no network.
  run systemctl stop novrin-talk-network.service || true
  for s in "${SERVICES[@]}"; do run rm -f "$UNITS/$s.container"; done
  run rm -f "$UNITS/novrin-talk.network" "$BACKUP_DROPIN" "$ADMIN" "$ADDRESS" "$TIMER.service" "$TIMER.timer"
  run systemctl daemon-reload
  run podman network rm -f novrin-talk || true
  if [[ -f $JAIL ]]; then
    run rm -f "$JAIL" "$FILTER"
    run systemctl try-reload-or-restart fail2ban.service || true
  fi
  if [[ -f $POLICY ]]; then
    say "Firewall: take the containers' policy out"
    subnet=$(policy_subnet "$POLICY")
    run rm -f "$POLICY"
    if ((dry)); then echo "    would take its rules out of the running firewall, without a reload"
    elif ! set_live_rules ''; then echo "    some rules about $subnet stay until this machine restarts; they affect nothing else" >&2; fi
  fi
  if [[ -f $CONF/firewall-ports ]]; then
    say "Firewall: close the ports this script opened"
    while read -r zone port; do
      run firewall-cmd -q --permanent --zone="$zone" --remove-port="$port" || true
      run firewall-cmd -q --zone="$zone" --remove-port="$port" || true
    done <"$CONF/firewall-ports"
  fi
  if ((delete)); then
    say "Data: $STATE, $CONF, $NIGHTLY and the sign-in log"
    delete_folder "$STATE"
    run rm -f -- "$NIGHTLY/talk.tar" "$NIGHTLY/.talk.tar.partial" "$NIGHTLY/.talk.tar.db" "$LOG" "${LOG%.log}"-*
    [[ ! -d $(dirname "$LOG") ]] || run rmdir -- "$(dirname "$LOG")" || true
    [[ ! -d $NIGHTLY || -L $NIGHTLY ]] || run rmdir -- "$NIGHTLY" || true
    delete_folder "$CONF"
    delete_users
    cat <<TEXT

NOT deleted, because this script cannot reach it all: older copies of the messages, media and server keys in
 - the nightly backup's restic snapshots. In every restic repository, with its password at hand:
       restic rewrite --forget --exclude /var/lib/novrin-server/novrin-talk
       restic prune
   The first takes the Talk archive out of every snapshot and leaves the rest, the second frees the space.
 - every file made with "talk-admin backup", and wherever you copied one. Delete those yourself.
TEXT
  else
    run rm -f "$CONF/firewall-ports"
    [[ ! -f $NIGHTLY/talk.tar ]] || echo "Kept: $NIGHTLY/talk.tar, the last archive for the nightly backup. It has the messages and keys."
    echo "Kept: $STATE and $CONF, and the users the data belongs to. Running install.sh --server-name ${installed:-NAME} brings everything back."
  fi
  echo "Remove the router's port forwards yourself."
  exit 0
fi

say "Check"
for tool in podman caddy python3 openssl systemctl systemd-sysusers getent firewall-cmd firewall-offline-cmd ip; do
  command -v "$tool" >/dev/null || die "$tool is missing"
done
[[ -z $installed || $installed == "$name" ]] ||
  die "this server is $installed. The name is part of every account and cannot be changed"
firewall-cmd -q --state 2>/dev/null ||
  die "firewalld is not running. It keeps the Talk containers away from this machine's other services"
find_zone
check_users
backup='' old_images='' helper='' started=0
work=$(mktemp -d)
trap finish EXIT
# Also checks the name. The secrets made here are thrown away, and the ids are not used: the users may not exist yet.
python3 "$HERE/render.py" --set UID=1 --set GID=1 --set DB_UID=1 --set DB_GID=1 --server-name "$name" --secrets "$work/check-secrets" --out "$work/check"
if [[ -z $installed ]]; then
  busy=$(ss -Htuln | awk '{print $5}' | grep -E ':(8443|7881|7882|13040|13041|13042)$' || true)
  [[ -z $busy ]] || die "these addresses are already in use: ${busy//$'\n'/ }"
fi
echo "    Server name: $name   Caddyfile: $caddyfile   Talk site: $SITE"

new_postgres=$(image_of "$work/check/quadlets/novrin-talk-postgres.container")
for s in "${SERVICES[@]}"; do
  image=$(image_of "$UNITS/$s.container")
  old_images+=${image:+"      $image"$'\n'}
done
old_images=${old_images%$'\n'}
if [[ -f $STATE/postgres/PG_VERSION ]]; then
  has=$(<"$STATE/postgres/PG_VERSION") wants=${new_postgres#*postgres:} wants=${wants%%[.@-]*}
  [[ $has == "$wants" ]] || die "the database here is from PostgreSQL $has and this version brings PostgreSQL $wants, which cannot open it. Nothing was changed. Stay on the version you have. To move: talk-admin backup, install the new version on an empty machine under the same name, and restore there"
fi
if ((dry)) && [[ -f $STATE/postgres/PG_VERSION || (-n $installed && ! -x $STATE) ]]; then
  say "Backup, before anything else"
  echo "    would make a backup of accounts, messages, media and keys: $UPDATES/update-DATE-TIME.tar"
  echo "    would read it to its end, stop there if that fails or there is no room, and delete all but the newest 3 of these"
  echo "    would start PostgreSQL for it if it is not running, and note the backup in $UPDATING until the end"
elif [[ -f $STATE/postgres/PG_VERSION ]]; then
  say "Backup, before anything else"
  backup_first
fi

say "Files and secrets (existing secrets are kept; new ones are mode 0600)"
if ((dry)); then
  ids=()
  for user in "${USERS[@]}"; do
    if getent passwd "$user" >/dev/null; then ids+=("$(user_ids "$user")"); echo "    the user $user is there"
    else ids+=(NEW:NEW); echo "    would make the system user and group $user, and note it in $SYSUSERS"; fi
  done
  sed -i "s/^User=1:1$/User=${ids[0]}/" "$work"/check/quadlets/*.container
  sed -i "s/^User=.*/User=${ids[1]}/" "$work/check/quadlets/novrin-talk-postgres.container"
  plan_folder "$CONF" "$UNITS" "$(dirname "$ADMIN")" "$(dirname "$ADDRESS")" "$(dirname "$TIMER")"
  if [[ -d $STATE && ! -x $STATE ]]; then echo "    $STATE is there; only root can see what is missing in it, and that would be made"
  else
    plan_folder "$STATE" "$STATE"/{secrets,postgres,synapse}
    while IFS= read -r file; do
      [[ -e $STATE/secrets/$file ]] || echo "    would make the secret $STATE/secrets/$file"
    done < <(cd "$work/check-secrets" && find . -type f -printf '%P\n'; echo admin_token)
  fi
  echo "$name" >"$work/name"
  plan_file "$work/name" "$CONF/server-name"
  while IFS= read -r file; do plan_file "$work/check/conf/$file" "$CONF/$file"; done < <(cd "$work/check/conf" && find . -type f -printf '%P\n')
  [[ -f $CONF/refuse.key ]] || echo "    would make a certificate for unknown names: $CONF/refuse.key $CONF/refuse.crt"
  plan_file "$HERE/bin/talk-admin" "$ADMIN"
  plan_file "$HERE/bin/novrin-talk-address" "$ADDRESS"
  for file in "$HERE"/systemd/novrin-talk-address.*; do plan_file "$file" "$(dirname "$TIMER")/${file##*/}"; done
  for file in "$work"/check/quadlets/*; do plan_file "$file" "$UNITS/${file##*/}"; done
  tidy_caddy_logs
  if [[ -d $CADDY_LOGS && ! -x $CADDY_LOGS ]]; then echo "    would make $LOG and its folder if they are missing"
  else plan_folder "$CADDY_LOGS" "$(dirname "$LOG")"; [[ -f $LOG ]] || echo "    would make the empty log $LOG"; fi
  ! command -v restorecon >/dev/null || echo "    would set the SELinux labels of these files again"
else
  install -d -m 0755 "$CONF" "$UNITS" "$(dirname "$ADMIN")" "$(dirname "$ADDRESS")" "$(dirname "$TIMER")"
  echo "$name" >"$CONF/server-name"
  install -d -m 0700 "$STATE" "$STATE/secrets"
  [[ -n $backup || -f $STATE/postgres/PG_VERSION ]] || : >"$UPDATING"
  make_users
  talk=$(user_ids "${USERS[0]}") db=$(user_ids "${USERS[1]}")
  for folder in postgres synapse; do [[ ! -L $STATE/$folder ]] || die "$STATE/$folder is a link"; done
  # One that is there keeps its owner until the services are stopped, below.
  [[ -e $STATE/postgres ]] || install -d -m 0700 -o "${db%:*}" -g "${db#*:}" "$STATE/postgres"
  [[ -e $STATE/synapse ]] || install -d -m 0700 -o "${talk%:*}" -g "${talk#*:}" "$STATE/synapse"
  python3 "$HERE/render.py" --set "UID=${talk%:*}" --set "GID=${talk#*:}" --set "DB_UID=${db%:*}" --set "DB_GID=${db#*:}" --server-name "$name" --secrets "$STATE/secrets" --out "$work/new"
  cp -R "$work/new/conf/." "$CONF/"
  if [[ ! -f $CONF/refuse.key ]]; then # shown to clients that ask the public port for another name
    openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 -nodes -days 36500 -subj /CN=invalid \
      -addext subjectAltName=DNS:invalid -keyout "$CONF/refuse.key" -out "$CONF/refuse.crt" 2>/dev/null
    chown caddy:caddy "$CONF/refuse.key"
  fi
  install -m 0755 "$HERE/bin/talk-admin" "$ADMIN"
  install -m 0755 "$HERE/bin/novrin-talk-address" "$ADDRESS"
  install -m 0644 "$HERE"/systemd/novrin-talk-address.* "$(dirname "$TIMER")/"
  install -m 0644 "$work"/new/quadlets/* "$UNITS/"
  tidy_caddy_logs
  [[ -d $CADDY_LOGS ]] || install -d -m 0750 -o caddy -g caddy "$CADDY_LOGS"
  install -d -m 0750 -o caddy -g caddy "$(dirname "$LOG")"
  [[ -f $LOG ]] || install -m 0640 -o caddy -g caddy /dev/null "$LOG"
  ! command -v restorecon >/dev/null || restorecon -R "$CONF" "$STATE" "$UNITS" "$CADDY_LOGS" "$ADMIN" "$ADDRESS" "$TIMER".*
fi

# Before the containers start. The file is for firewalld's next start; the running firewall gets the same rules now.
say "Firewall: keep the containers away from this machine's other services (no reload, other apps are not touched)"
if ((dry)); then 
  plan_file "$work/check/novrin-talk-policy.xml" "$POLICY"
  echo "    would have these rules in the running firewall, for the containers' network only:"
  sed -n 's/^ *<rule/      <rule/p' "$work/check/novrin-talk-policy.xml"
else
  subnet=$(policy_subnet "$work/check/novrin-talk-policy.xml")
  [[ ! -f $POLICY ]] || cp -p "$POLICY" "$work/old-policy.xml"
  before=$(live_rules novrin-talk; live_rules allow-host-ipv6)
  install -D -m 0644 "$work/check/novrin-talk-policy.xml" "$POLICY"
  ! command -v restorecon >/dev/null || restorecon "$POLICY"
  if ! firewall-cmd -q --check-config || ! rules=$(firewall-offline-cmd --policy=novrin-talk --list-rich-rules) ||
    [[ -z $rules ]] || ! set_live_rules "$rules"; then
    if [[ -f $work/old-policy.xml ]]; then cp -p "$work/old-policy.xml" "$POLICY"; else rm -f "$POLICY"; fi
    set_live_rules "$before" || true
    die "firewalld did not accept the policy for the containers, so the firewall is as it was and nothing was started"
  fi
fi

say "Containers (the first start downloads about 600 MB)"
run systemctl daemon-reload
if ((dry)); then
  echo "    would download the images that are missing:"
  cat "$work"/check/quadlets/*.container | sed -n 's/^Image=/      /p'
  echo "    would give the data to ${USERS[*]}, with the services stopped, if it is not theirs"
else
  if [[ $(stat -c %u:%g "$STATE/postgres") != "$db" || $(stat -c %u:%g "$STATE/synapse") != "$talk" ]]; then
    echo "    The data goes to the users ${USERS[*]}. If this is interrupted, run install.sh again."
    for s in "${SERVICES[@]}"; do systemctl stop "$s.service" || die "$s does not stop, so the data was left alone"; done
    TALK_STATE=$STATE "$ADMIN" own "$talk" "$db"
  fi
  chown "$talk" "$STATE"/secrets/{synapse.yaml,lkjwt.yaml,livekit.keys} # the folder stays root's
fi
started=1
for s in "${SERVICES[@]}"; do run systemctl restart "$s.service"; done
run systemctl enable --now novrin-talk-address.timer
run "$ADMIN" setup

say "Caddy: validate the Talk site, then load it; undone at once if Caddy refuses it"
if ((dry)); then
  plan_folder "$sites"
  plan_file "$work/check/novrin-talk.caddyfile" "$SITE" diff
  echo "    would reload Caddy, which also serves your other sites; they stay up"
else activate_site "$work/new/novrin-talk.caddyfile"; fi

say "Firewall: ${PORTS[*]}"
for port in "${PORTS[@]}"; do
  missing=0
  for mode in --permanent ''; do
    ! port_open "$port" "$mode" || continue
    missing=1
    run firewall-cmd -q ${mode:+"$mode"} --zone="$zone" --add-port="$port"
  done
  if ((!missing)); then echo "    $port is already open in zone $zone"
  elif ((!dry)); then echo "$zone $port" >>"$CONF/firewall-ports"; fi
done

if systemctl is-active -q fail2ban.service; then
  say "fail2ban: ban addresses that keep failing to sign in"
  if ((dry)); then 
    plan_file "$HERE/fail2ban/novrin-talk.conf" "$FILTER"
    plan_file "$HERE/fail2ban/novrin-talk.local" "$JAIL"
    echo "    would reload fail2ban, which also has your other jails; if it refuses the files, they are taken out and it is restarted"
  else
    install -m 0644 "$HERE/fail2ban/novrin-talk.conf" "$FILTER"
    install -m 0644 "$HERE/fail2ban/novrin-talk.local" "$JAIL"
    if ! fail2ban-client -t >/dev/null || ! systemctl reload fail2ban.service; then
      rm -f "$JAIL" "$FILTER"
      systemctl try-reload-or-restart fail2ban.service || true
      echo "    fail2ban did not accept the jail, so it was taken out. Synapse's own limits still apply." >&2
    fi
  fi
fi

if systemctl cat novrin-backup.service >/dev/null 2>&1; then
  say "Nightly backup: put a Talk archive where the restic backup picks it up"
  if ((dry)); then echo "    would write: $BACKUP_DROPIN and run systemctl daemon-reload"; else
    install -d -m 0755 "$(dirname "$BACKUP_DROPIN")"
    printf '%s\n' '# Novrin Talk: a fresh archive before the nightly backup. A failure does not stop the backup.' \
      '[Service]' 'ExecStartPre=-/usr/bin/mkdir -p -m 0700 /var/lib/novrin-server/novrin-talk' \
      'ExecStartPre=-/usr/local/bin/talk-admin backup --replace /var/lib/novrin-server/novrin-talk/talk.tar' >"$BACKUP_DROPIN"
    systemctl daemon-reload
  fi
fi

if [[ -n $backup ]]; then
  echo
  rollback
fi
((dry)) || rm -f "$UPDATING"

cat <<TEXT

Router port forwards to this machine (nothing else):
    external 443/tcp   -> 8443/tcp   the app, sign-in and media. NOT to 443: that has your home sites
    external 7881/tcp  -> 7881/tcp   calls, when UDP is blocked
    external 7882/udp  -> 7882/udp   calls
Then: sudo talk-admin create-admin YOU, and sudo talk-admin invite for each person.
TEXT
