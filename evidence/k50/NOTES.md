# K50: the look of the pages

Date: 2026-12-28. Browser: Chromium with Playwright. The data is invented, and the server was a copy with its own
test database.

| Page | 1280 pixels | 375 pixels |
|---|---|---|
| Models | `models-1280.png` | `models-375.png` |
| Run, with the model of each try | `run-1280.png` | `run-375.png` |
| Agents, with the link "Models" | `agents-1280.png` | `agents-375.png` |

- No page is wider than the screen. The first look found that the report was 758 pixels wide on a screen of 375.
  The report now moves from side to side in its card.
- A model that was saved on the page "Models" was there after a new load, at both widths.
- The copy gave the error 500 for some requests, and the second request was good. The log names the cause: the
  sandbox of the test database shares one connection between all requests. A normal Koba does not use this sandbox.
