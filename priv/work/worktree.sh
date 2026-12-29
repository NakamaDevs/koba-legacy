# Goes to the worktree of a ticket, and makes it when it does not exist. Koba puts this text into
# start.sh and program.sh. They give `fail`, `id`, `run`, `clone`, `folder`, `branch`, `default`, and `how`.
case $clone in "~/"*) clone=$HOME/${clone#??} ;; esac
[ -e "$clone/.git" ] || fail "No clone of the repository in $clone"
cd "$clone"

# The worktrees of a clone are not a change of the repository. This file is only on this computer.
case $folder in .worktrees/*)
  if ! git check-ignore -q .worktrees/x; then
    exclude=$(git rev-parse --git-common-dir)/info/exclude
    mkdir -p "$(dirname "$exclude")"
    echo '.worktrees/' >> "$exclude"
  fi ;;
/* | ../*) ;;
# The folder above can have files of the repository, so this names only the worktree.
*)
  if [ ! -d "$folder" ] && ! git check-ignore -q "$folder/x"; then
    exclude=$(git rev-parse --git-common-dir)/info/exclude
    mkdir -p "$(dirname "$exclude")"
    echo "/$folder/" >> "$exclude"
  fi ;;
esac

if [ ! -d "$folder" ]; then
  # Each step writes where its worktree is, so only the first start of a run makes one.
  for made in "$HOME/.koba/runs/$id/worktree" "$HOME/.koba/runs/$id"/*/worktree; do
    [ ! -e "$made" ] || fail "The worktree $folder is gone"
  done
  [ "$how" = start ] || fail "The worktree $folder is gone"
  # Git still knows a worktree whose folder is gone, and then refuses a new one in this place.
  git worktree remove "$folder" > /dev/null 2>&1 || :
  git fetch -q origin 2> "$run/fetch.log" ||
    perl "$run/event.pl" note "Git could not fetch, so the branch starts from the last known state"
  if git show-ref -q --verify "refs/heads/$branch"; then
    git worktree add "$folder" "$branch" > "$run/git.log" 2>&1 || fail "$(tail -n 3 "$run/git.log")"
  elif git show-ref -q --verify "refs/remotes/origin/$branch"; then
    git worktree add --track -b "$branch" "$folder" "origin/$branch" > "$run/git.log" 2>&1 ||
      fail "$(tail -n 3 "$run/git.log")"
  else
    base=$(git symbolic-ref -q --short refs/remotes/origin/HEAD || echo origin/main)
    [ -z "$default" ] || base=origin/$default
    git worktree add --no-track -b "$branch" "$folder" "$base" > "$run/git.log" 2>&1 ||
      fail "$(tail -n 3 "$run/git.log")"
  fi
fi
cd "$folder"
# `ask` looks here for the files of a question.
pwd > "$run/worktree"
