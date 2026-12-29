# K49: notes

Date: 2026-12-28. Spec: [K49](../../docs/specs/k49-notifications-and-discord.md). All data is invented.

## The page

Chromium (headless) opened the page, the panel, and the two links, at 1280 and at 375 pixels. The page came from the
test environment, with its own database and port 4349. Oshaberi and Rex were false programs. No message left the
computer, and the real Rex app did not move.

| Check | Result |
|---|---|
| `scrollWidth` and `clientWidth` of the page, the panel, and the ticket | 1280 and 1280, 375 and 375 |
| Enter on the bell opens the panel, and the focus is in the panel | Yes, at both sizes |
| Escape closes the panel, and the focus is on the bell again | Yes, at both sizes |
| `/notifications/1` opens the ticket with its question | Yes, at both sizes |
| `/notifications/1/rex` gives the session of the run to Rex, and then opens the ticket | Yes, at both sizes |
| Errors in the console | None |

- The page: dark [1280](page-1280-dark.png), [375](page-375-dark.png); light [1280](page-1280-light.png), [375](page-375-light.png)
- The panel: dark [1280](panel-1280-dark.png), [375](panel-375-dark.png); light [1280](panel-1280-light.png), [375](panel-375-light.png)
- After the link to Rex, in dark mode: [1280](after-rex-1280-dark.png), [375](after-rex-375-dark.png)

## The messages to the false Oshaberi

```text
**example/shop #7: Search all links of the shop, also the ones that a visitor cannot see**
Step 7 needs your answer: Which format does the export use?
Ticket: <https://koba.example.test/notifications/1>
Rex: <https://koba.example.test/notifications/1/rex>
```

```text
**ABC-12** stopped with an error.
Ticket: <https://koba.example.test/notifications/2>
```

## Not tested

- The real Oshaberi, Discord, and Rex app.
- A click on a link in Discord, on the computer and on a phone, through the private network.
- A click on a notification of macOS. `terminal-notifier` is not on this computer. A test checks only its command.
- The new tests did not run on the old code, so nobody saw them fail first.
