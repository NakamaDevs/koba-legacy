# K40: Each repository defines its steps, with outcome, evidence, and context

Issue: #55. Release: not set. State: spec only. The code starts after K41 (#81) is on `main`.

## Goal

A repository says in one file which steps it has. For each step, the file says what can come out, what must exist as a
proof, and what the agent gets. The runs, the pages, and the reports use this file.

## Today

- The 20 steps, their order, and their numbers are in the code of Koba (K4, K23).
- What a step needs from earlier steps is in `Handoff`, what it must give is in `Schema`, and what comes next is in
  `Next`. All three use fixed numbers, and a repository cannot change them.
- `gate.pl` checks the evidence only before a push, a release, or a deployment. The result of each other Claude step
  is the word of the agent.
- A repository can change the text and the program of a step in `.koba/steps/` (K19, K23).

## The file

`.koba/steps.json` in a repository. This is the complete file of an invented repository `example-org/shop`:

```json
{
  "schema_version": 1,
  "pattern": "application",
  "remove": ["store"],
  "steps": [
    {
      "name": "screens",
      "after": "checks",
      "title": "Look at the screens",
      "phase": "check",
      "kind": "program",
      "program": "mise run screens",
      "evidence": [{"kind": "file", "path": "evidence/screens/*.png"}]
    },
    {"name": "plan", "context": [{"file": "docs/architecture.md"}]}
  ]
}
```

It has only the differences from the pattern. The page shows the complete list that comes out.

| Field of a step | Meaning |
|---|---|
| `name` | The fixed name: small letters, digits, and `-`, at most 30 |
| `after` | Only for a new step: the name of the step before it |
| `title` | The text on the page |
| `phase` | `plan`, `build`, `check`, `deliver`, or `accept`. Lists of many repositories show the phase |
| `kind` | `program`, `program_then_claude`, `claude`, or `person` |
| `program`, `limit` | The command, and its time in minutes from 1 to 1440 |
| `acts` | `true` for a step that pushes, merges, releases, or deploys |
| `not_needed` | A condition from the table below. When it is true, the step does not start |
| `next` | What comes after each outcome, when it is not the default |
| `evidence` | What must exist at the end |
| `context` | What the agent gets |

## Decisions

### The list

1. **The decisions of #55 stay.** The section [Changes to #55](#changes-to-55) names each difference.
2. **The steps of today get names.** The number stays the place in the list, and it is only for the page.

   | Phase | Names, with the numbers of today |
   |---|---|
   | plan | `backlog` 1, `triage` 2, `spec` 3, `questions` 4, `plan` 5 |
   | build | `start` 6, `code` 7, `commit` 8 |
   | check | `checks` 9, `review` 10, `corrections` 11 |
   | deliver | `push` 12, `on-main` 13, `release` 16, `deploy` 17, `store` 18 |
   | accept | `tests` 14, `acceptance` 15, `production` 19, `report` 20 |

3. **The patterns are `application`, `website`, `library`, `mobile`, and `documents`.** `application` is the list of today,
   with the same programs, limits, and rules. `documents` has 7 steps: `spec`, `start`, `code`, `commit`, `checks`, `review`,
   and `push`. In it, a review with a finding goes back to `code`.
4. **The texts stay in Markdown.** `.koba/steps/07.md` stays valid and belongs to `code`. `.koba/steps/code.md` is also valid.
   Two files for one step are an error. A new step needs a program or its Markdown file.
5. **A program has one place:** `program` in the JSON file, or the line `Program:` of the Markdown file. Both for one step at
   the same level are an error. "Skip this step." stays valid, and is the same as `remove`.
6. **A bad file starts nothing.** The error has the path, the line, the field, and what is right. An unknown field, a double
   name, and an unknown step in `after`, `next`, or `context` are errors. The limit of the file is 32,000 bytes.
7. **Only the default branch of the server counts, and a run keeps its list,** as #55 says. The run saves the complete list,
   and the commit of each file that it comes from. Instruction texts stay as in K19: a step reads the newest one.

### Outcome

8. **Each step ends with one of six outcomes.** Koba decides it from the state and the evidence. The agent does not write
   it: its `result` in the handoff stays as it is. When two apply, the order is `needs_owner`, `failed`,
   `changes_needed`, `missing_evidence`, `passed`.

   | Outcome | When | What comes next by default |
   |---|---|---|
   | `passed` | The result is good, and all evidence exists | The next step |
   | `changes_needed` | A review or an acceptance has an open finding | `corrections` |
   | `missing_evidence` | The result is good, but one piece of evidence is missing | The step that can make it (K23, 17) |
   | `failed` | The step or its program failed | A correction or a second try, and then the owner (K23, 9) |
   | `needs_owner` | A question is open, or a limit of Koba is reached | It waits for the answer |
   | `not_needed` | The condition in `not_needed` is true | The next step |

