# Runs the programs of one step in the worktree of a ticket, on the computer that has it. Koba puts
# the text of the other files into it.
#
#   sh -c "$(cat program.sh)" koba ID CLONE FOLDER BRANCH DEFAULT_BRANCH ATTEMPT STEP PORT INPUT \
#     PART PROGRAM [PART PROGRAM ...]
#
# INPUT is the JSON text for program.pl.
set -eu
id=$1 clone=$2 folder=$3 branch=$4 default=$5 attempt=$6 step=$7 port=$8 input=$9
shift 9

umask 077
run=$HOME/.koba/runs/$id/$attempt how=start
mkdir -p "$run"
printf '%s' "$input" > "$run/input.json"
cat > "$run/event.pl" <<'KOBA_EVENT'
@EVENT@
KOBA_EVENT
cat > "$run/program.pl" <<'KOBA_PROGRAM'
@PROGRAM@
KOBA_PROGRAM
cat > "$run/gate.pl" <<'KOBA_GATE'
@GATE@
KOBA_GATE
cat > "$run/action.sh" <<'KOBA_ACTION'
@ACTION@
KOBA_ACTION
# A program of the repository can use the tabs of the ticket, as the agents do. See tab.pl.
all=$HOME/.koba/runs/$id
cat > "$all/tab.pl" <<'KOBA_TAB'
@TAB@
KOBA_TAB
echo "$step" > "$run/step-number"
[ -z "$port" ] || echo "$port $id" > "$run/koba"

fail() { perl "$run/event.pl" failed "$1"; echo "$1" >&2; exit 1; }

@WORKTREE@

printf '#!/bin/sh\nKOBA_TAB_HOME="%s" KOBA_TAB_FOLDER="%s" exec perl "%s/tab.pl" "$@"\n' \
  "$all" "$(pwd)" "$all" > "$all/tab.new"
chmod 700 "$all/tab.new"
mv -f "$all/tab.new" "$all/tab"
export KOBA_TAB="$all/tab"

# With the same digests as in the review, a new commit needs no new review.
case $step in 9 | 10)
  if perl "$run/gate.pl" review "refs/remotes/origin/${default:-HEAD}" > "$run/review.json"; then
    perl "$run/event.pl" review "$run/review.json"
  fi ;;
esac

# Status 10 waits for another person or for a check, so the same programs look again later.
again=
while :; do
  status=0
  KOBA_AGAIN=$again perl "$run/program.pl" run "$run" "$@" || status=$?
  [ "$status" = 10 ] || exit "$status"
  again=1
  sleep "${KOBA_PAUSE:-300}"
done
