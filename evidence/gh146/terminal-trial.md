# K76 Terminal trial: browser terminal, inspect-only pane, native Rex link

Issue #146 asks for this trial: "Test a browser terminal such as LiveGhostty against an inspect-only
pane and a native Rex link. Compare latency, mobile keys and reconnect."

The trial ran on 2026-12-30 on one computer (macOS 27.3, arm64). It changed no code of Koba and added
no dependency. The real Koba was not used. The source of the trial and the raw numbers are in
[`terminal-trial/`](terminal-trial/).

## The three options

| | Option | What it is |
|---|---|---|
| A | Browser terminal | The package `ghostty` 0.5.0 from Hex (LiveGhostty). It has a LiveView component and a PTY. The trial used the pattern of its README: the LiveView starts the terminal and the PTY. |
| B | Inspect-only pane | What Koba has now. The button `Show the terminal` on the ticket page runs `rex capture --trim` one time and shows the last 45 lines as plain text. `Read the terminal again` reads again. A run in the mode `single` also has eight key buttons (`1 2 3 4 up down enter escape`). Each button runs `rex send-key`, waits 700 ms, and reads again. |
| C | Native Rex link | The button `Open in the Rex app`. Koba runs `rex client ls`, `rex block focus` and `rex -C APP do session.select`. The Rex app on the computer then shows the session and the pane. The person types in the Rex app. |

## Method

- A Rex session that the trial made (`rex new`, Rex 1.1.0-snapshot.3930) held one pane. The trial
  closed the session at the end.
- A scratch Phoenix application outside the repository served two pages on `127.0.0.1`:
  - `/term`: option A, with Phoenix 1.8.19, LiveView 1.2.18, Bandit 1.16.0 and `ghostty` 0.5.0. The
    PTY ran a small program on the same computer. It was **not** connected to the Rex pane. The Rex
    CLI has no command that attaches a PTY to a pane.
  - `/inspect`: a copy of option B. It runs the same `rex capture` command as `Koba.Work.Rex.screen/1`,
    keeps the last 45 lines, and has the same eight key buttons with the same 700 ms wait. With
    `?ms=N` it reads again each N milliseconds. Koba does not have this timed read.
- A headless browser (Chromium 143, Playwright 1.57.0) measured the pages. The phone-size viewport
  was the `iPhone 13` profile of Playwright: 390 pixels wide, touch on.
- A program printed one line with its time in milliseconds each 500 ms. The page compared this time
  with the clock when the line appeared. The browser, the server and Rex shared one clock.
- For a key, the page took the time of the `keydown` event and the time when the character appeared.
- For a connection drop, the page closed the LiveView socket for 5 seconds and opened it again.
- A Python script measured the time of each Rex CLI command.

## Numbers

All times are on one computer, with no network between the browser and the server.

### Latency

| Measurement | n | Median | 95 % | Maximum |
|---|---|---|---|---|
| A: key to display | 40 | 3.1 ms | 3.4 ms | 4.0 ms |
| A: new line to display | 30 | 2 ms | 5 ms | 5 ms |
| B: click on `Show the terminal` to display | 20 | 21 ms | 24.6 ms | 31.5 ms |
| B: age of the newest line at that display | 20 | 236 ms | 412 ms | 416 ms |
| B: updates in 5 s with no click | 1 | 0 updates | | |
| B: tap on a key button to display (phone viewport) | 5 | 767 ms | | 774 ms |
| B with a timed read each 1000 ms: new line to display | 31 | 502 ms | 998 ms | 1002 ms |
| B with a timed read each 250 ms: new line to display | 30 | 35 ms | 72 ms | 74 ms |
| `rex capture --trim` (one command) | 30 | 23.3 ms | 26.7 ms | 34.4 ms |
| `rex send` of a short text (one command) | 20 | 21.7 ms | 23.0 ms | 25.5 ms |
| `rex send-key` (one command) | 20 | 21.6 ms | 23.1 ms | 23.7 ms |
| `rex send`, then `rex capture` shows the text | 20 | 43.2 ms | 64.0 ms | see the note |
| C: `rex client ls` | 20 | 17.4 ms | 20.4 ms | 20.9 ms |
| C: `rex block focus` | 20 | 19.2 ms | 21.7 ms | 22.1 ms |
| C: `session.select`, and key to display in the Rex app | 0 | not measured | | |

Notes:

- The 767 ms of a key button of option B is the fixed wait of 700 ms, plus one `rex send-key`, plus
  one `rex capture`.
- With the 500 ms line program, the timed read each 250 ms gave a low age because the two clocks were
  in step. Expect an age from 25 ms to 275 ms for a line at a random time.
- In one of the 20 `rex send` tests, the text was not found in the capture in 5 seconds. The cause
  was not examined. A line wrap of the long input line is possible.

### Keys on a phone-size viewport

The program in the terminal printed each byte that it received.

| Key | A: browser terminal | B: inspect-only pane | C: native Rex link |
|---|---|---|---|
| Escape | Arrives as `1b` from a hardware key. No button on the page. | Button `escape`. Arrives as `1b`. | not measured |
| Control | `Control+c` arrives as `03` from a hardware key. No button on the page. | No button. | not measured |
| Arrows | Up arrives as `1b 5b 41`, left as `1b 5b 44`. No button on the page. | Buttons `up` and `down` arrive as `1b 5b 41` and `1b 5b 42`. No left or right. | not measured |
| Tab | Arrives as `09`. The focus stays in the terminal. No button on the page. | No button. | not measured |
| A letter with a `keydown` event | Arrives. | Not possible. Only the buttons send keys. | not measured |
| Text with no `keydown` event | **Does not arrive.** | Does not apply. | not measured |
| Width at 390 pixels | 47 columns. No sideways scroll of the page. | The page does not become wider than the viewport. | not measured |

