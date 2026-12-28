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

# Until the restore is complete, the data is the one of the old app. So it starts again after a failure.
old=$(compose ps --quiet --status running app)
again() {
  status=$?
  # A lost connection can send more than one signal, and then no text can be written. So the start comes first.
  trap '' HUP INT TERM PIPE
  if [ -n "$old" ]; then
    if docker start "$old" > /dev/null; then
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

# From here, only the result of a command decides, and not a signal. Compose gives an error when it cannot
# write to a terminal that is gone, also when its container was good. So it never writes to it directly.
steady() {
  status=0
  text=$(compose "$@" 2>&1) || status=$?
  echo "$text" || true
  return "$status"
}
trap '' HUP INT TERM PIPE
steady run --rm -T --no-deps restore "$backup"

# The data is the one of the backup now, so the old app must not start again, and a lost connection must not
# stop the start of the new one.
trap - EXIT INT TERM

# A backup from before this image needs the migrations of this image.
steady run --rm -T --no-deps migrate
steady up --detach --no-deps --wait app

echo "Koba is back on $image."
echo "Set KOBA_IMAGE to this image in your settings now. The next deploy uses the settings."
