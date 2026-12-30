# K100: the timeline of releases on a phone

Date: 2026-12-30. Spec: `docs/specs/k100-release-timeline.md`, decision 10.

## What ran

A second Koba in the build `test`, with its own empty database in the PostgreSQL for tests and an empty workspace. It
had only example releases of the owner `example`: 4 releases of 2 repositories on 3 days, one release from a tag, one
release without the release before, and work that waits. The titles and one tag were long. It read no tracker and had
no key.

Playwright with headless Chromium opened `/releases?group=repository` and `/releases?group=area` at three widths, and
opened each closed part of the page.

## Result

| Width | Group | Width of the page | Elements wider than the screen | `h1` |
|---|---|---|---|---|
| 320 | repository | 320 | 0 | 1 |
| 320 | area | 320 | 0 | 1 |
| 390 | repository | 390 | 0 | 1 |
| 390 | area | 390 | 0 | 1 |
| 1440 | repository | 1440 | 0 | 1 |
| 1440 | area | 1440 | 0 | 1 |

An element in a box that scrolls by itself does not count. The long titles and the long tag go to the next line. The
navigation of a phone is at the bottom, as on the other pages.

- `releases-320-repository.png`
- `releases-390-area.png`
- `releases-1440-repository.png`

## Limits

- At 320 pixels, the table "Waiting time and faults" is wider than its box, and the box scrolls to the side.
- Only the light theme ran.
- The first try used a port that another preview already had, so its numbers were of another page. That result was
  discarded, and the numbers above are from the second try on a free port.
