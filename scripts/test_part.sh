#!/bin/sh
# Runs one part of the tests in a new database, and removes the database at the end.
#
#   sh scripts/test_part.sh PART PARTS
#
# Two runs in one database wait for the rows of each other, for example when two worktrees
# run `mise run verify` at the same time.
files=$(elixir scripts/test_parts.exs "$1" "$2") || exit 1
[ "$files" ] || { echo "Part $1 of $2 has no test file"; exit 1; }
export MIX_ENV=test KOBA_TEST_DATABASE="koba_test_verify_$1_$$"
trap 'mix ecto.drop --quiet' EXIT
# The name of a file has no space, so each file is one argument here.
mix test --warnings-as-errors $files
