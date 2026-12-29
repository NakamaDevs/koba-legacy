#!/bin/sh
# A local pilot of Koba with a simulated outside world: no real GitHub, Linear, Discord, OSV, Claude Code,
# Codex, or Rex, and no repository of the owner. See docs/local.md.
#
#   sh scripts/pilot.sh start    make what is missing, and start Koba on http://127.0.0.1:4199
#   sh scripts/pilot.sh reset    remove the folder and the database of the pilot
#
# KOBA_PILOT_ROOT is the folder (default /tmp/koba-pilot), and KOBA_PILOT_PORT is the port (default 4199).
set -eu
action=${1:-start}
root=${KOBA_PILOT_ROOT:-/tmp/koba-pilot}
port=${KOBA_PILOT_PORT:-4199}
database=${KOBA_PILOT_DATABASE:-koba_pilot}
case $database in koba_pilot*) ;; *) echo "The database of a pilot has a name that starts with koba_pilot" >&2; exit 1 ;; esac
case $port in 4150) echo "Port 4150 is the one of the Koba that works" >&2; exit 1 ;; esac

# The database of the tests: its data is in the memory, so a new start of the container gives an empty one.
export KOBA_DATABASE_URL="ecto://postgres:postgres@127.0.0.1:54392/$database"
export MIX_ENV=dev
# No key and no setting of the Koba that works goes to the pilot.
unset GITHUB_TOKEN GH_TOKEN LINEAR_API_KEY OSHABERI_API_TOKEN ANTHROPIC_API_KEY OPENAI_API_KEY \
  KOBA_CONFIG KOBA_CONFIG_JSON KOBA_WORKSPACE KOBA_SERVER KOBA_TIDEWAVE KOBA_OWNERS 2> /dev/null || :

# The container can work already, also from another folder.
nc -z 127.0.0.1 54392 2> /dev/null || docker compose up -d --wait postgres-test

if [ "$action" = reset ]; then
  mix ecto.drop --quiet --force --force-drop || :
  case $root in /|"$HOME"|"") echo "Koba does not remove $root" >&2; exit 1 ;; esac
  rm -rf "$root"
  echo "The pilot has no files and no database now."
  exit 0
fi
[ "$action" = start ] || { echo "Usage: pilot.sh start|reset" >&2; exit 1; }

mix ecto.create --quiet
mix ecto.migrate --quiet

mkdir -p "$root/home"
root=$(cd "$root" && pwd -P)
# Mix and Hex keep their files in the real home folder. All other programs get the one of the pilot.
export MIX_HOME="${MIX_HOME:-$HOME/.mix}" HEX_HOME="${HEX_HOME:-$HOME/.hex}"
export HOME="$root/home"
export KOBA_SIMULATE=1 KOBA_PILOT="$root" PORT="$port"
export KOBA_SESSION_PREFIX=pilot- KOBA_NOTIFICATIONS=off
export ERL_CRASH_DUMP_SECONDS=0
exec mix run --no-start priv/simulator/pilot.exs
