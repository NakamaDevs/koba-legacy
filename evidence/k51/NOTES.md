# K51: proof with a real release

2026-12-28, on a Mac with Apple silicon, with a load of 16 to 24. The trial had its own folder, port 4171, and its own
database in the PostgreSQL of `compose.yaml`. It did not use the Koba on port 4150.

| Case | Result |
|---|---|
| First build, with all packages | 159 seconds. The present Koba goes on |
| Next build | 34 seconds |
| Restart of the same version | 3.0 and 3.1 seconds without an answer |
| Update with a backup and a migration | 6.2 seconds without an answer |
| Backup of a database with the size of the one of the owner (54 MB) | 0.9 seconds |
| Before, with `mise run server` | 66 to 86 seconds, from the issue |

- **A broken version without a migration.** The version before worked again by itself.
- **A broken version after a migration.** Koba stayed stopped, port 4171 gave no answer, and the text named the way back.
- **The way back with data:** 5.4 and 4.1 seconds without an answer. The table of the migration and a row from after the
  update were not there. The database from before the way back stayed with the name `koba_fast71_before_...`, and a
  new backup had the same data.
- **A second Koba with the same database,** on another port, did not start, and said why.
- The time without an answer starts at the stop, and ends at the first page with the new version.
- **A version that ends after its first answer.** The trial had no `gh` login. Then Koba answered, and ended some
  seconds later. The command waited, saw this, and said that the version is not good.
- **The work that ends.** With a review and a plan in the database, the command named both, and changed nothing without
  `--yes`. After the restart, the review was "interrupted", and the plan had failed with its text.
- **Development copy.** The browser did not load a changed page again: the watcher gives full paths, and the patterns
  had relative ones. After the correction, a changed page and a changed style came to the browser in some seconds.
- `version-1280.png` and `version-375.png` show the page Tasks of the release. The table at 375 pixels was already
  too wide before this change.

## The merged code

The release `8ca354f` has 0.30.0, K51, and the notifications of #104. From 0.28.1, with a backup and 5 real migrations,
the time without an answer was 4.4 seconds. A restart had 4.1 seconds, and the way back to 0.28.1 with its data 5.3
seconds. All pages of the menu answered. The commands also worked through `mise run`, with and without `--yes`.
