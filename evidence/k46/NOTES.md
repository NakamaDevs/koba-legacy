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

## The real Koba

`scripts/server.sh` started Koba in development, on another port, with its own database behind a proxy that can stop.

| What occurred | Result |
|---|---|
| No answer of the database for 98 seconds | The same process on the same port. The page had the status 503 after 22 seconds |
| The database came back | The same process gave the page with the status 200 after 16 seconds |
| A hard end of the process (`kill -9`) | The script started a new process after 2 seconds |
| The end of `Koba.Supervisor` | The process ended with the status 1, and wrote no crash dump |
| TERM to the script | Koba ended, the script ended, and nothing started again |

The page of the outage has no horizontal scroll at a width of 375 pixels, measured in a frame of this width in Chrome.

## The page Agents and a step that waits

Four synthetic runs in the preview, two at work and two that wait. The page Agents and the page of a ticket have no
horizontal scroll at 375 pixels. The table of the folders had one before, and now it scrolls by itself.
Pictures: `agents-1280.png`, `agents-375.png`, `ticket-waits-1280.png`, `ticket-waits-375.png`.
