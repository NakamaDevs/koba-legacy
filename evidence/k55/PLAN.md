# K55 plan: one true state for each ticket

Spec: [k55-one-true-state.md](../../docs/specs/k55-one-true-state.md). Tickets: #112 and all of #39.

Each change starts with its test that fails. Then comes the code, and then the tests of the files that changed. Each
change is one commit or more, with `Refs #112`. A commit must not say `Refs #39`: the gate refuses another ticket there.

## Before the build

- Fetch `main` and merge it. #97, #98, #99, and the branch `fix/plain-queue-text` change the same pages. Do this again
  before the push. The largest overlaps are `board.ex`, `work/story.ex`, `core_components.ex`, `work_components.ex`,
  `story_components.ex`, `tickets/store.ex`, and `application.ex`.
- Use `KOBA_TEST_DATABASE=koba_test_gh112`. A test with a folder uses `setup {Koba.FolderFixture, :folder}`.
- An agent may not use Rex here. Take the real answers of Rex from the data that Koba saved. When a real answer is
  not there, `NOTES.md` says which test has an invented one.

## The changes, in order

1. **Stored data.** `test/support/stored_runs.json` has the runs of #58 and #38, read with `bin/koba show`. Remove paths
   and private names. The file also has the real answers of Rex. `agent_fixture.ex` gives these answers.
   *Test:* the data loads as a run, and today it gives the wrong states (K55-AC5, K55-AC6).
2. **Database.** One migration makes only the new tables `ticket_reads` and `work_messages`. A second one only adds
   columns: criteria, open criteria, proofs, and marks to `work_runs`, and the start of a read to the read tables.
   They are two files, so that the gate sees no loss of data. *Test:* migrate, roll back, and migrate again.
3. **The list of criteria.** The new pure module `Koba.Tickets.Criteria` makes the list from the text. `Runner` saves it
   on the run before step 2. `handoff.ex`, `schema.ex`, and `event.pl` permit an answer for each criterion in step 2,
   and `covers` in step 3. `Next` tries the step again one time, and then asks the owner with "Check again" and "Stop".
   *Test:* `criteria_test`, `next_test`, `handoff_test`, and `scope_test`, also with words that make the scope smaller.
4. **The gate and the proofs.** `Evidence.gate` separates the criteria that wait for the release. `gate.pl` refuses each
   closing word of GitHub while one waits, and step 8 goes to Claude to correct the commit. Step 19 asks for the proof.
   *Test:* `gate_test` with each closing word, `evidence_test`, `program_test`.
5. **The end of a run, and one state.** Step 20 reads the ticket again and saves what is open. `Work.phase/2` gets
   `:open`. One function in `Board` gives the state to Home, Tickets, the page, the API, MCP, and the command.
   `bin/koba wait` ends with 11. A run from before K55 has no list, so it is open while its ticket is open.
   *Test:* `scope_test` and `one_state_live_test` with each place, `board_test`, `api_command_test`. Three old tests say
   that step 20 is always done (K1-AC14, K23-AC33, K54-AC8). Change them, and say so in `NOTES.md`.
6. **"Read now".** The clients of GitHub and Linear read one ticket in any state. The new process `Koba.Observer.One`
   does one read for each ticket in 10 seconds. `Observer` and `Cleanup` keep the newer read. The page gets the button,
   the time, the error, and the background read. The API, MCP, and `koba show --now` do the same.
   *Test:* `one_test` with two reads in both orders and with a failed read, `read_now_live_test`, client tests,
   `mcp_test`. One test counts the requests, so that no other repository is read.
7. **A ticket that closes.** `Work.Server` ends a run that waits or failed, closes its questions, and keeps its record.
   A program that works goes on. The page of a closed ticket has no error, no "Send", and no "Next".
   *Test:* `closed_ticket_test`, also for a run whose own push closed the ticket, and for a ticket that opens again.
8. **The worktree.** The new module `Koba.Work.Worktree` answers `here`, `gone`, or `unknown`. Only a clear answer means
   `gone`. `worktree.sh` makes a new worktree only for a start, and not for a later step. The page offers "Start again".
   *Test:* `worktree_test` with the real answers of Rex, `message_live_test`: no tab opens before the press.
9. **The words of the owner.** `Koba.Work.Messages` saves the words first. "Sent to the agent" comes only after the hook
   of Claude Code reports the words. A failed start puts them back in the field, also after a reload, and closes only
   the Rex tab and session that this start made. *Test:* `message_live_test`, `server` cases in `work_test`,
   `rex_tabs_test`: a session with another tab stays.
10. **The queue and the notification.** "After #N" waits until #N is really done, but the open run frees its place.
    The notification says "All steps ended. The ticket is still open". *Test:* `queue_test`, `notices` cases there.
11. **The rule of #38.** A test gives a ticket without an agent a sentence about a feature. Change `rules.ex` only when
    this test fails. *Test:* `ticket_state_live_test`.
12. **Texts.** Specs K23, K31, K33, and K54 name K55. `AGENTS.md` names the new read. `CHANGELOG.md` gets its lines.

## The proof

- `mix precommit`, then `mise run verify`.
- A real browser at 1280 and 375 pixels, with false `rex` and `claude`, `KOBA_SESSION_PREFIX=test-`, and invented
  tickets: an open end, a closed ticket, no worktree, a small scope, a failed message, Home, and Tickets. The new
  controls use the SaladUI button, card, badge, and textarea that the pages have.
- `evidence/k55/NOTES.md` says what each picture shows, and what nobody checked.
- **K55-AC10 has no proof before the release.** Only the Koba of the owner can show it. Until then #112 and #39 are not
  done, and both stay open.

## The evidence of each criterion

Write each identifier in full in its test, because the gate looks for the full text.

| Criterion | Test |
| --- | --- |
| K55-AC1, K55-AC2, K55-AC5, K55-AC6, K55-AC16 | `test/koba_web/live/one_state_live_test.exs` |
| K55-AC3, K55-AC4, K55-AC17, K55-AC21 | `test/koba/scope_test.exs` |
| K55-AC7, K55-AC8, K55-AC14, K55-AC15 | `test/koba_web/live/message_live_test.exs` |
| K55-AC9 | `test/koba_web/live/ticket_state_live_test.exs` |
| K55-AC10 | A look at the Koba of the owner after the release |
| K55-AC11, K55-AC12, K55-AC13 | `test/koba_web/live/read_now_live_test.exs` |
| K55-AC18 | `test/koba/gate_test.exs` |
| K55-AC19 | `test/koba/closed_ticket_test.exs` |
| K55-AC20 | `test/koba/observer/one_test.exs` |
| K55-AC22 | `test/koba/queue_test.exs` |
| K55-AC23 | `test/koba/api_command_test.exs`, `test/koba_web/mcp_test.exs` |

## Risks

- This run uses the installed Koba, so its own steps do not have the new list and gate. Its page can say "done" too
  early. After the release, the new Koba must show this run as open.
- `gate.pl` changes in this ticket. Its tests must also run with the old handoffs, or runs that work now stop.
- An unknown worktree must never look like one that is gone, for example when a computer sleeps.
