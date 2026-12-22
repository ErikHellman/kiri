#!/bin/bash
# A private ssh server for the tests of remote files: the sshd of the system,
# run by the current user on 127.0.0.1, with keys and settings of its own in
# one folder. It touches nothing in ~/.ssh and doesn't need Remote Login.
#
#   scripts/test-sshd.sh start <folder> [argument of sftp-server …]
#   scripts/test-sshd.sh stop <folder>
#
# `start` makes the folder with:
#   ssh_config     for `ssh -F`. Hosts: kiri-test, kiri-second (the same
#                  server under another name), kiri-locked (its key has the
#                  passphrase "honey comb"), kiri-behind (by way of
#                  kiri-locked, with the same key), kiri-once (ssh asks once
#                  for a secret), kiri-behind-once (by way of it), kiri-unknown (its host key is not
#                  known yet), kiri-changed (its host key is another one than
#                  before), kiri-nobody (nothing listens there)
#   files/         a folder for the test's files
#   secret/        a folder that only the made-up sudo can open
#   bin/sudo       a stand-in for sudo, first on the PATH of the server. Its
#                  password is "bees"
#   fake-ssh       a stand-in for ssh that first asks what a host with a
#                  password ("honey") and one-time codes ("123456") asks
#   sshd.pid
set -euo pipefail

command=${1:-}
folder=${2:-}
if [ -z "$command" ] || [ -z "$folder" ]; then
  echo "Usage: scripts/test-sshd.sh start|stop <folder>" >&2
  exit 2
fi
shift 2

if [ "$command" = stop ]; then
  if [ -f "$folder/sshd.pid" ]; then
    pid=$(cat "$folder/sshd.pid")
    # Only the server of this folder, never another one with its number.
    if ps -p "$pid" -o command= 2>/dev/null | grep -qF "$folder"; then kill "$pid"; fi
    rm -f "$folder/sshd.pid"
  fi
  [ -d "$folder/secret" ] && chmod 700 "$folder/secret"
  exit 0
fi

sshd=/usr/sbin/sshd
[ -x "$sshd" ] || { echo "There is no $sshd." >&2; exit 3; }
server=
for path in /usr/libexec/sftp-server /usr/lib/openssh/sftp-server /usr/libexec/openssh/sftp-server /usr/lib/ssh/sftp-server; do
  if [ -x "$path" ]; then server=$path; break; fi
done
[ -n "$server" ] || { echo "There is no sftp-server." >&2; exit 3; }

mkdir -p "$folder/files" "$folder/secret" "$folder/bin" "$folder/control"
chmod 700 "$folder" "$folder/control"
folder=$(cd "$folder" && pwd -P)

ssh-keygen -q -t ed25519 -N '' -C kiri-test-host -f "$folder/host_key"
ssh-keygen -q -t ed25519 -N '' -C kiri-test-other -f "$folder/other_key"
ssh-keygen -q -t ed25519 -N '' -C kiri-test -f "$folder/key"
ssh-keygen -q -t ed25519 -N 'honey comb' -C kiri-test-locked -f "$folder/locked_key"
cat "$folder/key.pub" "$folder/locked_key.pub" > "$folder/authorized_keys"

# Behaves as sudo does with -n and with -S: one line at a time from the
# input, three tries, and the words that Kiri looks for.
cat > "$folder/bin/sudo" <<'SUDO'
#!/bin/sh
here=$(dirname "$0")
echo "$*" >> "$here/../sudo.log"
ask=yes
while [ $# -gt 0 ]; do
  case $1 in
    -n) ask=no; shift ;;
    -S) shift ;;
    -p) shift 2 ;;
    *) break ;;
  esac
done
if [ ! -e "$here/../sudo-free" ]; then
  if [ $ask = no ]; then echo "sudo: a password is required" >&2; exit 1; fi
  tries=0
  while :; do
    IFS= read -r line || { echo "sudo: no password was provided" >&2; exit 1; }
    [ "$line" = bees ] && break
    tries=$((tries + 1))
    if [ $tries = 3 ]; then echo "sudo: 3 incorrect password attempts" >&2; exit 1; fi
    echo "Sorry, try again." >&2
  done