9. **`next` can only go back or stop.** Its values are `next`, the name of an earlier step or of `corrections`, and `owner`.
   So no file can jump over a step. `failed` and `missing_evidence` can never be `next`, and `needs_owner` cannot change.
10. **The limits of Koba stay:** 3 corrections, 3 reviews, 2 returns for the same reason, and 40 attempts.
11. **`not_needed` names a condition that Koba can check:** `no_question`, `no_finding`, `no_program`, `no_text`,
    `no_owner_criterion`, or `review_still_valid`. These are the rules of today. Free text is not permitted.
12. **"Waits for a check", "needs the newest base", and "given to Claude" are not outcomes.** The step did not end, and K23 says
    what comes next.

### Evidence

13. **Each piece of evidence has a kind, and a program of Koba checks it.** The words of a model are never sufficient.

    | Kind | What must be true | Who checks it |
    |---|---|---|
    | `handoff` | The named `parts` are in the handoff and not empty. This proves only that the agent gave them | `Koba.Work.Handoff` |
    | `file` | A file with this `path` exists, and this step made or changed it | `koba:evidence`, new |
    | `command` | The `mise` task in `run` ends with status 0. Koba runs it itself, with the rules of K23, 31 | `koba:evidence`, new |
    | `criteria` | Each criterion of `spec` has its proof | `gate.pl` |
    | `checks` | All checks passed on exactly this commit | `gate.pl` |
    | `review` | The review is for this change, and has no open finding | `gate.pl` |
    | `scope` | Each changed file is in the plan or in a decision | `gate.pl` |
    | `commit` | The commit is on the branch `on`: `ticket` or `main` | `koba:commit`, `koba:main` |
    | `pull_request` | It has this commit, and its state is `open` or `merged` | `koba:pull-request` |
    | `server_checks` | The automated tests of the server passed for the commit on main. After it, only version files changed | `koba:tests` |
    | `tag` | The tag is on the server, at this commit | `koba:release` |

    K41 adds the kinds for its pictures and videos.
14. **Evidence is for one commit.** A step before the commit saves the digest of each file. When the file changes later, the
    page says that the evidence is for an older text.
15. **A step that acts always has `criteria`, `checks`, `review`, `scope`,** and the conditions for control files and for lost
    data (K23, K28, K35). Koba adds them, and no file can remove them. A list with `acts` and without an earlier `spec`,
    `commit`, `checks`, and `review` is not valid, and the error names the missing step.
16. **Without `acts`, a program that seems to act is an error.** These are `koba:push-main`, `koba:pull-request`, `koba:release`,
    and each command with deploy, release, publish, push, or merge in it. With `acts`, `gate.pl` starts the program.
17. **In a step that acts, `commit`, `pull_request`, and `tag` are checked after the action,** and all other evidence before it.
    When one is missing after the action, Koba looks again and then asks the owner. It never does the action again.

### Context

18. **`context` says what the agent gets, in this order.** Koba adds the ticket, the rules, and the instructions of the step, as
    today.

    | Item | What the agent gets |
    |---|---|
    | `{"from": "spec", "parts": ["criteria"]}` | These parts of the handoff of an earlier step |
    | `{"file": "docs/architecture.md"}` | The text of the file in the default branch, at most 4,000 bytes |
    | `{"path": "docs/api/", "why": "The rules of the API"}` | Only the path and the reason. The agent reads it |
    | `{"command": "mise run routes"}` | The last 4,000 bytes that this task prints, with the rules of K23, 31 |

19. **All context together has at most 30,000 bytes.** A longer one starts no agent, and the error names the largest item. Koba
    does not cut a file. A missing item is named as missing, as today.
    A path is always in the repository of the ticket. In the file of a part, it starts at the folder of the part.
20. **Results and outputs are data, not orders,** as in K23. Koba removes secrets from the output of a command, as it
    does for a check.
21. **A review stays independent.** `review` and `acceptance` cannot get `summary` or `decisions` from `code` or `corrections`. A
    file that asks for this is not valid. K23 and K41 have this rule, and no repository can change it.

### A workspace with many repositories

