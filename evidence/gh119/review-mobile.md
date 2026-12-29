# Two minutes after a night away

Source review on 2026-12-29. This is a design proposal. The browser was not open.
The examples use fictional tickets. Check the interaction at 320, 375 and 1280 CSS pixels.

## What the owner needs

**0–20 seconds.** Show what changed, what needs a decision, and which sources are old.
Use the last visit on this device as the start of the interval.
With no saved visit, show the latest known work and its date.
Never call an old or missing observation new work.

**20–60 seconds.** Show the first ticket that needs this owner.
Give a direct question first place. Next show a failed check or a dependency the owner can act on.
Then show overdue work, high priority, and other changes. Make the order visible.
Keep the owner's explicit selection above this order. On desktop select the first row only on first entry.
On a phone show the first row in full and keep the list visible until the owner opens it.
No decision or start follows a selection.

**60–120 seconds.** Open the evidence for one specific try. Show the last accepted result and the current obstacle.
Give one primary action, such as Review decision or Inspect failure.
Give one secondary action, such as Open issue or Return to list.
Offer Resume only where Koba knows the original run, its open step and the owner's authority.
Show the exact ticket and step before the owner confirms. A new run needs a separate choice.

## Layout

On a phone, put the selected ticket, state, owner, date and one next action on one screen.
Use a short header. Keep Search and Repository above the list. Put other filters in one disclosure.
Retain the current filter chips and count when that disclosure closes.
Open the ticket in a single pane. Return to the same row, scroll position and keyboard focus.

On desktop, keep a short list on the left and the selected ticket on the right.
Show the next action and the relevant evidence above the fold. Use the same URL and state as the phone.
Keep the full board for work across repositories. Show schedule, older drafts and cleanup on request.
Remove repeated navigation, generic advice, the seven-column phone table and the default list of 20 steps.

For each step show a label and its result. For example, **7 Code passed · 9 Checks failed · 9 Fix active**.
Show the run and try beside the selected result. Put earlier tries and other steps behind a disclosure.
Keep an unknown result distinct from a skipped step and a pass. Never infer a pass from a later step.
Use text and an icon for each state. A person must understand it without color.

## Changes in order

1. **Keep the selection when work changes.** `delivery.ex:93–104` selects only from visible rows.
   `home_live.ex:65–102` clears the ticket when a refresh removes the row.
   A resolved question can remove the ticket while the owner reads the evidence.
   Resolve the selection by repository and ticket before applying the list filters.
   Keep the selected result and show why the ticket left the list.
   Test a decision that closes, a changed priority and an issue that leaves the cycle.
   A missing ticket must show its own unavailable state. Never select a different ticket automatically.

2. **Keep the same work across navigation.** `home_live.ex:144,253–272` resets scope on Ticket board.
   Full ticket and the agent link omit the evidence and the return path.
   `ticket_live.ex:66–78` returns to a board without the previous search or cycle.
   Carry a validated local return state and the run and attempt IDs across these links.
   Test a search for a high priority issue, its third try, Full ticket, Back and reload.
   The same repository, cycle, search, selected issue, try and list position must remain.
   Reject any return target outside Koba. A link to the queue must point to the exact queue line.

3. **Separate age, failure and uncertainty.** `ticket_live.ex:7–25` reads the tracker only on mount.
   Its status can differ from Work after a new read. `home_live.ex:137–151,236–240` can show an empty list
   with no saved read. The selected phone pane hides the time of the last read.
   Update the ticket on a tracker change. Keep the last good result with its time when a read fails.
   Show no saved read, no matches, no priority and unknown cycle as separate conditions.
   Test one stale repository beside one recent repository and a first visit without any observations.

4. **Make the next action match the state.** `work_components.ex:107–132` offers Start on a queued ticket.
   A stopped attempt can appear as Needs repair in `delivery.ex:146–151`.
   Show the reason for a stop. A deliberate stop needs a review before another start.
   Keep an active run's current step visible on Work. A completed ticket must not offer a new run by default.
   Test blocked, queued, stopped, failed and ended work. Check a visitor and a read-only server.
   The screen must never imply permission to send a command or approve a decision.

5. **Put evidence beside the decision.** `history.ex:67–92` expands the latest try even with no explicit selection.
   `timeline.ex:90–149` can put 12 attempts between a decision and the agent controls.
   `ticket_live.ex:109–156` puts agent context below the complete list.
   Show one current result and the last useful check. Let the owner expand other results.
   Test a failed check, a later pass and an old replaced attempt. Preserve the original run on each link.
   A selected result with no artifact must explain what is missing. A foreign attempt must stay unavailable.

6. **Make the phone path usable.** `tickets_live.ex:221–273` puts state and action after seven columns.
   `tickets_live.ex:130–185` can show all repository names before the ticket list.
   Use a compact list with the state and blocker below each title. Show repository filters on request.
   In `layouts.ex:55–76` the sticky header has two rows. The 80-pixel offsets in
   `home_live.ex:248` and `timeline.ex:61,99` can place the focused result behind it.
   Measure the header height or keep one sticky row. Let long names and titles wrap.
   Test a long repository, a long token in the title, an alert and a keyboard-only path at 320 pixels.
   Check that a person can read the blocker and select its action without horizontal scrolling.

## Failure cases

Night work can include duplicate Linear tickets across repositories. Keep a separate action per clone.
Show one issue count and the number of copies. Never move a decision to another clone.
One run can contain many tries. An older success does not certify the current revision.
An old checkpoint can move a ticket out of scope. Keep its evidence visible with a clear status.
Keep a first visit and a failed tracker read distinct from a quiet night.
Updating the list must not interrupt typing or replace a decision while the owner reads it.

Check reflow and keyboard focus against [W3C Reflow](https://www.w3.org/WAI/WCAG22/Understanding/reflow.html)
and [W3C Focus Not Obscured](https://www.w3.org/WAI/WCAG22/Understanding/focus-not-obscured-minimum.html).
