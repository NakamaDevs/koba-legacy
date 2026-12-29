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

- The time without an answer starts at the stop, and ends at the first page with the new version.
- **A version that ends after its first answer.** The trial had no `gh` login. Then Koba answered, and ended some
  seconds later. The command waited, saw this, and said that the version is not good.
- **The work that ends.** With a review and a plan in the database, the command named both, and changed nothing without
  `--yes`. After the restart, the review was "interrupted", and the plan had failed with its text.
- **Development copy.** The browser did not load a changed page again: the watcher gives full paths, and the patterns
  had relative ones. After the correction, a changed page and a changed style came to the browser in some seconds.
- `version-1280.png` and `version-375.png` show the page Tasks of the release. The table at 375 pixels was already
  too wide before this change.
