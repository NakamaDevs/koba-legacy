# K48: A stop of a real Koba in the middle of each kind of step

`real_restart_test.exs` starts a real Koba in its own process, with its own port, database, and workspace. It
stops this Koba with `KILL` or `TERM` while a step works. Koba has its own process group, and `KILL` goes to the whole
group. Then the step ends without Koba, and Koba starts again.

The programs `claude`, `gh`, `mise`, and `rex` are synthetic. Git, PostgreSQL, Jido, and Koba are real. No real
session of Claude Code was a part of this proof.

```sh
KOBA_TEST_DATABASE=koba_test_real mix test evidence/k48/real_restart_test.exs
```

The result on 2026-12-28, on macOS:

```text
Step 7: Koba stopped with KILL, and the step ended without Koba
Question: Koba stopped with TERM, started, and got the answer
Step 9: Koba stopped with TERM, and the step ended without Koba
Step 10: Koba stopped with KILL, and the step ended without Koba
Step 12: Koba stopped with TERM, and the step ended without Koba
Step 17: Koba stopped with KILL, and the step ended without Koba
Attempts: [
  {1, "claude", "done"},
  {2, "claude", "done"},
  {3, "claude", "done"},
  {5, "claude", "done"},
  {6, "program", "done"},
  {7, "claude", "done"},
  {8, "program", "done"},
  {9, "program", "done"},
  {10, "claude", "done"},
  {12, "program", "done"},
  {17, "program", "done"}
]
Sessions: ["7", "10"]
Pushes: 1
Actions: ["released"]
.
Finished in 41.3 seconds (0.00s async, 41.3s sync)
1 test, 0 failures
```
