# Evidence of K53

Date: 2026-12-28. All data is synthetic.

- **Tests:** the new tests failed against the code before each change, and pass with it.
- **Browser:** headless Chromium with an own database, at 1280 and 375 pixels. No page is wider than the screen, and the
  console has no error.
  - `read-tickets-*.png`: 12 repositories failed, for two reasons. The text has 10 names and "And 2 more."
  - `notice-*.png`: the notice about the Linear key as a server shows it. The server mode needs a sign-in, so the test put
    the HTML of the server into the page Tickets. This is not a look at a real server.
- **A real token of a server:** the coordinator read a private repository with the client of `b496123`. All 193 tickets
  came back without an error: 192 with "the board is not known", and 1 that is on no board.
- **Not proven:** the refused checks of pull requests with a real token.
