# K38: Open the right tab of a step in the Rex app

Issue: [#76](https://github.com/NakamaDevs/koba/issues/76). Release: `v0.27.1`. State: in work. The checks with a real Rex are open.

## Goal

"Open in the Rex app" shows the exact tab and pane of the step that works. Each step in the list also has a button
for its own tab. The owner does not look for a tab in a long list.

## Cause

The button only selects the session of the ticket. Koba saves the tab (`window`) and the pane (`block`) of each try,
but the button does not use them. The button is also missing when no step works, and after the end of the run.

## Words

A **saved tab** is a try with a `window` and a `block` in the database. An **open tab** is a saved tab that Rex still
has. A try of Claude, of a program, and a correction ("fix") are all tries of their step.

## Decisions

1. **The newest try decides.** "Open in the Rex app" shows the tab of the try that works now. When no try works, or
   the open try has no tab yet, it shows the newest try with a saved tab. The button of a step has the same rule, but
   only for the tries of this step. The order is the order of the start, also for tries before "Start this step
   again".
2. **Koba never shows an older try in place of a closed one.** When the tab of the newest try is closed, the main
   button follows decision 5, and the step has no button.
3. **Koba finds the try at the time of the click,** from its database. The page sends only the run and the number of
   the step. So an old page cannot show an old try.
4. **The order is: find the app, focus the pane, select the session, bring the app to the front.** The focus is
   `rex block focus -s SESSION BLOCK`. The front is only for an app on this computer, as before. When no app is
   connected, Koba changes nothing in Rex.
5. **A closed tab is not an error.** When Rex does not find the pane, Koba still selects the session and brings the
   app to the front. When Rex does not find the session, the page says that the session is closed. Each other error of
   Rex stays an error with its text. After these errors, Koba selects nothing, and the app does not come to the front.
6. **The message names the tab,** with the same name as the tab in Rex:

   | Result | Text |
   |---|---|
   | The tab is open | `The Rex app shows 14 Automated tests` |
   | The tab is closed | `The tab 14 Automated tests is closed. The Rex app shows the session of the ticket.` |
   | The session is closed | `The Rex session of this ticket is closed.` |
   | The step has no saved tab | `This step has no tab in Rex.` |

7. **The main button is there for each run with steps on Rex that has a session and a saved tab.** This is also true
   between two steps and after the end of the run. "Show the terminal" stays as it is. When the terminal asks a
   question, the button in the question is the only main button.
8. **The state of the step that works is also a button.** This is the state of the open try with a saved tab: "works
   now", "starts", or "corrects a failure". It does the same as the main button. All other states stay text.
9. **A small button is on each step of the list with an open tab.** Its name for a screen reader has the name of the
   tab, for example `Open 14 Automated tests in the Rex app`.
10. **Koba asks Rex one time for all open tabs of the session,** outside the drawing of the page. It asks when the page
    opens, when a try gets a new tab, when the run ends, and after a click. Each event of an agent does not cause a
    question. Until Rex answers, and when it does not answer, the steps have no button. The main button stays.
11. **Only a click moves the view of the owner.** A new step, a new try, and the read of decision 10 focus nothing.
12. **All commands go to the Rex server of the run,** also on another computer.
13. **Without the right to act, there is no button and no read of Rex.** This is the rule of K17, and of the server mode
    in [K36](k36-sign-in-to-the-server.md). There, Koba also refuses the event, and no program starts.

## Limits

- When the owner closes a tab, the button of its step can stay until the next read. A click then follows decision 5.
- When the owner closes only the pane of the agent in a split tab, the page says that the tab is closed.
- "Stop the agent" closes the tab of the open try, as before. The step then has no button.
- An agent without steps has one tab. Its button stays as it is, with the text "The Rex app shows the session".
- A headless run has no tabs and no buttons.
- Koba does not open a closed tab again.
- The tests use a false `rex`. The owner tried the focus by hand on this computer. The error texts of a
  real Rex for a closed tab and a closed session are in the tests since 2026-12-28. A click with a real Rex, and a
  real Rex on another computer, are not proven yet, so #76 is open.

## Criteria

"Shows a tab" means that the false `rex` gets the focus of the pane of this tab, and then `session.select`.

```gherkin
Scenario: K38-AC1 The step that works now
  Given a run on Rex with the tabs "13 On main" and "14 Automated tests", and step 14 works
  When the owner clicks "Open in the Rex app"
  Then the Rex app shows the pane of "14 Automated tests"

Scenario: K38-AC2 The newest try
  Given step 16 works, and has the tabs "16 Release" and "16 Release (2)"
  When the owner clicks "Open in the Rex app", the state "works now", or the button of step 16
  Then each click shows "16 Release (2)", and no click focuses the pane of "16 Release"
  And a tab of a correction, such as "09 Local checks, fix 1", also counts as the newest try

Scenario: K38-AC3 No step works
  Given a run between two steps, a run that waits at its end, and a run that failed
  Then each one has "Open in the Rex app", and a click shows the tab of the newest try
  And a run whose open try has no tab yet shows the newest saved tab

Scenario: K38-AC4 The state of a step
  Given a step that works, and steps with the states "done" and "error"
  Then only the state "works now" is a button, and a click on it sends the same commands as the main button

Scenario: K38-AC5 The button of each step
  Given steps with an open tab, a step with a closed tab, a step without a tab, and a step whose newest tab is
    closed and whose older tab is open
  When the page has the answer of Rex
  Then only the steps with an open newest tab have a small button, with the name of the tab in its label
  And a click on it shows this tab

Scenario: K38-AC6 The order
  When the owner clicks one of the buttons, and the app is on this computer
  Then Koba focuses the pane, then selects the session, and then brings the app to the front
  And without a connected app, Koba focuses and selects nothing, and shows the error as before

Scenario: K38-AC7 A closed tab
  Given the owner closed the tab of the newest try
  When the owner clicks "Open in the Rex app"
  Then Koba selects the session, brings the app to the front, and shows the text for a closed tab
  And the button of this step goes away

Scenario: K38-AC8 Other errors
  Given Rex does not answer the focus, or the session is closed
  When the owner clicks a button
  Then the page shows the error of Rex, or the text for a closed session
  And Koba selects no session, and the app does not come to the front

Scenario: K38-AC9 The message
  When a click shows a tab
  Then the page says "The Rex app shows 14 Automated tests", with the name of this tab
  And for a second try, the text has "16 Release (2)"

Scenario: K38-AC10 Koba does not move the view
  Given an open page of the ticket
  When Koba starts the next step and a second try, without a click
  Then each new tab in the open session has --focus=false
  And there is no focus of a pane, no session.select, and no start of the app

Scenario: K38-AC11 Rex on another computer
  Given a run on the Rex server "mini"
  When the page opens, and the owner clicks a button
  Then each command of Rex has "-S mini", and the page shows the name of the tab

Scenario: K38-AC12 The read of the open tabs
  Given Rex does not answer the read
  Then the page opens at once, without step buttons and without an error, and has "Open in the Rex app"
  And ten events of the agent, without a new tab, cause no new read

Scenario: K38-AC13 No right to act
  Given a page of the server mode, or of a person that Koba does not know
  Then it has no button of this spec, the state "works now" is text, and no program starts
  And Koba refuses the event of each button

Scenario: K38-AC14 A wrong step
  When a page sends a step without a saved tab, or a text that is not the number of a step
  Then the page shows "This step has no tab in Rex.", and Koba sends no command that changes the view

Scenario: K38-AC15 The page in a browser
  Given a run with steps in a real browser, with a false rex, at 1280 and 375 pixels
  Then the buttons are visible, the keyboard reaches and presses them, and nothing is wider than the page
```

## Proof

The tests have the identifiers in their names. They use a false `rex` and a false `open`, and no real session of Rex.
`evidence/k38/NOTES.md` has the look in a real browser for K38-AC15, with pictures. It uses its own database, home
folder, and port.
