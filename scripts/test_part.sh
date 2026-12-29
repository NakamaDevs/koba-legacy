#!/bin/sh
# Runs one part of the tests in the database that KOBA_TEST_DATABASE names.
#
#   sh scripts/test_part.sh PART PARTS
#
# scripts/test_run.pl starts all parts, gives each one a new database, and removes it. Two runs in one
# database wait for the rows of each other, for example when two worktrees run `mise run verify` at the
# same time.
# scripts/related.pl names the files of a ticket in KOBA_TEST_FILES. Then this part has only these files.
files=${KOBA_TEST_FILES:-$(elixir scripts/test_parts.exs "$1" "$2")} || exit 1
[ "$files" ] || { echo "Part $1 of $2 has no test file"; exit 1; }
[ "$KOBA_TEST_DATABASE" ] || { echo "No KOBA_TEST_DATABASE. Use scripts/test_run.pl"; exit 1; }
export MIX_ENV=test
# The name of a file has no space, so each file is one argument here.
exec mix test --warnings-as-errors $files
