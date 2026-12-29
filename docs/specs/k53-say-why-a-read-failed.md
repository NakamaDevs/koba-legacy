# K53: Say why a read failed

Issue: [#107](https://github.com/NakamaDevs/koba/issues/107). Release: decision 1 in `v0.29.0`, the rest in the next one.
State: complete on the branch. See [the evidence](../../evidence/k53/NOTES.md).

## Goal

A refused field never hides the other data, and the page says which repositories failed and what the owner can correct.

## Decisions

1. **When GitHub refuses only the checks of a pull request, Koba keeps the pull request** and says "checks not known".
   This makes nothing stuck, and it is never "checks passed". Each other refused field is an error.
2. **The same rule applies to the project board of a ticket.** When each error refuses a board, Koba keeps the tickets.
   A ticket whose board is refused has no status, no priority, and no date of the board. Its cycle is "not known", so it
   stays on the page, also when other tickets of its repository have a board. The log says how many tickets it is.
   The setup uses the boards that GitHub allows, and says the error when GitHub refuses all of them.
3. **The errors decide only if Koba can use the answer.** GitHub gives an error for each refused field, but the index
   in the error is not reliable: in a real answer with 50 refused boards, the errors named only 2 of the tickets. So
   each ticket with an empty place (`null`) for its board, and each pull request with one for its checks, is "not
   known". A ticket with an empty list has no board. A pull request without checks also has a `null`, so it also says
   "checks not known" in such an answer.
4. **A fine-grained token cannot read checks.** GitHub names this as a limitation, so `docs/server.md` says it and asks
   for no new right.
5. **"Read the tickets" and "Read the pull requests" name each repository that failed, with the reason,** on the page of
   the task. Repositories with the same reason are together. At most 10 names are in the text, and a reason has at most
   300 characters. The log has the complete reason, as before.
6. **On a server, the notice about the Linear key names the `.env` file of the server,** and not `mise.local.toml`.

## Limits

- Koba reads the first board of a ticket. When GitHub refuses this one, a second board does not replace it.
- With a fine-grained token, the checks of private repositories are never known. A GitHub App could read them.

## Criteria

```gherkin
Scenario: K53-AC1 Refused checks
  Given an answer of GitHub that refuses only statusCheckRollup
  Then the pull requests are there, with "checks not known"
  And an answer that refuses another field is an error with its text

Scenario: K53-AC2 The repositories that failed
  Given reads of three repositories, and two of them fail for different reasons
  Then the page of the task shows both names, each with its reason, and "2 of 3 repositories failed"

Scenario: K53-AC3 The key of Linear on a server
  Given Koba on a server, without a key for Linear
  Then the notice names LINEAR_API_KEY and the .env file, and not mise.local.toml

Scenario: K53-AC4 Refused boards
  Given an answer with a refused board for one ticket and an allowed board for another one
  Then both tickets are there, and the page says that the cycle of the first one is not known
  And another refused field of a ticket is an error with its text
```

## Proof

| Criterion | Level |
|---|---|
| AC1, AC4 | Unit with a stub server, and integration with PostgreSQL |
| AC2 | Unit, and a LiveView test |
| AC3 | A test of the component |
