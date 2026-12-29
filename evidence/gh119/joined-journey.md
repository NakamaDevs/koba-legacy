# Joined journey of #119

2026-12-29. All data is synthetic. No real tracker, release, server, or agent took part.
The check ran in Chrome at 390 CSS pixels on the test preview (`preview.exs`, port 4197).

| Step | Result |
|---|---|
| Set a repository and a search. Load the page again | The address and the page keep both |
| Open ticket 42 | Server: version 2.0.0 failed, with its reason. The last working report is 1.0.0. Store: in review |
| Open the full ticket, then go back | The same search and repository |
| Give a return address outside Koba | The page has no link to it |
| Open ticket 41 | The timeline has the failed check and the passing retry. The recording plays and seeks |
| Block the recording, then press Try again | The page names the failure, and then the recording plays |
| Open ticket 44 | A check passed on try 2. A step waits for its quota with the next time. A lost step passed |

At 320, 390 and 1440 CSS pixels, Work and ticket 41 had no horizontal scroll and no control outside the window.
The controls of the list were at least 43 pixels high.

`faults.exs` stops with an error if a step has a second effect. The lost step started one time.

## Limits

- The workflow faults use a synthetic worker. The runner of real tickets does not use this worker yet.
- A delivery receipt is a report. No trusted program checks a running version, so nothing shows as verified.
- The time of the quota hold is not elapsed time. The 48-hour exercise did not run.
- Safari, Firefox and a real phone were not in this check. The proof with containers (`mise run verify:server`) did
  not run after the new server setting.
