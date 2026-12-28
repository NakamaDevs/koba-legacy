# The proof of docs/specs/k37-run-on-a-server.md with real containers. `mise run verify:server` starts it.
#
#   sh scripts/server/proof.sh                all parts
#   sh scripts/server/proof.sh data safe      only these parts: images, versions, safe,
#                                             data, or proxy
#
# It builds the images one time, and then all parts work at the same time, each one with its own Compose
# project. All names start with koba-k37- and the number of this run. The end removes only these, also after a
# failure. KOBA_PROOF_KEEP=1 keeps the logs in their folder.
set -u
cd "$(dirname "$0")/../.." || exit 1

parts=${*:-images versions safe data proxy}
RUN=koba-k37-$$
IMAGES=$RUN
WORK_ALL=$(mktemp -d "${TMPDIR:-/tmp}/$RUN.XXXXXX") || exit 1
export IMAGES
pids=

# All containers, networks, volumes, and tags of images, by their names.
things() {
  docker ps --all --format 'container {{.Names}}'
  docker network ls --format 'network {{.Name}}'
  docker volume ls --format 'volume {{.Name}}'
  docker image ls --format 'image {{.Repository}}:{{.Tag}}'
}

# While Compose replaces a container, the new one has a number before its name: 0123456789ab_koba-k37-...
OWN="([0-9a-f]+_)?${RUN}[-:]"
own() { things | grep -E "^$1 $OWN" | cut -d' ' -f2; }

clean() {
  status=$?
  trap - EXIT INT TERM HUP
  # The parts and their commands of Docker end first, so they make nothing new.
  for pid in $pids; do pkill -TERM -P "$pid" 2> /dev/null; kill "$pid" 2> /dev/null; done
  wait
  for name in $(own container); do docker rm --force --volumes "$name" > /dev/null; done
  for name in $(own network); do docker network rm "$name" > /dev/null; done
  for name in $(own volume); do docker volume rm "$name" > /dev/null; done
  for name in $(own image); do docker image rm "$name" > /dev/null; done

  things | sort > "$WORK_ALL/after"
  if grep -Eq " $OWN" "$WORK_ALL/after"; then
    echo "FAIL  K37-AC19 something of the proof is still there:"
    grep -E " $OWN" "$WORK_ALL/after"
    status=1
  else
    echo "ok    K37-AC19 nothing of the proof stays"
  fi
  # Another program can remove its own things at the same time, so this names them for a person.
  gone=$(sort "$WORK_ALL/before" | comm -23 - "$WORK_ALL/after")
  if [ -z "$gone" ]; then
    echo "ok    K37-AC19 all other containers, networks, volumes, and images are still there"
  else
    echo "FAIL  K37-AC19 these are gone. Look if another program removed them:"
    echo "$gone"
    status=1
  fi

  if [ "$status" != 0 ] || [ -n "${KOBA_PROOF_KEEP:-}" ]; then
    echo "The logs are in $WORK_ALL"
  else
    rm -rf "$WORK_ALL"
  fi
  exit "$status"
}

things > "$WORK_ALL/before"
trap clean EXIT
trap 'exit 130' INT
trap 'exit 143' TERM HUP

build() {
  target=$1
  tag=$2
  shift 2
  docker build --target "$target" --tag "$IMAGES:$tag" "$@" . > "$WORK_ALL/build-$tag.log" 2>&1 ||
    { echo "FAIL  the build of $tag"; tail -n 20 "$WORK_ALL/build-$tag.log"; exit 1; }
}

# Another version: the image of version 1 with one migration more.
version() {
  docker build --tag "$IMAGES:$1" - > "$WORK_ALL/build-$1.log" 2>&1 <<END || exit 1
FROM $IMAGES:one
USER root
RUN echo 'defmodule Koba.Repo.Migrations.Invented do use Ecto.Migration; def change do $2 end end' > \
  \$(echo /app/lib/koba-*/priv/repo/migrations)/99990101000000_invented.exs
USER 10001:10001
END
}

echo "The images are built. This can take some minutes."
build app one
build db db &
build build build
# The programs of the proof. A connector starts Git through Perl, as on the computer of a person.
docker build --tag "$IMAGES:tools" - > "$WORK_ALL/build-tools.log" 2>&1 <<END &
FROM $IMAGES:build
RUN apk add --no-cache perl
END
# The proxy of the proof. No deploy uses this image.
docker build --tag "$IMAGES:caddy" --file - scripts/server > "$WORK_ALL/build-caddy.log" 2>&1 <<END &
FROM caddy:2.11.9-alpine@sha256:003a97808e781aa9f7e75cc2f43d34d461099031faf5e20faefb9f61126836f0
COPY Caddyfile /etc/caddy/Caddyfile
END
version two 'create table(:invented_things) do add :name, :text end' &
version broken 'execute "SELECT an_invented_error()"' &
wait
for tag in db tools caddy two broken; do
  docker image inspect "$IMAGES:$tag" > /dev/null || exit 1
done

failed=0
for part in $parts; do
  mkdir "$WORK_ALL/$part"
  docker network create "$RUN-$part-proxy" > /dev/null || exit 1
  NAME=$RUN-$part WORK=$WORK_ALL/$part sh "scripts/server/$part.sh" > "$WORK_ALL/$part/result" 2>&1 &
  pids="$pids $!"
done

for pid in $pids; do wait "$pid" || failed=1; done
for part in $parts; do
  echo "--- $part"
  cat "$WORK_ALL/$part/result"
done
exit "$failed"
