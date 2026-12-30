# K100: Show a timeline of releases with the tickets of each one

Issues: [#151](https://github.com/NakamaDevs/koba/issues/151) and [#185](https://github.com/NakamaDevs/koba/issues/185).
Release: the page is in `v0.32.4`. The Linear sources of the area are not released yet. State: in work.

## Goal

The owner sees what went out on each day, in which repository, and what kind of work it was. Koba only reads: it makes
no release and no tag here. The release tasks of the queue are in [K86](k86-release-in-the-queue.md).

## Words

- A **release** is a GitHub Release, or a tag that matches the `production_tag` of the `flow` of its repository.
- The **area** of a change is the part of the product that it changes, such as web, mobile, or server.
- **Work that waits** is on the default branch of the server, and no release has it.

## Decisions

1. **Koba reads the GitHub Releases of each repository.** For a repository without a Release, it reads the tags that match
   its `production_tag`. A repository with a Release does not use its tags. It keeps the name, the date, the commit, the
   link, and the source: `release` or `tag`.
2. **A repository can have its own pattern.** The `flow` of a repository in `koba.json` wins. The `flow` of the workspace is
   for the other repositories. Without a pattern, no tag is a release.
3. **The changes come from the clone on this computer:** the commits between the release and the release before it, and
   the pull requests that Koba already knows. A ticket comes from a pull request, or from a line such as `Refs #7`,
   `Fixes #7`, or `Refs APP-7` in a commit. A change without a ticket is in its own list.
4. **Koba says what it cannot read:** no clone, no release before, a commit that the clone does not have, and more than
   500 commits.
5. **The kind of a change** is new (`feat`), fixed (`fix`, or the label `bug`), or other work. One new change makes the
   ticket new.
6. **The area comes only from data that exists. The first source that has a value wins:**

   | Order | Source | Example |
   |---|---|---|
   | 1 | The label `component:NAME` of the ticket. In Linear, this is the label `NAME` in the group `Component` | `component:server` |
   | 2 | The first name in the line `Parts:` of the ticket | `Parts: apps/web` |
   | 3 | The scope of a commit or of the title of a pull request | `feat(api): ...` |
   | 4 | The project of the ticket in Linear | `Server` |

   The order is from the most exact source to the most general one. A change without a ticket has only source 3. Koba
   does not guess: a change without a value is in the group "No area".
7. **Work has the page Releases.** It has one timeline for all repositories, the newest day first, in the time zone of
   this computer. The owner can filter by repository and by day, and group a day by repository or by area. A group can
   show the work that waits.
8. **The page of a ticket shows the first release that has it,** or that its work waits, or that no release has it.
9. **`koba page releases`, `/api/pages/releases`, and the tool `page` of MCP give the same data.**
10. **The page has the layout of the other pages.** No part is wider than the screen of a phone or of a computer.

## Limits

- Koba keeps the 30 newest releases of each repository current.
- The labels and the project of a Linear ticket are in the reads of the tracker after this change. Koba reads a saved
  release again only when its commit or the release before it changes. So an older release can stay without the area of
  Linear.
- A label in a group of Linear has the name `GROUP:NAME` in Koba.
- A repository without a clone on this computer shows its releases without changes.

## Criteria

```gherkin
Scenario: K100-AC1 Two tag patterns in one workspace
  Given a workspace with the pattern "v*", and one repository with its own pattern "prod-*"
  When no repository has a GitHub Release
  Then each repository has only the tags of its pattern as releases, with name, date, commit, and link

Scenario: K100-AC2 Linear tickets with production tags
  Given a repository with tickets in Linear, and tags as releases
  Then a release has the Linear tickets of the commits since the tag before
  And the area of each ticket comes from the label, then `Parts:`, then the scope, then the project of Linear
  And a ticket without these has no area
  And the work after the newest tag waits for a release

Scenario: K100-AC3 GitHub issues with GitHub Releases
  Given a repository with GitHub issues, GitHub Releases, and version tags
  Then Koba reads the Releases and not the tags
  And a release has the tickets from `Refs #7` and `Fixes #8`, with their kind and area
  And the commit of a version is not a change

Scenario: K100-AC4 An error of GitHub
  When GitHub does not answer for a repository
  Then the saved releases stay, and Koba counts the repository as not read
```

## Proof

`test/koba/release_history_test.exs` has K100-AC1 to K100-AC4. Only a browser can prove decision 10. It is not a
criterion, because no test can have it. `evidence/k100/NOTES.md` has the look at 320, 390, and 1440 pixels.
