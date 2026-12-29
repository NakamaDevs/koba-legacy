# Issue 114: notes

Date: 2026-12-29. All data is invented.

Chromium (headless) opened the page of a ticket whose owner accepted the results, while step 12 was in the queue.
The page had its own database and port. It started no agent.

| Check | Result |
|---|---|
| The row of step 12 says "in the queue", that the owner accepted, and which tickets are first | Yes, at 1280 and 375 pixels |
| The row shows "sent back" | No |
| `scrollWidth` and `clientWidth` | 1280 and 1280, 375 and 375 |
| Errors in the console | None |

Pictures: [1280](queue-1280.png), [375](queue-375.png)

Not tested: light mode, and a ticket that waits in the real Koba with this version.