- The page of option A has 0 buttons. A phone keyboard has no Escape, Control, arrow or Tab key.
  Thus these keys need a hardware keyboard, or Koba must add a row of buttons.
- "Text with no `keydown` event" is `insertText` of the browser. Many phone keyboards send text this
  way. The script of the package listens for `keydown`, paste and the end of a composition. It has no
  listener for plain `input`. The trial did not use a real phone, so the result on a real phone
  keyboard is not known.
- The key buttons of option B show only for a run in the mode `single`. A run with steps has no key
  buttons.

### Connection drop and return

| Observation | A: browser terminal | B: inspect-only pane (timed read each 1000 ms) |
|---|---|---|
| The page during the drop | No change. | No change. |
| The program during the drop | It continued. It was a child of the web server, with no viewer. | It continued in Rex. |
| After the socket returned | The page was empty for 15 seconds, and it got no new line. The server made a new, empty terminal and started no program. | A new line showed 29 ms after the return. |
| Lines written during the drop | Lost. A reload started a second program with an empty screen. 0 old lines showed. | All 9 lines showed. The largest gap between lines was 510 ms. |
| After a reload | A new line 50 ms after the reload, from the new program. Two programs then ran. | Same as a new page. |
| After the page closed | Both programs still ran 10 seconds later. Nothing could show them again. | Rex kept the pane. |

- With the README pattern, each mount of the LiveView makes a new terminal and a new PTY. The old
  program does not stop and no page can find it again. A design for Koba must keep the terminal in a
  process that is not the LiveView, and it must have a rule for the end of the program.
- The return of the connection in the Rex app (option C) was not measured.

## Comparison

| | A: browser terminal | B: inspect-only pane | C: native Rex link |
|---|---|---|---|
| Key to display | 3 ms, to a local PTY | 767 ms for one of eight buttons | not measured |
| New line to display | 2 ms, from a local PTY | Only after a click. Then 21 ms, and the newest line is up to 0.4 s old in the test. | not measured |
| Shows a Rex pane | No. It needs a bridge that does not exist. | Yes | Yes |
| Phone keys | Hardware keys arrive. No buttons. Text with no `keydown` did not arrive. | Escape, up, down, enter and 1 to 4 as buttons, in the mode `single` only | not measured |
| After a drop | Empty page. The program is lost to the viewer. | The next read shows the present pane. | not measured |
| What goes to the browser | Cells with colors, not escape sequences (from the package documentation; not examined on the wire) | Plain text, last 45 lines | Nothing. The text stays in the Rex app. |
| New code in Koba | One dependency with native code, a script of 377 kB with the LiveView code, a process that owns the terminal, a bridge to Rex, permissions for input | None | None |
| Works away from the computer | Yes, if Koba is reachable | Yes, if Koba is reachable | No. From code: the button changes the Rex app that is connected to the Rex server. It opens nothing on the device of the person. |

## Limits of the trial

- **Option C was not measured in the app.** The trial did not run `session.select`, because it
  changes what the Rex app of the owner shows. A headless test cannot see the window of a native app.
  Only the two CLI commands before it were timed.
- **Option A did not show a Rex pane.** It showed a PTY on the web server. The numbers of A are thus
  the best case of the component. A bridge to a Rex pane adds time: about 22 ms for each `rex send`
  and 23 ms for each `rex capture`, or the data connection of the Rex API (`data.connect`), which
  was not tried.
- **No network.** All measurements were on one computer. Latency over a tailnet or a phone network
  was not measured.
- **No real phone.** A headless browser has no screen keyboard. The trial sent hardware key events
  and one text event to a phone-size viewport. Safari on iOS and Chrome on Android were not tested.
- **Option B was a copy.** The trial did not press the buttons of the real Koba. The copy runs the
  same Rex commands. The real page also checks the permission and the run, which the copy does not.
- **The drop was a closed socket.** A lost network path with a timeout was not tested.
- One run only. No test on a second computer and no test with a second viewer.

## Recommendation

1. **Keep the inspect-only pane and the native Rex link. Do not add the browser terminal now.**
   Option A is fast, but the trial found three blocking defects for this use: it cannot attach to a
   Rex pane without a bridge, a connection drop leaves an empty page and a program with no viewer,
   and text with no `keydown` event did not arrive. It also sends input, which needs the separate
   scopes of criterion 4 first.
2. **A small change that fits this ticket (not built):** read the terminal again on a timer while the
   text is shown, for example each 1000 ms. The copy with this timer showed a new line after a median
   of 0.5 s and showed all lines after a drop. The cost is one `rex capture` (23 ms) for each viewer
   each second. A timer of 250 ms costs four captures each second.
3. **A second small change (not built):** read the terminal 100 ms to 200 ms after a key button, not
   700 ms, and read one more time later. In the trial the sent text was in the capture after a median
   of 43 ms.
4. If a later ticket wants input from a phone, add key buttons to the inspect-only pane first
   (Control+C, Tab, left, right). This keeps plain text in the browser and needs no new dependency.
5. Examine a browser terminal again only when Rex gives a supported stream of a pane to a server
   program, and after a design review of who owns the terminal process.
