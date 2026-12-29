# K45: notes

Date: 2026-12-28. Spec: [K45](../../docs/specs/k45-see-what-jido-does.md). All data is invented.

## The code of Studio (K45-AC12)

An agent read the commit `63e2effd11ca226f0e01eddfcb90d909efab6d01` before a tool of Elixir used it. Git gives the date
2026-12-13, 00:06 UTC, so the commit was 15 days old. The agent read `mix.exs`, the router, the access, the pages for the
agents and the turns, the reads of Jido, and the scripts of the pages. It searched all files in `lib/` and `priv/` for
the points of this table.

| Question | What the code does |
|---|---|
| Does it start a program, or use the network? | No |
| Does it write a file or to a database? | No. `priv/` has an old migration, and nothing uses it |
| Does it run text as code (`eval`)? | No |
| Do the pages load something from another site? | No. The style and the script are in the page |
| What does it keep in the browser? | The state of the side menu and the theme, in `localStorage` |
| What does it start? | One process, which keeps the last 512 turns in memory |
| What does it read of an agent? | Names, versions, states, and the number of fields. It does not show a value of a field |
| Can it change something? | Only with the access level `all` and a list of signals. Koba sets neither of them |

`priv/static/` has older scripts, and no code of `lib/` uses them. The package compiles with Phoenix 1.8.19 and
Jido 3.0.0-beta.3 of Koba, and `mix.lock` got only one new line.

## The same answers as before (K45-AC3)

A temporary test ran the save function of `main` and the new one side by side, on the same kind of agent. The answer or
the exit was the same in all 12 cases: Jido does not run, a good save, a second save, data that Jido refuses, an agent
that stands still, a refused new agent, a write that the database did not run, a refused write of a turn, the save after
it, a turn that is too slow, and two more good saves. The test is not in the repository, because it needs the old code.

## What the look at Jido showed

- **After a refused write in the middle of a turn, the ticket stays blocked.** Jido does not know if the write is there.
  It then refuses each later save of this ticket until Koba starts again. `main` does the same, so this change did not
  cause it. On `/jido`, such a save has the text "Koba could not start the agent of this ticket". This needs a ticket of
  its own.
- Studio calls such a turn "Indeterminate" and not "Failed". It says "Failed" for refused data, and for a write that the
  database did not run.
- One save makes many small writes, and Jido reports only a part of them. "Saves" counts the ones that Jido reports.

## The look in a browser (K45-AC14)

Koba ran on port 4277 with a database, a home folder, and data of its own, in Chromium 139.0.7258.5 with dark colors.
An agent looked at each picture. No page is wider than the window, the console had no error, and no page asked another
site for something. An invented private text in a refused save was on no page. The link from `/jido` to Studio and the
way back worked in both sizes.

| Page | 1280 pixels | 375 pixels |
|---|---|---|
| Jido, with four failures | [picture](jido-1280.png) | [picture](jido-375.png) |
| Studio: the agents | [picture](agents-1280.png) | [picture](agents-375.png) |
| Studio: one agent | [picture](agent-1280.png) | [picture](agent-375.png) |
| Studio: a failed turn | [picture](failed-turn-1280.png) | [picture](failed-turn-375.png) |

On a narrow window, the owner must move the menu to the side to find "Jido", as for the other last entries. A white word
in the menu is only the place of the mouse.

## The app for a server (K45-AC7)

`sh scripts/server/proof.sh images` passed for linux/arm64 and linux/amd64. Its new check found no file of Jido Studio
in the app. In a copy of the repository, a build for production also passed without the package, with only `/jido` and no
address of Studio in the list of addresses.

## Not tested

- The memory that agents need when they stay for 1 hour with many tickets.
- The pages with light colors, and with real tickets.
- The other parts of `mise run verify:server`, and the full `mise run verify`. Step 9 runs `mise run verify`.

## The tests

`mix precommit` passed on 2026-12-28 with the final code: 1,140 tests, 0 failures, in 838 seconds.

## After the review

- **The time was wrong.** A save of an agent that stands still failed after 5 seconds, and the page said 40 seconds. Jido
  has its own limit of 5 seconds to find the agent. The page now says "The agent did not answer in time." for a limit of
  Jido, and 40 seconds only after the full wait for a turn. A test with the real wait looks at the time and at the page.
- **A crash in the start had the wrong reason.** It now has the reason of its step. Jido 3.0.0-beta.3 makes an answer of
  each crash that we could cause there: a part of Jido that is away, or that ends during the call. So the test uses an
  invented crash.
- **The branch and `main`:** the branch and version 0.30.0 were joined in a copy, without a commit. Only `CHANGELOG.md`,
  `README.md`, and `docs/specs/README.md` had conflicts. 368 tests of the tickets and the pages ran there, and 1 failed,
  because the copy had no built style file. Later, the branch itself went on top of
  version 0.31.0: the line of K45 is under "Unreleased", and all lines of `main` stay. `Koba.Keeper` now starts the
  memory of the failures, as each part that the pages do not need, so its error does not end Koba.

## After the second review

- **The page Jido had no notifications button.** Each other page of Koba has it since version 0.31.0. The group of the
  page Jido in `lib/koba_web/router.ex` did not load it, and now it does. A new test opens the page and presses the
  button. It failed before the correction.
- **The two pictures of the page Jido are new,** from 2026-12-29, in Chromium 139.0.7258.5 with dark colors. The button
  is in both sizes. It opens the panel, and Escape closes it. No page is wider than the window, the console had no error,
  and no page asked another site for something. The way to Studio and back worked in both sizes. The six pictures of
  Studio are the old ones, because this correction does not change Studio.
- For these two pictures, a temporary script started only the pages, the agents, and the memory of the failures, on port
  4277 with a new database. It did not start the parts that read GitHub or start work. The turn with the text "40 seconds"
  had a shorter wait of 100 ms, so that the look was fast.

## After the third review

- **The release of the owner did not build.** Version 0.31.0 brought the release of the kind `local`, which
  `mise run local:update` builds. It needs the addresses of Studio, but `mix.exs` gave it no package. Now it has the
  package. The test demanded the wrong list. It now also demands `:local`, and it failed before the correction.
- **The build (K45-AC7).** On 2026-12-29, in a copy of the files, with `MIX_ENV=local` and the `mix` commands of
  `scripts/local.pl`, up to `mix release`. The build passed. The release has `jido_studio-1.0.0` and Jido
  `3.0.0-beta.3`.
- **The start.** This release ran on port 4288, with its own new database, home folder, and empty workspace, and with
  false programs for `gh`, `rex`, and the agents. The migrations ran with `Koba.Release.migrate`. One invented ticket
  was saved, and then Jido refused a second save.

  | Address | Status |
  |---|---|
  | `/jido`, `/studio`, `/studio/agents`, one agent, and its turns | 200 |
  | `/studio/components` | 404 |

  The limit of an idle agent was 60 minutes.
- **The browser.** Chromium 159.0.8154.6 at 1280 and 375 pixels, with dark colors. `/jido` showed the refused save. Its
  link opened the turn in Studio, with the outcome "Failed". "Open Jido Studio" and the link of the agent worked. No page
  was wider than the window, the console had no error, and no page asked another site for something.
- The log had only the errors of the reader of GitHub, because the false `gh` gives no token.
- **The images of a server.** `mise run verify:server images` passed again with the new `mix.exs`, for linux/arm64 and
  linux/amd64. The app still has no file of Studio.
- Not tested: `mise run local:update` itself, because it builds only a commit that GitHub has, and it changes the Koba
  of the owner.
