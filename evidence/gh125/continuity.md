# K66 continuity

The tests use synthetic tickets and a Rex fixture. They do not start a real agent.

- The first checkpoint test failed before `Koba.Work.Continuation` existed.
- The prompt test failed before `Continuation.prompt/2` existed.
- The recovery check uses a malformed Rex response and checks the command log.
- A launch claim is saved before Koba calls Rex. A crash after the claim can need a person.
- A run from an earlier version without a claim cannot prove that Rex did not start.
- The checkpoint, prompt, step recovery and single-session recovery tests passed: 5 tests.
  The tests used `KOBA_TEST_DATABASE=koba_test_gh125_agent` on the isolated test server.
- A saved Rex session is retained. A missing session ID or an unknown response needs inspection.
  This avoids a second session, but it cannot recover an ID that Rex did not return to Koba.
- A new synthetic run received the saved handoff in its first prompt: 1 test passed.
- The durable Flow Rex recovery test passed after the launch claim guard: 1 test passed.
- A Rex error after a creation request may not prove that no session was created.
  The existing error path needs a separate decision before an automatic retry is safe.

## Uncertain Rex creation

- Before the change, the synthetic lost response failed both open-session and open-tab tests.
- A timeout, a nonzero response and invalid JSON cannot prove that Rex did not create a session.
- The focused tests passed for uncertain session and tab creation and missing executables: 4 tests.
- Koba keeps an uncertain attempt open. It asks a person to inspect Rex before a new start.
- A missing executable or server mode fails before a Rex request. It remains a definite failure.
- Six focused tests passed after the change. They included a malformed answer and a timeout.
- The confirmed missing-session fallback also passed: 1 test.