fi
chmod 700 "$here/../secret"
"$@"
status=$?
chmod 000 "$here/../secret"
exit $status
SUDO
chmod 755 "$folder/bin/sudo"

# A server that isn't root's can't check passwords. This asks for them in the
# words of ssh, through $SSH_ASKPASS, and then goes on as ssh.
cat > "$folder/fake-ssh" <<'SSH'
#!/bin/bash
here=$(dirname "$0")
for arg in "$@"; do
  case $arg in -O | -G) exec /usr/bin/ssh "$@" ;; esac
  case $arg in ControlPath=*) socket=${arg#ControlPath=}; socket=${socket//\"/} ;; esac
done
if [ ! -S "${socket:-}" ]; then
  tries=0
  # (exec: as with ssh, the parent of each askpass is this one process.)
  # (After a wrong code both are asked for again, as PAM does.)
  while :; do
    answer=$(exec "$SSH_ASKPASS" "bee@hive's password: ") || { echo "bee@hive: Permission denied (publickey,password)." >&2; exit 255; }
    echo password >> "$here/asked.log"
    if [ "$answer" = honey ]; then
      answer=$(exec "$SSH_ASKPASS" "(bee@hive) Verification code: ") || exit 255
      echo code >> "$here/asked.log"
      [ "$answer" = 123456 ] && break
    fi
    tries=$((tries + 1))
    if [ $tries = 3 ]; then echo "bee@hive: Permission denied (publickey,password)." >&2; exit 255; fi
  done
fi
exec /usr/bin/ssh "$@"
SSH
chmod 755 "$folder/fake-ssh"

start_server() {
  cat > "$folder/sshd_config" <<CONFIG
ListenAddress 127.0.0.1
Port $1
HostKey "$folder/host_key"
AuthorizedKeysFile "$folder/authorized_keys"
PidFile "$folder/sshd.pid"
StrictModes no
UsePAM no
PasswordAuthentication no
KbdInteractiveAuthentication no
MaxSessions 50
Subsystem sftp $server ${extra:-}
SetEnv PATH="$folder/bin:/usr/bin:/bin:/usr/sbin:/sbin" ZDOTDIR="$folder"
CONFIG
  "$sshd" -f "$folder/sshd_config" -E "$folder/sshd.log"
}

extra="$*"
port=
for _ in 1 2 3 4 5 6 7 8; do
  try=$((20000 + RANDOM % 30000))
  start_server "$try" || continue
  for _ in $(seq 50); do
    if [ -s "$folder/sshd.pid" ]; then port=$try; break 2; fi
    sleep 0.1
  done
done
[ -n "$port" ] || { echo "sshd did not start:" >&2; cat "$folder/sshd.log" >&2; exit 1; }

echo "[127.0.0.1]:$port $(cut -d' ' -f1,2 "$folder/host_key.pub")" > "$folder/known_hosts"
echo "[127.0.0.1]:$port $(cut -d' ' -f1,2 "$folder/other_key.pub")" > "$folder/known_hosts_changed"
cat > "$folder/ssh_config" <<CONFIG
Host kiri-locked kiri-behind
  IdentityFile "$folder/locked_key"
# (Reached through kiri-locked: two ssh ask for the passphrase of one key.)
Host kiri-behind
  ProxyJump kiri-locked
Host kiri-once
  NumberOfPasswordPrompts 1
Host kiri-behind-once
  ProxyJump bee@kiri-once:22
Host kiri-unknown
  UserKnownHostsFile "$folder/known_hosts_new"
  StrictHostKeyChecking ask
Host kiri-changed
  UserKnownHostsFile "$folder/known_hosts_changed"
Host kiri-nobody
  Port 1
Host kiri-test kiri-second kiri-locked kiri-behind kiri-once kiri-behind-once kiri-unknown kiri-changed kiri-nobody
  HostName 127.0.0.1
  Port $port
  User $(id -un)
  IdentityFile "$folder/key"
Host *
  IdentitiesOnly yes
  IdentityAgent none
  UserKnownHostsFile "$folder/known_hosts"
  GlobalKnownHostsFile /dev/null
CONFIG
chmod 000 "$folder/secret"
echo "$port"
