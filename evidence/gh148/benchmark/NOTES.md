# Issue 148. State and cycle times

The result supports PostgreSQL for live state and DuckDB for reports of cycle times.
Use one DuckDB writer. Give reports to that process or read a separate snapshot.
While a writer held the file, another DuckDB process could neither read nor write it.

## Run the comparison

Use Python 3.10 or later, a local DuckDB CLI and a directory with `initdb`, `postgres` and `psql`.
Set `DUCKDB_BIN` to the CLI path and `POSTGRES_BIN` to the PostgreSQL binary directory.
Run from the repository root. Each command prints JSON to standard output.

```sh
python3 evidence/gh148/benchmark/benchmark.py --duckdb "$DUCKDB_BIN" --pg-bin "$POSTGRES_BIN" --rows 50000 --repeats 11
python3 evidence/gh148/benchmark/benchmark.py --duckdb "$DUCKDB_BIN" --pg-bin "$POSTGRES_BIN" --rows 500000 --repeats 11
```

The program creates two new directories under a private temporary directory. It deletes only that directory.
It starts PostgreSQL on a private Unix socket with TCP off. The socket and its directory allow only the owner.
It uses local trust only in this new cluster. It checks the directory and the empty list of TCP addresses.
The clients use a clean environment. DuckDB uses `-no-agent -init /dev/null` and one thread.
PostgreSQL uses one worker per query, 16 MiB of shared buffers, durable commits and no parallel queries.
The program stops its own server. It does not connect to a running service or copy Koba data.

## Work and measurements

The data has 500 tickets, 12 repositories and 100 queued tickets. Each run has 20 steps.
The attempts include four workers, 28 days, failures, wait times and execution times.
The two engines use the same SQL, primary keys and indexes. Each group checks the same results.
The report groups 21 days of attempts by step and counts failures. It sums wait and execution times.

The elapsed time includes the client pipe and the complete result. A persistent client does 11 operations per case.
The table gives medians in milliseconds. The seed and batch of 1,000 rows each ran once.
The disk rows give file lengths in decimal MB after a checkpoint and close.

| Operation | PG 50,000 | DuckDB 50,000 | PG 500,000 | DuckDB 500,000 |
|---|---:|---:|---:|---:|
| First CLI query on a new database | 23.846 | 354.085 | 160.782 | 31.368 |
| Open a new client for `SELECT 1` | 30.533 | 60.924 | 60.377 | 35.058 |
| Create tables, load data and analyze | 297.893 | 101.859 | 2,101.669 | 258.020 |
| Read the next 20 tickets | 0.196 | 1.231 | 0.152 | 0.731 |
| Read 20 steps of one run | 0.147 | 0.969 | 0.157 | 0.685 |
| Change a ticket and commit | 0.196 | 1.706 | 2.564 | 0.385 |
| Insert one attempt and commit | 0.140 | 1.515 | 0.375 | 0.696 |
| Insert or update one attempt and commit | 0.177 | 2.816 | 0.225 | 1.433 |
| Insert 1,000 attempts in one transaction | 4.108 | 7.778 | 4.660 | 2.710 |
| Report with an open client | 6.492 | 2.346 | 72.093 | 5.826 |
| Open a new client for the report | 104.265 | 39.168 | 205.861 | 38.327 |
| Disk after close, MB | 64.08 | 3.94 | 215.87 | 25.18 |

PostgreSQL includes the full cluster and its write-ahead log. The empty cluster used about 41 MB.
DuckDB includes the single database file. The JSON also gives allocated blocks.
The first PostgreSQL query follows readiness checks. The server was already running for each client.
Initial cluster creation took 1,834 and 2,002 ms. First server readiness took 270 and 784 ms.
The median of three server starts on the populated database was 317 and 266 ms.
Those starts include three client probes. DuckDB has no separate server.

## Concurrent work and recovery

Two separate readers obtained identical reports. The first writer then held a ticket in an open transaction.
In PostgreSQL the second client read the last committed state. Its claim waited for a row lock.
After the first commit, the second claim changed zero rows. The ticket had one owner.
DuckDB rejected the second reader and writer with a file lock error. The first writer committed.
A new claim then changed zero rows.

Both engines rejected a negative wait. An open attempt had a null duration.
Repeating the batch did not duplicate rows. A rollback kept the previous ticket revision.

The recovery test committed revision 42 and left revision 43 open.
The program sent `SIGQUIT` to its own PostgreSQL server and restarted it.
It killed its DuckDB client with `SIGKILL` and checked that the write-ahead log existed.
Both reopened at revision 42. PostgreSQL took 399 and 922 ms. DuckDB took 34 and 49 ms.
These times include process exit and the first verified query. The PostgreSQL test also starts a server.
This tests process failure only. It gives no proof about loss of power or storage damage.

## Limits

The runs used macOS on arm64 with 10 logical processors, PostgreSQL 18.6 and DuckDB 2.0.1.
The installed PostgreSQL 15.1 and 15.10 binaries required an unavailable OpenSSL 1.1 library.
PostgreSQL 18 matches the major version in the local Compose file. The benchmark used native binaries.

The host was busy. The one-minute load changed from 74 to 142 during the first run and from 212 to 322
during the second. PostgreSQL ran first. The operating system file cache stayed in place.
Cold startup here means a new process and database. There was no cache reset or host restart.
The timings describe these runs. They provide no general speed ratio or expected page latency.
The program does not measure Ecto, network transport, live queue traffic or production data.

Raw results for [50,000 attempts](run-50000.json) and [500,000 attempts](run-500000.json).
