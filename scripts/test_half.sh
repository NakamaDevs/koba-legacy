#!/bin/sh
# Runs one half of the tests in a new database, and removes the database at the end.
# Two runs in one database wait for the rows of each other, for example when two worktrees
# run `mise run verify` at the same time. Mix permits only a number in MIX_TEST_PARTITION.
export MIX_ENV=test MIX_TEST_PARTITION="$1" KOBA_TEST_DATABASE="koba_test_verify_$1_$$"
trap 'mix ecto.drop --quiet' EXIT
mix test --warnings-as-errors --partitions 2
