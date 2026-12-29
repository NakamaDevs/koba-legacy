# K68 analytics engine

The tests use synthetic facts and private temporary DuckDB files. They do not read a user file.

```sh
KOBA_DUCKDB=/path/to/duckdb \
KOBA_TEST_DATABASE=koba_test_analytics \
ERL_FLAGS='+S 3:3 +SDcpu 2 +SDio 2' \
mise exec -- mix test test/koba/analytics_test.exs
```

The engine uses a private temporary query file and a shell-free process supervisor. DuckDB has one
thread, a 64 MB memory limit and no temporary spill. External access and extension loading are off.
A batch and an export have at most 500 facts. Each text field has at most 256 bytes.
The process output has a 6 MB limit. A timeout stops the process group.

The tests check duplicate and older observations, a closed attempt, unknown times, percentiles,
workspace isolation, scoped import, SQL text as data, an absent engine, a missing file, a real
DuckDB lock, an empty sample, process timeout and the Mix import and export path.

Nine focused tests passed with DuckDB v2.0.1. Paged export retains the same workspace filter for
each page. `observed_at` identifies the newest observation in each summary. A closed fact cannot
be replaced by an open fact. In an equal-time tie, a closed fact keeps its saved result.

The final run passed 10 tests. A per-file lock permits one local analytical process for each
configured database. A second call returns `:busy`. DuckDB enforces the external file lock.
