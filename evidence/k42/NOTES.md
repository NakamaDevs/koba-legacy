# K42: notes

Date: 2026-12-28. Spec: [K42](../../docs/specs/k42-no-loop.md). All data is invented.

## The page

Chromium 139 (headless) opened two pages, at 1280 and at 375 pixels, in dark mode. The page came from the test
environment, with its own database and port 4277. It read no repository of the owner and started no agent. The program of
Koba made the question from an invented refusal of the gate. Nobody pressed an answer.

| Check | Result |
|---|---|
| The two results are above the answers, and not behind a click | Yes, at both sizes |
| The question has no identifier of a criterion | Yes |
| A summary of more than 300 characters is complete | Yes, at both sizes |
| `scrollWidth` and `clientWidth` | 1280 and 1280, 375 and 375 |
| Errors in the console | None |

- The question: [1280](question-1280.png), [375](question-375.png)
- The steps: [1280](steps-1280.png), [375](steps-375.png)

## The tests

`mise run verify` on a computer with a load of more than 100: 1,095 tests, 3 failures. All three were time-outs, in
`release_test` and `connector_test`, and this change does not touch them. These two files alone: 20 tests, 0 failures.
The hook of the push runs `mise run verify` again on 0.28.1, and a failure there stops the push.

## Not tested

- A real session of Claude with the new rules for the words. Only this shows if the texts are better.
- The new tests did not run on the old code.
- Light mode.
