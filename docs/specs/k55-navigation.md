# K55. Find daily work and configuration

Issue [#120](https://github.com/NakamaDevs/koba/issues/120). Target release `v0.32.0`. Part of [#119](https://github.com/NakamaDevs/koba/issues/119).

## Goal and limits

An owner can open a page without guessing which links lie beyond the screen.
Keep every address and access check. Change the menu in K6 and K25.
Use one list of destinations. Keep daily work in sight on wide screens.
On a phone, show the current area and a button for all destinations.
A ticket, task, computer or saved session belongs to its list.
The server has sign-ins. Only local Koba has saved sessions.
Use the existing notification and theme controls.

Organize daily work around one list and its selected ticket. Put schedules in Tasks.
Use one Settings area for repositories, computers, model choices, instructions and notifications.
Keep the existing addresses as deep links. Preserve access checks and existing task actions.
Use [the interface review](../interface-review.md) for the route inventory.

## Criteria

```gherkin
Scenario: K55-AC1 The owner changes pages
  Given the owner opened a list or a detail directly
  Then exactly one menu link marks the current area
  And the groups distinguish work, history, setup and computers
  And Back and reload keep the correct area

Scenario: K55-AC2 The owner opens the server
  Then the menu has Sign-ins and Sign out
  And it has no link to the local transcripts
  And a local menu has Sessions and no Sign-ins

Scenario: K55-AC3 The owner uses a narrow screen or a keyboard
  Then all destinations fit without horizontal scrolling at 375 and 1280 pixels
  And Escape dismisses the menu and returns focus
  And a click outside dismisses the menu

Scenario: K55-AC4 Keep the work in context
  Given a person is looking at one cycle or one repository
  When the person selects a ticket and opens its evidence
  Then the list and the ticket share one workspace
  And Back and reload keep the selected filters and item
  And a phone can return to the list with one action

Scenario: K55-AC5 One place for settings
  Then the main navigation separates Work, Tasks, History, Settings and Computers
  And setup pages have the same navigation and an active section
  And links to a detail stay in their parent area
```

## Proof

Check the shared layout in `test/koba_web/live/navigation_test.exs` and the server tests.
Check K55-AC3, Back and reload in Chromium. Use synthetic data in `evidence/gh119/`.