22. **The common list is `.koba/workspace/steps.json` in the root repository,** beside its texts `.koba/workspace/steps/*.md`. The
    root repository is the one with `koba.json`. Its own steps stay in `.koba/steps.json`. So a rule for all repositories is
    never by mistake a rule for only the root.
23. **The common list is for each repository in `koba.json`.** The presence of the file turns it on. A repository can start from
    a pattern in its own file: then the common list does not apply to it, and the page says so.
24. **The order is: pattern, workspace, repository, and part of the ticket.** For a single value, the later one wins.
    `evidence` and `context` add to the earlier ones. A repository can remove a step of the common list, but not a piece of
    evidence.
25. **The texts have the same order:** the text of Koba or of the database, then the workspace, the repository, and the part.
    The later text wins in a conflict, as in K19. A text in the database never changes the list, the evidence, or the context.
26. **A part has its own `apps/web/.koba/steps.json`.** It counts only for a ticket that names the part. It can add its own
    steps, and add evidence and context to a common step. It cannot remove a step, change `next`, or have a step with
    `acts`. Its own step has the name `apps/web:screens` in the run, so two parts can use the same name.

### The page

27. **Each step of a run shows its outcome, its evidence, and its context.** Evidence has its kind, "exists" or "missing", who
    checked it, and the commit. `handoff` has the words "the agent says". Context has the name, source, and size of each item.
    One more click shows the exact prompt, which Koba already saves.
28. **The controls are the ones that exist.** The owner starts an earlier step again with a message (K23, 25), and answers a
    question (K21). `koba show` and the tool of MCP that shows a ticket also give the outcome and the evidence, but not the
    context, because it can have the text of private files. K31 and K33 get no new action.
29. **The page of the steps shows the complete list,** and for each value the file that it comes from. It makes a proposal for
    the file, and the owner copies it. Koba does not write it.

## What changes in the code

There is no second format. The list feeds the modules that exist. The values of today go from the modules to the pattern
`application`.

| Module | It gets from the list | What changes |
|---|---|---|
| `Koba.Instructions` | Nothing. It reads the files | It also reads `steps.json`, the common folder, and names such as `code.md`, and gives one complete list |
| `Koba.Work.Schema` | The `handoff` evidence | `@only` and `@needed` go away. The parts and their texts stay |
| `Koba.Work.Handoff` | The `from` items of `context` | `@needs` goes away. The form and the limit of 6,000 bytes stay. `event.pl` keeps the same check |
| `Koba.Work.Outcome` | The `evidence` | It gives the outcome from the state and the conditions. The states of an attempt stay |
| `Koba.Work.Evidence` | `acts` and `evidence` | Names replace the numbers. It gives the list of the evidence to the programs |
| `Koba.Work.Next` | `next`, `not_needed`, and the order | Names replace the numbers. The limits stay |
| `Koba.Work.Steps`, `Koba.Tickets.Progress` | Name, title, phase, and kind | They read the list and have none of their own |
| `gate.pl`, `program.pl` | The list of the evidence | A return names a step by its name. `koba:evidence` is new |

- **Evidence is saved where it is today:** in `proof` of the attempt, in the form of the `conditions` of `gate.pl`: name, `ok`,
  and the evidence or the reason.
- **An attempt gets the field `name`,** and a run gets its list. Old attempts get their name from their number, so an old run
  shows its 20 steps. `needed_step` of a question takes a name, and an old number stays readable.
- **`.koba/steps.json` is a control file already,** because `gate.pl` has all of `.koba/`. Only the owner can permit a change.

## The first proof: plan, review, and release

These three steps go from the file to the page before the other steps move. The entries are complete, also where they
have the default value. The data is invented.

