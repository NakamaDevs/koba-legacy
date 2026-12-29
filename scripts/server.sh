#!/bin/sh
# Starts Koba, and starts it again when its process ends with an error. A token can be a reference to
# 1Password (op://vault/item/field). Then only the environment of this process gets its value, and no file has it.
# See docs/specs/k46-stay-up-on-a-busy-computer.md.
set -eu
case "${OSHABERI_API_TOKEN:-}" in
  op://*)
    echo "Approve the request of 1Password, so that Koba can publish to Discord."
    if token="$(op read "$OSHABERI_API_TOKEN")"; then
      export OSHABERI_API_TOKEN="$token"
    else
      echo "Koba starts without the token of Oshaberi, so it cannot publish." >&2
      unset OSHABERI_API_TOKEN
    fi
    unset token
    ;;
esac
mix ecto.create --quiet
mix ecto.migrate --quiet

# A crash dump can have the token.
export ERL_CRASH_DUMP_SECONDS=0
# Seconds: the first pause before a new start, and the work after which the count starts again.
first="${KOBA_RESTART_WAIT:-2}"
long="${KOBA_RESTART_LONG:-600}"
most=5
count=0
pause="$first"
stopped=
pid=
# Ctrl+C goes to Koba too, and Koba asks what to do. The other signals go only to this script.
trap 'stopped=1' INT
trap 'stopped=1; [ -z "$pid" ] || kill -TERM "$pid" 2>/dev/null || :' TERM HUP

while :; do
  started=$(date +%s)
  # In the background, so that a signal reaches this script at once. Koba keeps the terminal.
  mix phx.server <&0 &
  pid=$!
  status=0
  wait "$pid" || status=$?
  # A signal ends `wait`, but Koba can need more time.
  while kill -0 "$pid" 2>/dev/null; do
    status=0
    wait "$pid" || status=$?
  done
  pid=
  if [ "$status" = 0 ] || [ -n "$stopped" ]; then exit "$status"; fi

  if [ $(($(date +%s) - started)) -ge "$long" ]; then
    count=0
    pause="$first"
  fi
  if [ "$count" -ge "$most" ]; then
    echo "Koba ended with the status $status. It started again $most times, so this script stops now." >&2
    exit "$status"
  fi
  count=$((count + 1))
  echo "Koba ended with the status $status. It starts again in $pause seconds ($count of $most)." >&2
  sleep "$pause" || :
  if [ -n "$stopped" ]; then exit "$status"; fi
  pause=$((pause * 2))
done
