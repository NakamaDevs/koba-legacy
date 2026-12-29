# K60. Start on the current cycle

Issue [#128](https://github.com/NakamaDevs/koba/issues/128). Part of [#119](https://github.com/NakamaDevs/koba/issues/119).
Use the existing cycle rules of [K47](k47-current-cycle-first.md).

## Goal

Open Home to see the priorities of the current cycle and work that stopped moving.
Read only saved data. An observation is a reason to check the work. It cannot permit a merge or release.

## Decisions

- Show confirmed cycle membership separately from an unknown cycle. Count the same tracker link only once.
- Open Work with the current cycle and focus on Urgent, High, overdue and due in the next seven days.
  Use the UTC calendar date. Keep missing dates unknown. Use the saved all-open preference if present.
  Keep the priorities API and the K47 summary below. Use the same priority and date order.
  Keep separate repository entries for actions that require a specific clone.
- Make the cycle and focus independent. Search by title, repository and identifier. Limit the query to 160 characters.
  Show 25 rows at first. Restore filters on reload. Keep the selected ticket and evidence in the same view.
  Show an unavailable selection if a filter excludes it. Never silently change the repository.
- Give the blocked list to the operator. Reserve Decisions for an explicit product choice, cost or public scope.
  A board status, permission prompt, test failure or wait for a push cannot establish that a decision is needed.
  Count a reported wait for a person, a block, a stale ticket and an open question as work that needs attention.
  Do not count them as requests for the owner.
- Show open drafts with no update for 14 days, including drafts without a ticket.
  Reuse the threshold of K10. Use the last observation to calculate the age.
  Report unknown dates separately. An old or missing observation cannot certify that the list is clear.
  Show the first assignee when the source gives one. A person can inspect all drafts without leaving Home.
- Share the calculation with the `home` API, CLI and MCP.
  Keep the first list short. Load no additional tracker data on a page request.

## Criteria

```gherkin
Scenario: K60-AC1 Current priorities
  Then Home counts confirmed tickets once and reports unknown membership
  And an urgent blocked ticket comes before other urgent work
  And each priority opens the ticket in Koba and explains its next step

Scenario: K60-AC2 Old drafts
  Then Koba finds an old draft without a ticket and shows its last read and assignee
  And a new draft, a merged change and a pull request ready for review stay out
  And missing or old data remains visible as a limit

Scenario: K60-AC3 The same answer everywhere
  Then the page and home API agree after a new observation
  And initial lists fit a phone and a desktop, even with long titles
  And a large collection has a bounded first view and access to all items

Scenario: K60-AC4 Find work from one page
  Then focus includes urgent, high, overdue and due within seven days
  And changing cycle, order and search keeps the other filters
  And one action shows all open work

Scenario: K60-AC5 Only real decisions reach the owner
  Then Decisions requires an explicit product, cost or publication question
  And a permission prompt, blocked test or board status stays out
  And a failed latest attempt appears as stuck even if the agent still reports active
  And a later passing attempt removes that failure from the stuck list
```

## Proof

Use a fixed clock, a saved tracker read, a saved pull request read, a LiveView test and a browser.
Include an empty workspace and two repositories with the same ticket link.