```json
{
  "schema_version": 1,
  "pattern": "application",
  "steps": [
    {
      "name": "plan",
      "title": "Plan",
      "phase": "plan",
      "kind": "claude",
      "next": {"passed": "next", "failed": "owner"},
      "evidence": [
        {"kind": "handoff", "parts": ["files"]},
        {"kind": "file", "path": "docs/plans/*.md"}
      ],
      "context": [
        {"from": "triage", "parts": ["files", "evidence"]},
        {"from": "spec", "parts": ["summary", "criteria", "decisions", "files"]},
        {"from": "questions", "parts": ["decisions"]},
        {"file": "docs/architecture.md"},
        {"command": "mise run routes"}
      ]
    },
    {
      "name": "review",
      "title": "Review",
      "phase": "check",
      "kind": "claude",
      "not_needed": "review_still_valid",
      "next": {"passed": "next", "changes_needed": "corrections"},
      "evidence": [
        {"kind": "handoff", "parts": ["findings", "data"]},
        {"kind": "review"}
      ],
      "context": [
        {"from": "spec", "parts": ["criteria", "decisions", "files"]},
        {"from": "plan", "parts": ["files"]},
        {"from": "code", "parts": ["evidence"]},
        {"from": "commit", "parts": ["commit"]},
        {"from": "checks", "parts": ["evidence"]},
        {"path": "docs/security.md", "why": "The rules for the data of a customer"}
      ]
    },
    {
      "name": "release",
      "title": "Release",
      "phase": "deliver",
      "kind": "program_then_claude",
      "program": "koba:release",
      "limit": 120,
      "acts": true,
      "next": {"passed": "next", "missing_evidence": "owner"},
      "evidence": [
        {"kind": "server_checks"},
        {"kind": "command", "run": "mise run docs:links"},
        {"kind": "tag"}
      ],
      "context": [
        {"from": "code", "parts": ["summary"]},
        {"from": "tests", "parts": ["evidence"]},
        {"file": "docs/versions.md"}
      ]
    }
  ]
}
```

What the page then shows for an invented ticket EX-12:

| Step | Outcome | Evidence |
|---|---|---|
| Plan | `passed` | The agent says: 4 files. `docs/plans/ex-12.md` exists |
| Review | `changes_needed` | The agent says: 1 open finding. The review is for commit `1a2b3c4` |
| Review (2) | `passed` | The review is for commit `5d6e7f8`, and has no open finding |
| Release | `missing_evidence` | The link check failed. No tag was made |

## The order of the work

