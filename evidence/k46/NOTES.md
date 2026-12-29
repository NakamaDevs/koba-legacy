# Evidence for K46

## The defect, on the code of 0.28.1

A test started the agents of Koba in a second Erlang process, with its own database behind a proxy. The supervisor had
the same limits as `Koba.Supervisor`. Then the proxy gave no answer for 8 seconds, with a time-out of 0.3 seconds.

| | Before | After 8 seconds |
|---|---|---|
| `Koba.Supervisor` | works | gone |
| `Koba.Work.Server` | works | gone |
| The Erlang process | works | works, and answers the test |

This is what the owner saw on 2026-12-28: the process stayed, and port 4150 gave no answer.

## The new code

`test/koba/outage_test.exs` uses the same process, database, and proxy. Both parts stay, a step that ends in the outage
is saved, and the next step starts one time.
