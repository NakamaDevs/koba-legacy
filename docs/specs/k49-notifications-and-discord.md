# K49: Keep each notification, and ask the owner in Discord

Issues: #86, and part 1 of #104. Release: `v0.31.0`.

## Goal

Koba keeps each notification until the owner acts on it. When the owner is away, a question or a failed run also
comes to the Discord thread of its project.

## Decisions: the notifications

1. **A table keeps them.** Each one has its source, a short text, one address in Koba, its time, a count, and a
   state: new, seen, or done.
2. **Sources:** a run with steps that needs an answer, failed, waits for another person, or is done; the end of a
   review; a warning of a task (K14); and a computer that disconnected. A board (K44) gives only its warnings.
3. **The same event is one notification.** A repeated one gets a count and the newest time, and is new again. After
   it is done, the next event makes a new one.
4. **Koba compares the notifications with the runs.** It marks a question as done when no question of the run is
   open, a failed run when it goes on, and a warning when it is resolved. So each way to answer counts: the page, the
   API, and the terminal. Koba also does this at its start.
5. **A computer counts as disconnected after 60 seconds without a connection.** A short break of the network and a
   new start of Koba give no notification. A removed computer gives none, and its old one is done.
6. **A button next to the theme shows the number of open ones** and opens a panel with the newest 10. The page
   `/notifications` has the open ones and the done ones. The panel marks what it shows as seen.
7. **A notification gives no new right.** Its link opens the place that has the action. Only a person who may act can
   mark one as seen or done.
8. **Koba deletes done ones after 90 days.** An open one stays.
9. **The notification of macOS opens its place with a click** when the program `terminal-notifier` is there. Without
   it, macOS shows the text as before, and a click cannot open Koba. `KOBA_NOTIFICATIONS=off` turns off only this one.

## Decisions: Discord

10. **Koba sends a message only for a repository that the owner turned on,** on the page of the notifications. Each
    one is off at the start. This is the permission for all these messages. An agent must not turn it on.
11. **Only a question and a failed run go to Discord.** What occurred before the owner turned it on does not go.
12. **The thread** is the one in `discord.threads` with the name of the repository, or else of its first Linear
    project that has a thread. Without one, it is the new optional field `discord.feed`. The page shows which one,
    before the owner turns it on.
13. **Koba waits one minute, and then puts all that waits for a thread in one message.** A question with an answer in
    this minute sends nothing.
14. **When a question has its answer, or a failed run goes on,** Koba says so in the same thread. Oshaberi cannot
    change a message, so this is a second message.
15. **A private ticket gives only its number, the kind, and the links of decision 22.** No name, title, or question. A
    ticket is private when GitHub did not say that its repository is public, and also when it is a Linear ticket.
16. **A public ticket gives** the repository, the number, the title, the first open question, and a link. Koba removes
    the paths of the computer and the signs that Discord reads as a mention or as a format. The text of an error stays
    in Koba.
17. **The link uses the new optional field `discord.page`,** an https address that works on a phone, for example the
    one of `tailscale serve`. Without it, the message has no link.
18. **Koba saves the text and the key before it sends.** After a new start, it sends the same text with the same key,
    and Oshaberi delivers it one time.
19. **Delivered means that Oshaberi says `delivered`.** Koba tries 5 times, after 1, 2, 4, and 8 minutes. Then the page
    shows the reason and a button to try again.
20. **When the owner turns a repository off,** Koba sends nothing more for it, also not what waits.
21. **A server (K36) sends nothing,** because no agent works there.

## Decisions: the way back

The owner asked for this on 2026-12-28.

22. **Each message has a link to its ticket,** `/notifications/<number>`. This address has no name of a repository, so a
    private ticket can have it too. It marks the notification as seen and opens the ticket, which shows the state now.
23. **A run on Rex has a second link,** `/notifications/<number>/rex`. Koba shows the newest tab of the run in the Rex app
    of its computer, and then opens the ticket. The panel and the page have the same link.
24. **The link is one of Koba, and not of Rex.** In Rex 1.0.3, the only `rex://` addresses that we found pair a device and
    open the settings. None selects a session.
25. **Only a person who may act can move the focus of Rex,** as with the button on the ticket. Koba does it when the page
    is connected, so a preview of the link does nothing. From a phone, Rex changes on the computer and not on the phone.

## Limits

- An agent with one conversation (K17) gives no notification, as before. The page starts only runs with steps.
- Oshaberi keeps the promise of "one time" for a key. Koba cannot prove it.
- Koba does not see a computer that disconnected while Koba was off.

## Later

- Part 2 of #104: an answer from Discord.
- A finding of an owner task (#85), and the page of the day (#82).
- Notifications of the browser (#87).

## Criteria

```gherkin
Scenario: K49-AC1 After a new start
  Given a run that stopped for a question
  Then its notification is in the database, one time, with a link to the ticket

Scenario: K49-AC2 The same event
  When a computer disconnects five times
  Then there is one notification with the count 5

Scenario: K49-AC3 An answer closes the notification
  When the owner answers on the page of the ticket
  Then the notification is done

Scenario: K49-AC4 The panel
  Then the button shows the number of open ones
  And the panel works with the keyboard and at a width of 375 pixels

Scenario: K49-AC5 No new right
  Given a person who may not act
  Then this person cannot mark a notification, and cannot turn on Discord

Scenario: K49-AC6 The end of done ones
  Then Koba deletes a done one after 90 days, and keeps an open one

Scenario: K49-AC7 Off at the start
  Given a repository that the owner did not turn on
  Then nothing goes to Oshaberi

Scenario: K49-AC8 One message for each stop
  Given a repository that is on
  When a run stops for a question, and Koba starts again
  Then Oshaberi gets one key, and the page shows the delivery

Scenario: K49-AC9 Several stops
  When two runs of one thread stop in one minute
  Then there is one message

Scenario: K49-AC10 The answer
  When the owner answers after the delivery
  Then a second message says so
  And an answer before the delivery sends nothing

Scenario: K49-AC11 A private ticket
  Then the message has only the number, the kind, and links without a name

Scenario: K49-AC12 A failed delivery
  Then the page shows the reason, and the owner can try again

Scenario: K49-AC14 The way back to the ticket
  When the owner opens the link of a message
  Then the page of the ticket opens, and the notification is seen
  And the link of a private ticket has no name

Scenario: K49-AC15 The way to Rex
  Given a run on Rex
  When the owner opens its second link
  Then the Rex app shows the tab of the run, and Koba shows the ticket
  And a person who may not act changes nothing in Rex

Scenario: K49-AC16 A click on the notification of macOS
  Given the program `terminal-notifier`
  Then a click opens the notification in Koba

Scenario: K49-AC13 A review, a warning, and a computer
  Then each one gives a notification with its link
```

## Proof

The tests have the identifiers. They use a false Oshaberi and send no real message. The look of the page is in
`evidence/k49/`.