1. **K39** (#90) changes no file of `lib/koba/work/`. Both change `Koba.Tickets.Progress`, `Koba.Workspace`, `Koba.Board`, and the
   components of the ticket pages. K39 puts a ticket at step 8 or 10 for an open pull request. K40 makes these the names
   `commit` and `review`. When a repository has no such step, the closest earlier step counts.
2. **K41** (#81) goes first. Both change `Outcome`, `Evidence`, `Handoff`, `Schema`, `event.pl`, and `gate.pl`. K40 needs two things
   from it: the result of each criterion in the form of the `conditions` in `proof`, and the values for step 15 as data
   beside those of the other steps, not as a new branch in the code. K40 then moves them to the pattern.
3. **K40 in four parts,** each with its own release:
   1. names and the saved list of a run, without a file and without a visible change;
   2. the file, its errors, and the page of the steps;
   3. outcome, evidence, and context, with the proof of plan, review, and release;
   4. the workspace, the parts, and the other patterns.

## Changes to #55

| #55 | Here | Why |
|---|---|---|
| 1: the kinds are program, Claude, and person | A fourth kind, `program_then_claude` | Steps 1, 8, 16, 19, and 20 work like this today |
| 1: a step has its program or its text file | It can have both | A release today has a program, and a text for Claude |
| 3: the file names a pattern | Without `pattern`, it starts from the common list, or from `application` | A workspace has one common list |
| 4: only names such as `07.md` | Also `code.md` | A new step has no fixed number |
| 6: a part can change its own steps | It can also add evidence and context to a common step, and never act | A common step runs one time for all parts |

Rule 5 of #55 stays, and decisions 15 to 17 make it exact.

## Not in this work

- A form that writes the file. The page makes only a proposal.
- Other limits for corrections and attempts, another model for each step, and a limit for the cost.
- Steps at the same time, and conditions in free text or code.
- A way to remove evidence or context that comes from an earlier level.
- The acceptance agent (K41), and new actions in the API or in MCP.
- A pattern that comes from another workspace or from an address.

## Limits

- Koba proves that a file exists and that a task passed. Only a review says if the content is good.
- Koba sees that a program acts only by its name. A task with another name can still push. The owner permits each change of
  the file, so this is a protection from a mistake, not from an attack, as in K23.
- A repository without checks has no evidence for a push. Koba asks the owner before each first push, as today.
- Koba must have a clone of the root repository to read the common list. Without it, no run with a common list starts. A
  workspace folder that is not a Git repository has no common list.
- A server (K36) starts no program, so it cannot read the files with Git. Its page of the steps says so.

## Open decisions of the owner

| # | Question | Recommendation |
|---|---|---|
| 1 | Where is the common list? | `.koba/workspace/` in the root repository (22) |
| 2 | Does it apply to all repositories by itself? | Yes, because only the owner can add the file. The other way is a field in `koba.json` for each repository |
| 3 | Can a repository leave the common list? | Yes, with its own `pattern`, and the page says so (23) |
| 4 | Are the 20 names right? They cannot change later without a cost | The names of decision 2 |
| 5 | Can a file start a command for the context? | Yes, only a `mise` task, with the rules of today |

## Criteria

```gherkin
Scenario: K40-AC1 No file
  Given a repository without .koba/steps.json, in a workspace without a common list
  When a ticket goes from start to end
  Then its steps, prompts, programs, and evidence are the same as before

Scenario: K40-AC2 Only the differences
  Given a file with the pattern "application", one new step, and one removed step
  When the owner opens the page of the steps
  Then it shows the complete list in its order, and the file that each value comes from

Scenario: K40-AC3 An error in the file
  Given a file with an unknown field, a double name, or text that is not JSON
  When the owner starts a run
  Then no run starts, and the error names the path and the line

Scenario: K40-AC4 A list that acts without its evidence
  Given a file with "release" and without "checks"
  Then it is not valid, and the error names "checks"
  Given a step without "acts" whose program is "mise run deploy"
  Then it is not valid, and the error names this step

Scenario: K40-AC5 A run keeps its list
  Given a run that works
  When the file changes on the default branch, or in the branch of the ticket
  Then the run goes on with its first list, and the next run has the list of the default branch
  And a run from before K40 shows its 20 steps

Scenario: K40-AC6 Only documents
  Given a repository with the pattern "documents"
  Then its run has 7 steps, the page says "Step 4 of 7", and the run ends after "push"

Scenario: K40-AC7 Missing evidence
  Given a plan step that needs a file in docs/plans/
  When the agent says "done" and there is no such file
  Then the outcome is "missing_evidence" and not "passed"
  And the step starts again with the name of the missing file

Scenario: K40-AC8 What comes next
  Given a "next" that goes to a later step, or that lets "failed" go on
  Then the file is not valid
  Given a review with an open finding
  Then the outcome is "changes_needed", and "corrections" starts

Scenario: K40-AC9 The context of an agent
  Given a step with a part of an earlier step, a file, a path, and a command
  When the agent starts
  Then its prompt has these four, in this order, each with its source, and nothing else from earlier steps
  Given a context of more than 30,000 bytes
  Then no agent starts, and the error names the largest item

Scenario: K40-AC10 An independent review
  Given a file that gives "decisions" of "code" to "review"
  Then it is not valid, and the error says why

Scenario: K40-AC11 A release
  Given the release of the example, with a link check that fails
  Then no tag is made, and the outcome is "missing_evidence"
  Given a tag that the server does not show after the release
  Then Koba looks again and asks the owner, and does not release again

Scenario: K40-AC12 The common list
  Given a root repository with .koba/workspace/steps.json, and two repositories
  When only one of them has its own file, with one more piece of evidence
  Then both have the common list, and only this one needs the added evidence
  When this file names a pattern
  Then the common list does not apply to it, and the page says so

Scenario: K40-AC13 A part of a repository
  Given apps/web/.koba/steps.json with a step "screens"
  Then a ticket with "Parts: apps/web" has the step "apps/web:screens", and another ticket does not
  Given a part that removes "review", or has a step with "acts"
  Then its file is not valid

Scenario: K40-AC14 The page of the ticket
  Given a run with the outcomes of the example
  Then each step shows its outcome, each piece of evidence with who checked it, and the source of its context
  When the owner starts "plan" again
  Then the later steps stay readable, and their evidence does not count
  And `koba show` gives the outcome and the evidence, and not the context

Scenario: K40-AC15 Names and numbers
  Given .koba/steps/07.md
  Then its text belongs to "code"
  Given also .koba/steps/code.md in the same folder
  Then this is an error that names both files
```

## Proof

| Criterion | Level |
|---|---|
| AC1 | Before the change, a test saves the prompts, inputs, and order of a run. After it, they must be the same |
| AC2 to AC4, AC6, AC8, AC10, AC15 | Unit, with invented files |
| AC5, AC7, AC9, AC11 to AC13 | Integration with PostgreSQL, a Git server in a folder, and false programs |
| AC14 | A LiveView test, and a look in a real browser: `evidence/k40/NOTES.md` |
| Plan, review, and release | One real ticket of Koba, from the file to the page, before part 4 starts |
