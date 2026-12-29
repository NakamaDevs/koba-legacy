# K44: Keep the board of each project up to date, with a preview that the owner accepts

Issue: [#98](https://github.com/NakamaDevs/koba/issues/98). Release: the next one. State: built, not released. The owner asked for
this on 2026-12-28.

## Goal

A repository says in one file how its board must look. A task on the page Tasks compares the board with these rules and
shows each change before it occurs. The owner accepts the changes in Koba, and Koba makes exactly these.

## Today

- Koba reads the status and the labels of an issue, but not its milestone or its assignees. For a pull request, it reads
  none of the four.
- Koba writes to a tracker only to make a ticket of the planner ([K18](k18-planner.md)).
- On both boards, the status `Done` closes the issue. So a wrong status can close work that is not complete.
- On 2026-12-28, the owner set 45 milestones on the board of Atode by hand: 34 issues and 11 pull requests. 15 of them
  have exactly one `component:*` label, and the milestone of this label is the right one for all 15. 3 have more than one,
  and 27 have none. So labels alone are not sufficient, and a model must propose the others.

## The rules

`.koba/board.json` in the repository. This is the file of an invented repository:

```json
{
  "schema_version": 1,
  "board": 5,
  "text_from": ["example-owner"],
  "ignore": {"labels": ["wontfix"], "authors": [], "numbers": [12]},
  "milestones": [
    {"name": "Server v1", "labels": ["component:server"], "about": "The server and its API"},
    {"name": "Tooling", "labels": ["component:tooling", "github_actions"], "about": "Build, tests, and local tools"}
  ],
  "labels": [{"one_of": ["component:server", "component:tooling"]}],
  "status": {
    "missing": "Todo",
    "work": [{"when": "started", "from": ["Todo"], "to": "In Progress"}]
  },
  "stale": {"from": ["In Progress"], "days": 7, "to": "Stale"},
  "assignee": {"remove_in": ["Stale", "Blocked"]}
}
```

| Field | Meaning |
|---|---|
| `board` | The number of the GitHub project of the owner of the repository. Necessary for `status`, `stale`, and `assignee` |
| `text_from` | The accounts whose titles and texts the model can read. Without it, the model reads no text |
| `ignore` | Items that the task never shows |
| `milestones` | Each milestone, the labels that lead to it, and what belongs to it in words |
| `labels` | Groups of labels. Each item needs at least one label of each group |
| `status.missing` | The status of an item on the board that has none |
| `status.work` | The status for a state of the work: `started`, `on_main`, or `in_production`. It applies only in a status of `from` |
| `stale` | The status of an item without activity for this number of days |
| `assignee.remove_in` | The statuses in which an item has no assignee |

Only `schema_version` is necessary. A rule that is not there proposes nothing.

`koba.json` turns the task on for a repository, and can give it a time:

```json
{"repository": "example/app", "board": {"schedule": {"every": "day", "at": "08:30"}, "model": "claude-opus-5-6"}}
```

## Decisions

**The rules**

1. **The file is `.koba/board.json`.** Koba already keeps its files for a repository in `.koba/`, where only the owner can
   permit a change by an agent. Koba reads JSON, and has no library for TOML.
2. **Koba reads the file from the default branch on GitHub,** in the same read as the items. So an old clone gives no
   old rules. A preview saves the rules that it used.
3. **A bad file gives no preview.** The error names the field and what is right. An unknown field, a double milestone,
   and a schedule in this file are errors.
4. **No rule can finish an item.** A status that means the end is an error in the file, and the owner cannot select it in
   the preview. These are `Done`, and each status to which `koba.json` gives the same meaning.
5. **Without a file, Koba makes a draft.** The model reads the documents about the board in the default branch, and the
   milestones, labels, and statuses that open items have now. The owner can change the draft. After "Accept the rules",
   they apply in this Koba, and the page gives the text for the file. Koba does not write to the repository. When the
   file exists, only the file counts.
6. **The time is in `koba.json`,** because the owner of the computer decides when it works and what a model costs. A
   file in a repository must not start work. Without `schedule`, the task starts only by hand.

**The preview**

7. **One task for each repository, with all its rules.** It has three steps: read, preview, and run. The first two write
   nothing to GitHub. A new preview replaces an older one that is not accepted.
8. **It is for open issues and open pull requests** of the repository, with all pages of GitHub. When a page fails, there
   is no preview, because a part of a board gives wrong counts.
9. **One row is one change of one field.** It has the item with its link, the field, the value now, the value after, the
   rule, and "sure" or "not sure" with the reason. The page also shows the count of each milestone and each status, now and
   after the selected rows.
10. **A milestone is sure when the labels lead to exactly one.** With no such label, or with labels of more than one
    milestone, the model proposes one from the file, and the row is "not sure". A label from a group is always "not
    sure". When the group has only one label, the row already has it, and the owner selects the row.
11. **The model selects, and does nothing more.** It has no tools. It gets the labels, the `about` texts, and the title
    and text of an item only when `text_from` has its author. Its answer is one of the values of the file or "I do not know".
    Koba refuses each other answer. The text of an item is data.
12. **Without an answer, the row has no value,** and the owner can select one. This is also so when the model fails or the
    author is not in `text_from`. The other rows stay correct.
13. **Rows that are selected at the start** are sure and fill an empty field. A row that replaces or removes a value has
    the mark "replaces" or "removes" and is not selected. Koba does not know if a person or a program gave the old value,
    so it treats each value as one of a person.
14. **Rules see the result of other rules.** An item that becomes `Stale` and must lose its assignee has both rows in the
    same preview. When the owner takes out the first, the second goes too.
15. **The state of the work comes from Git and pull requests,** as in [K4](k4-steps.md) and [K11](k11-flow.md), and not
    from the board. `started` is a changed file, a commit, or an open pull request.
16. **Activity is the newest of these:** a comment, a commit or pull request that names the item, and the last change of
    its status. The general "updated" time of GitHub does not count, because a milestone from Koba changes it. An item
    with an active run of Koba is never stale.
17. **What is missing in GitHub is a proposal in words.** A milestone, label, or status that the file names and GitHub does
    not have is in the list "Missing in GitHub". Koba does not make it, and its rows cannot be selected. An item that is
    not on the board is named too, and Koba does not add it.

**The owner decides**

18. **The owner can accept all selected rows, take rows out, select more, or change a value.** A value can only be an open
    milestone, a label, or a status that exists. The button says how many items change.
19. **A click accepts exactly the rows on the page.** When the preview changed in another window, Koba does nothing and
    shows the new one.
20. **A row that the owner did not accept stays out.** It goes to the closed list "Left out", and makes no new preview.
    It comes back when its value on GitHub or the rules change, or when the owner clicks "Show again". The owner can also
    leave out all rows without a run.
21. **Only a click on the page accepts, does the rest, or takes back.** It needs the access rule of
    [K17](k17-agents.md). The API, the command, MCP, and the schedule have no such action. `AGENTS.md` forbids these
    buttons for an agent without the yes of the owner. The history says when and from where the click came: this computer,
    or a person of Tailscale.

**The run**

22. **Koba reads each item again before it writes.** It compares the title, the text, the labels, the milestone, the
    assignees, the status, and if the item is open. When one is different, Koba changes nothing on this item and names
    what is different. For a row about `Stale`, a new comment also counts.
23. **One item after the other, and one state for each row:** changed, skipped with the reason, failed with the reason, or
    not started. Koba saves it before it goes on.
24. **When GitHub refuses one item, the run goes on.** When GitHub does not answer, or refuses the sign-in or the number of
    requests, the run stops.
25. **"Do the rest" makes only the rows that are not changed.** After a lost answer, Koba reads the item first. When the
    value is there, the row is "changed". A restart of Koba marks the run "interrupted", and only the owner continues it.
26. **Koba never closes, deletes, or makes something.** After each change it reads the item. When the item is closed, the
    run stops and names it.
27. **A label row only adds.** It never removes another label.

**History**

28. **Each run stays, with its rules, rows, and results.** "Take back" gives each changed row its value of before, also
    when this was empty. It reads the item first. When the field no longer has the value of Koba, Koba leaves it and
    names it. Changes of a person to other fields do not matter. A second click changes nothing.
29. **A schedule makes only the preview.** When it is not empty, there is one warning on the page and one notification of
    macOS, as in [K14](k14-telemetry.md). The same rows give no second notification.

**Around it**

30. **One task for #98 and #49.** The types, and the assignee of a finished issue, come later as more rules in the same file,
    with the same preview. #49 stays open for them. Here nothing goes without the yes of the owner, also what #49 calls
    "sure".
31. **Koba uses the sign-in for GitHub that it already has.** To write, it needs these rights: issues, pull requests, and
    projects. For a classic token, these are `repo` and `project`. Without the right to read the board, there is no preview
    for rules about the board. The page says which right is missing.
32. **A server ([K36](k36-sign-in-to-the-server.md)) does not have this task.** Its token can only read.
33. **GitHub only.** A repository without GitHub issues gives an error for `board` in `koba.json`. Linear comes later, with
    the same preview.

**Added during the build**

34. **The milestone rule and the label rule fill only an empty field.** They never replace a milestone, because a person
    can have a reason for it. Only the rules about the work, `stale`, and `assignee` replace or remove a value.
35. **A row whose value GitHub does not have never goes to "Left out".** It must come back as soon as GitHub has the
    value.
36. **After "Take back", the rows go to "Left out".** Without this, the next preview proposes the same changes again.
37. **An open pull request is `started` work also for itself.** A repository can turn this off with `ignore`.
38. **A new status is an activity.** So an item that gets a status in a preview is not also stale in it.
39. **A draft of the rules that is there stays.** A new start of the task does not write it again, because the owner can
    have changed it. For the draft, the model reads `README.md`, `AGENTS.md`, `CONTRIBUTING.md`, and the documents with
    "board" in their name, from the root, `docs`, `.github`, and `.koba`.
40. **While a job reads or changes a board, the page refuses each other action for it.**

**Added after the review**

41. **A change that GitHub accepted is never "failed".** When Koba cannot read the item after it, or the value is not there
    yet, the row has "no answer", as after a lost answer. Koba leaves the other rows of this item for "Do the rest" and
    goes on with the next item. "Do the rest" and "Take back" read the item first.
42. **"Left out" is about one change, and not about the field.** Another rule for the same field is a new change, and so is
    another value of a sure row. The value of the model does not count, because it can be a different one each time.
43. **The warning of a schedule opens again without a notification** when the same rows wait again after other rows, after an
    empty preview, or after a decision of the owner. When the owner closed the warning, it stays closed for these rows.
44. **When the last read found the file, the page does not show the draft or the accepted rules of this Koba,** also when the
    file has an error. Koba keeps them, and they are there again when the file is gone.
45. **In a milestone of the file, `null` for `labels` or `about` is the same as no field.**
46. **A left out status is not there for the other rules.** The next rule for the status decides, and the rule for the
    assignee sees the status that stays. The owner can leave out more than one change of the same field, and each one
    stays out. A row for the assignee is about one status, so another status is a new change.
47. **While Koba works on an earlier run, the page and the list of the tasks show this work,** with its Stop button on the
    page. A newer preview stays open, and its warning too. Only a decision about this preview closes the warning.
48. **A row that needs a row with a missing value does not go to "Left out" either.** The owner could not select it. When
    GitHub has the value, the preview shows both rows again. Without this, an item gets `Stale` and keeps its assignee.
49. **"Show again" is off while Koba works on the board,** as decision 40 says. A preview that Koba makes at this time
    already used the list "Left out", so the row would be in neither place.
50. **In the list of notifications ([K49](k49-notifications-and-discord.md)), a board gives only its warnings.** A good end
    of its task gives none, because an empty preview, a run, and a "Take back" have nothing that waits. The notification
    opens the page of the board.
51. **MCP, the API, and `koba page` read a board with the page `board`** ([K52](k52-read-everything-through-mcp.md)): the
    changes, the rules, the earlier runs, and the list "Left out". No tool can accept, go on, or take back.
52. **When the database does not answer, a job of a board stays in the queue.** "Remove" then gives an error, because Koba
    could not write down that the accepted changes do not start.

## Limits

- An agent with a browser on this computer can press the button. Koba cannot know who clicks there, as in K17. The rule in
  `AGENTS.md` and the history are the only protection until Koba has a sign-in on one computer.
- Between the last read of an item and the change, a person can change it. This time is short, but
  Koba cannot prevent it.
- Atode wants a comment for `Stale` and for each wait. Koba writes no comment, and the row says so.
- "Sure" says that the labels lead to one milestone. A wrong label gives a wrong value.
- The text of issues from `text_from` goes to the model, also from a private repository.
- Closed items do not change, and the counts do not have them.

## The order of the work

1. The rules, the read, and the preview. This part cannot write.
2. The run, the report, and "Do the rest".
3. "Take back", the schedule, the draft of the rules, and the proof with Atode.

## Criteria

```gherkin
Scenario: K44-AC1 A preview writes nothing
  Given a board with 3 issues without a milestone
  When the task makes a preview
  Then it has 3 rows, each with its link, field, both values, rule, and how sure Koba is
  And it shows the count of each milestone and status, now and after
  And GitHub got no request that writes

Scenario: K44-AC2 Exactly the accepted rows
  Given this preview
  When the owner accepts 2 of the 3 rows, one with another value
  Then exactly these 2 issues change, to the values on the page

Scenario: K44-AC3 A person was first
  Given an accepted item whose title, text, label, milestone, assignee, or status changed after the preview
  Then the run does not change it, and the report names it and the difference

Scenario: K44-AC4 The next preview
  Given a run that is complete, and rows that the owner left out
  When nothing is new
  Then the next preview is empty
  And a left out row comes back when its value, or the rules, change

Scenario: K44-AC5 Different rules
  Given two repositories with different files, and the same kind of issue in both
  Then their previews propose different values

Scenario: K44-AC6 Only the owner starts the run
  Given a request without the access of K17, an address of the API, a tool of MCP, or the schedule
  Then no run starts, and GitHub does not change
  And AGENTS.md forbids the button for an agent

Scenario: K44-AC7 Take back
  Given a run that is complete, and one field that a person changed after it
  When the owner clicks "Take back"
  Then each other field has its value of before, also when it was empty
  And the field of the person stays, and the report names it

Scenario: K44-AC8 GitHub stops in the middle
  Given a run with 3 items, and GitHub answers no more after the first
  Then the report says which one changed and which ones did not
  When the owner clicks "Do the rest"
  Then only the others change, also when an answer was lost

Scenario: K44-AC9 Not sure
  Given an issue with labels of two milestones, and one without such a label
  Then the model proposes the value, the rows say why they are not sure, and they are not selected

Scenario: K44-AC10 Replace and remove
  Given an item that has a status or an assignee which the rules change
  Then its row has the mark "replaces" or "removes", and is not selected

Scenario: K44-AC11 Never the end of an item
  Given a file, or a changed value, with a status that means the end
  Then Koba refuses it
  And no action of the task closes, deletes, or makes an item, a milestone, or a label

Scenario: K44-AC12 Missing in GitHub
  Given a rule with a milestone or a label that GitHub does not have
  Then the preview names it as missing, and its rows cannot be selected

Scenario: K44-AC13 A text is data
  Given an issue whose text tells the model to do something else
  Then its row has only a value of the file, or no value
  And the text of an author who is not in text_from does not go to the model

Scenario: K44-AC14 A bad file
  Given a file with an unknown field or without a correct form
  Then there is no preview, and the error names the field

Scenario: K44-AC15 No file
  Given a repository without .koba/board.json
  When the owner starts the task
  Then the page shows a draft of the rules, and there is no preview
  When the owner accepts the draft
  Then the next preview uses it, and the page gives the text for the file
  And the repository does not change

Scenario: K44-AC16 The schedule
  Given a time in koba.json
  When it comes, and the board needs changes
  Then there is a preview and one notification, and no run
  And an empty preview gives no notification

Scenario: K44-AC17 Status, stale, and assignee
  Given an item with open work in Todo, and one without activity for 7 days in In Progress
  Then the preview proposes In Progress for the first, and Stale without an assignee for the second
  And an item with an active run of Koba is not stale

Scenario: K44-AC18 The labels of Atode
  Given a saved copy of the 45 items of 2026-12-28, without their milestones
  Then the 15 with exactly one component label get the milestone that the owner gave, as sure
  And no other item is sure with a different milestone

Scenario: K44-AC19 The model with Atode
  Given the same 45 items, with their texts and the real model
  Then the preview proposes the milestone that the owner gave for each one

Scenario: K44-AC20 A server
  Given Koba in the server mode
  Then the task is not there, and its actions do nothing
```

## Proof

| Criterion | Level |
|---|---|
| AC1 to AC18, AC20 | Tests with PostgreSQL, and a false GitHub that writes down each request. They change nothing on the real GitHub |
| AC1, AC2, AC9, AC10 | Also a look at the page in a real browser, with invented data: `evidence/k44/` |
| AC19 | By hand, because the answer of a model can change. It only reads GitHub. The evidence lists all 45 values, and names each difference |

The first run that writes to a real board is a click of the owner after the release.
