#!/bin/sh
# Goes back to a version of Koba and to a backup of its data. See docs/server.md.
#
#   sh deploy/back.sh                      shows the backups
#   sh deploy/back.sh <image> <backup>     goes back
#
# It works in its own folder, with the same files and settings as `docker compose up` there. First it makes a
# backup of the present state.
set -eu
cd "$(dirname "$0")"

compose() { docker compose "$@"; }
stop() { echo "$1" >&2; exit 2; }
is() { printf %s "$1" | grep -Eqx "$2"; }

if [ $# = 0 ]; then
  compose run --rm -T --no-deps restore
  exit
fi

[ $# = 2 ] || stop "Use: sh back.sh <image> <backup>. Nothing changed."
image=$1
backup=$2

# `grep` looks at each line, so a second line needs its own check.
case "$image$backup" in *"
"*) stop "An argument has more than one line. Nothing changed." ;; esac

is "$image" '([A-Za-z0-9][A-Za-z0-9._:/-]*@)?sha256:[0-9a-f]{64}' ||
  stop "The image needs its digest, as name@sha256:... Nothing changed."
is "$backup" 'koba-[0-9]{8}T[0-9]{6}Z-[0-9a-f]{12}[.]dump' ||
  stop "This is not the name of a backup. Nothing changed."

export KOBA_IMAGE="$image"
compose config --quiet

docker image inspect "$image" > /dev/null 2>&1 || docker pull --quiet "$image" ||
  stop "The image is not there. Nothing changed."
compose run --rm -T --no-deps restore check "$backup"

# A signal can end a short command, but it changes nothing then. So it gets more tries.
sure() {
  for try in 1 2 3 4 5 6 7 8 9 10; do
    "$@" 2> /dev/null && return 0
    sleep 1
  done
  return 1
}

# Until the restore is complete, the data is the one of the old app. So it starts again after a failure.
old=$(compose ps --quiet --status running app)
again() {
  status=$?
  # A lost connection can send more than one signal, and then no text can be written. So the start comes first.
  trap '' HUP INT TERM PIPE
  if [ -n "$old" ]; then
    # Docker goes on with a stop when its command ended early. A start before the end of this stop does nothing.
    if sure docker stop "$old" > /dev/null && sure docker start "$old" > /dev/null; then
      echo "The way back failed. The old app runs again with its data." >&2 || true
    else
      echo "The way back failed, and the old app did not start. Use: docker start $old" >&2 || true
    fi
  fi
  exit "$status"
}
trap again EXIT
# `dash` does not run the trap of EXIT after a signal without a trap of its own.
trap 'exit 129' HUP
trap 'exit 130' INT
trap 'exit 143' TERM

compose stop app
compose up --detach --no-deps --wait db
compose run --rm -T --no-deps -e KOBA_KEEP="$backup" backup

# A restore makes a new database with the name `koba`, so its number shows which data is there.
db=$(compose ps --quiet db)
data() { docker exec "$db" psql -qXAt -U koba -d postgres -c "SELECT oid FROM pg_database WHERE datname = 'koba'"; }
before=$(data)
[ -n "$before" ] || stop "The database gave no answer."

# From here, no signal stops the way back. A lost connection and Ctrl-C send one to each program of this terminal,
# and `docker compose run` sends it on to its container. So these containers start without the terminal, and only
# their own end counts. A label finds the container, also when the command that started it was stopped.
trap '' HUP INT TERM PIPE

# Without a terminal, no text can be written. `bash` then puts the text into the next `$(...)`, so another shell
# writes it.
say() { (echo "$1") 2> /dev/null || true; }

run=$(date +%s)-$$
alone() {
  ended=
  label=koba.back=$run-$1
  for try in 1 2 3; do
    text=$(compose run --detach -T --no-deps --label "$label" "$@" 2>&1) || true
    id=$(sure docker ps --all --quiet --no-trunc --filter "label=$label") || return 1
    [ -z "$id" ] || break
  done
  if [ -z "$id" ]; then
    ended=yes
    say "$text"
    return 1
  fi
  while :; do
    state=$(sure docker inspect --format '{{.State.Status}}' "$id") || return 1
    case $state in
      created) sure docker start "$id" > /dev/null || { ended=yes; return 1; } ;;
      exited | dead) break ;;
      *) docker wait "$id" > /dev/null 2>&1 || sleep 1 ;;
    esac
  done
  ended=yes
  code=$(sure docker inspect --format '{{.State.ExitCode}}' "$id") || return 1
  text=$(docker logs "$id" 2>&1) || true
  say "$text"
  docker rm "$id" > /dev/null 2>&1 || true
  [ "$code" = 0 ]
}

# The database decides which app can start, and not the end of the container: it can stop after the change.
alone restore "$backup" || true
after=
[ -z "$ended" ] || after=$(sure data) || after=
[ "$after" != "$before" ] || exit 1

# The old app must not start with the data of the backup.
trap - EXIT
[ -n "$after" ] ||
  stop "Docker or the database gives no answer, so the data is not known, and no Koba runs. Use the same command again."

# A backup from before this image needs the migrations of this image.
alone migrate ||
  stop "The data of the backup is there, but the migration failed, and no Koba runs. Use the same command again."

# Compose gives an error when it cannot write to a terminal that is gone, so it never writes to it directly.
# 130 is its status after Ctrl-C.
# shellcheck disable=SC2034
for try in 1 2 3; do
  status=0
  text=$(compose up --detach --no-deps --wait app 2>&1) || status=$?
  say "$text"
  [ "$status" = 130 ] || break
done
[ "$status" = 0 ] || exit "$status"

say "Koba is back on $image."
say "Set KOBA_IMAGE to this image in your settings now. The next deploy uses the settings."
