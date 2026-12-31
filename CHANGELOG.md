# Changelog

## [Unreleased]

### Added

- Koba speaks A2UI for Mado, a Flutter interface. The address `/mado/socket` sends the screens and takes each press.
  Each request is a conversation that Koba keeps. "More" reaches each action and each page. The contract is
  `docs/mado.md` (K102, #239).

## [0.33.0] - 2026-12-30

### Added

- Koba can keep the board of a repository up to date. The rules are in `.koba/board.json` of the repository, and `board`
  in `koba.json` turns the task on. Koba shows each change before it makes it: the milestone, the label, the status, and
  the assignee. The labels decide what is sure, and a model proposes the rest. Only your click changes GitHub. After a
  stop, "Do the rest" goes on, and "Take back" gives each field its value of before. The task can also make the preview
  at a fixed time. MCP, the API, and `koba page board` read the board, and none of them can change it.
- The new page "Jido" shows why a save of a ticket failed, and how many turns and saves the Jido agents made and how long
  they took. It opens Jido Studio, which shows each agent, its state, and its last turns. Both pages only read, and they
  are only on your computer, not on a server. An agent without work now stays in memory for 1 hour there, and not for
  5 minutes. MCP, the API, and `koba page jido` read the same data as the page.
- "Read now" on the page of a ticket reads only this ticket at once, also when Koba does not know it yet. The page shows
  the time of the last read, and why a read failed. `koba show TICKET --now`, `?now=true` in the API, and `now` of the
  tool `ticket` do the same.
- The page of a ticket shows your messages, and if each one arrived at the agent.
- `koba wait` ends with the status 11 when all steps ended and the ticket is still open.
- Koba tells the agent all that the gate misses in one message, and goes back one time (#79).
- The last report says first what is true now, shows each result of step 19, and Koba writes it to the ticket (#117).
- The question about a control file says what the file does, its rights and the result of the review, and the owner can change the answer before the commit (#95).
- The first review also looks for what can go away, and the page shows the lines that a ticket added and removed (#156).
- A session accepts the work in step 15 with evidence for the tested commit, and the owner tests only what stays (#81).
- After a good review, a second session that can only read tries to break the change, and another session repeats each fault before it returns work (#83).
- `koba wait` shows each step at once, also when its output is a pipe or a file (#64).
- `mix koba.connector --add` says before it asks when the terminal shows the code (#73).
- Each text of a step that waits says that the step is in the queue (#114).
- A ticket says in plain words who must do what, a ticket that is ready to test has the buttons It works and It does not work, and Home shows the tickets that wait for you first (#75).
- Home shows first what changed since your last visit, with the time of that visit (#128, #120).
- The page Tickets and the action `cleanup_remove` remove the worktrees, the branches, or only the build output of a ticket, after a confirmation that names each item and each ignored file (#5).
- The evidence of a ticket shows a failure and its correction side by side, the Rex location of each attempt, and the attempts that worked at the same time (#139).
- The work timing shows each step, and an export of the measurements has a seal and keeps the origin, the revision, the cost, and the tokens (#148).
- A repair has a budget and stops when the budget is used or the cause comes again, and Work shows what the repairs saved (#145).
- The pages of the computers show the cause, the next check and the history of a recovery, and a person or a program can end a record that has no end (#144).
- The page of a ticket has the button Check now, which asks Rex for the session, the tab and the pane and shows the last lines as plain text (#146).
- A page without a connection to Koba shows a clear mark Stale data with the time of the last good read (#135).
- A browser that you allow shows the notifications of Koba while a page is open, a click opens the ticket, and one setting selects AppleScript or the browser (#87).
- `docs/local.md` says how to start, check and stop the development preview with Tidewave, and a request with a `Via` header does not get the development tools (#138, #147).
- The page Projects shows what each project has, what is missing, and what the owner does not want (#93).
- The page Projects sets up a new project or fills a gap, with a preview and one confirmation for each action (#94).
- A group saves a list of repositories under a name, and opens the pages with this filter (#9).
- The page Dependencies shows what each repository needs and what needs it (#46).
- The page Security shows the known vulnerabilities of the packages of each repository, with the source and the time of each read (#89).
- The page Projects shows what Koba can know about each part of a project when it runs (#51).
- The page Day shows what shipped, what was not proven, and at most three decisions (#82).
- The page Settings has all settings in one place, and `mix koba.history` moves the history one time (#111).
- Koba repairs the agent of a ticket after the database refused a write, and the page names each ticket with old data (#110).
- Agents get only the texts of the trusted accounts of an organization, and a ticket of another account does not start (#69).
- Koba assigns the owner and sets In Progress when a run starts, and closes the issue and sets Done and the release at the end (#50).
- A new page fills in the missing type of an issue and the assignee of a finished issue (#49).
- The page People shows what is assigned to each person, what is new, and what waits too long (#48).
- Writes to a tracker wait in an outbox when the tracker does not answer, and a page shows what is pending, blocked and delivered (#141).
- One button makes the draft of a ticket from a finding or a notification, and a second click opens the same draft (#88).
- `koba fix FINDING` makes one ticket from a finding and adds it to the queue (#108).
- You choose the projects of a review on its page, for each scheduled run or for one run (#52).
- An owner task runs a mise task of a repository with your sign-ins, and only you can start it (#85).
- A review can publish each report to Discord by itself, after a first post that you approve (#23).
- Koba reviews the runs of the tickets each hour, finds what fails again and again, and makes one ticket for each cause in the first place of the queue (#152).
- Koba finds failed GitHub Actions runs, failed checks and new issues of all repositories, triages at most 5 of them in each run, and shows a draft for each one on the page Triage (#12).
- A Dependabot task makes all updates of a repository on one branch, finds the one that breaks the checks, and delivers one pull request (#47).
- The queue takes a release of a repository as a task, and Koba can add it by itself for a project without users (#158).
- The page Releases shows what went out on each day, with the tickets, the kind and the area of each change (#151).
- Koba saves the destinations of a release from .koba/delivery.json, looks at each one again by itself, and shows what it saw (#142).
- A ticket runs only the tests of the changed code, and the complete check runs one time for each release (#155).
- Two tickets of one repository work together until step 11, and only one integrates at a time (#154).
- The page Releases shows for each week the time that tickets waited for a person, the faults after a release, and the reverts (#84).
- The name of each Rex session starts with its project (#70).
- Each step keeps one Rex tab, and Koba closes the session only after all steps ended well (#72).
- You can write to an agent while it works, and the page shows when the agent got and answered each message (#157).
- You and a program can pause, continue, set aside, and bring back a ticket, pause all agents, and update Koba, without a wait for a step (#159).
- A step starts a server or a long command in a named tab, and the next steps use it again (#34).
- The ticket page shows the time and the cost of each step, lets you reverse a decision, and shows and closes the other tabs (#35).
- Koba groups the failures of a ticket by cause, stops a correction that repeats the same cause, and shows the current problem on the ticket (#126).
- A new step says how it continues earlier work, and Koba marks a checkpoint as not valid when the revision changed (#125).
- A profile can use Codex as its runner, with the same steps, handoff and evidence as Claude Code (#101).
- The page Models shows the use of each subscription, lets you set the order of profiles, and uses a paid key only when you allow it (#130).
- Koba learns the memory and disk that each kind of step uses, and it reserves them before it starts one more ticket (#136).
- Each run, attempt, queue line and notice keeps its workspace, and a step uses the budget and the model of that workspace (#122).
- The preview of a repository reuses its saved entry and selects the clone by origin, branch and use, and it says why (#123).
- Each worktree of a ticket gets its own database name, its own ports, and its own temporary folder (#118).
- Step 9 runs the independent checks of a repository at the same time, and runs only a failed check again for the same commit (#140).
- A step saves short facts about its repository, the next steps of the same repository get them, and the page Memory lets you correct and delete each one (#102).
- Home shows each stall with its cause, its next actor and its deadline, a stale draft can stay or go, and Queue & runs shows the interruptions, the recoveries without you and the oldest wait (#132).
- The synthetic trial has a killed worker and a disconnected coordinator, and it gives the time of each path (#134).
- Koba refuses work for a connector with an incompatible version and says why on Computers, and it records the time without service and the time of the reconciliation after each start (#127).
- `mise run pilot:local` starts a Koba with a simulated GitHub, Linear, Discord and agent, on its own port and database. It makes no request to a real service.
- Koba uses ash 3.43.0, ash_json_api 1.9.0 and mint 1.12.2, and the check of the versions permits no advisory (#80).
- A server has accounts: a person signs in with a passkey, with GitHub, with an invite or with a recovery code, a guest can only read the projects that the owner selects, and a GitHub account can ask for access one time in 30 days (#57).
- The page Inbox reads a tracker, Slack, a mailbox and a monitoring service for each workspace, shows what a read gives before it keeps something, and makes a ticket by itself only when one of your rules says so (#143).
- You can answer a simple question of Koba in the Discord thread of its project with the code of the question and a number, and only your Discord account counts (#104).
- A step that leaves the queue shows that it starts, and no more the old reason of its wait (#115).
- A repository defines its steps in `.koba/steps.json`, a run keeps its list, and the page Steps shows the complete list and each error with its line (#55).
- You start one step of a ticket on another computer, follow it, send it a text, and stop it, and the result comes one time, also after a lost connection (#68).
- The page Comparisons runs the same test plan for the solution of today and for each candidate in separate worktrees, shows the correctness first, and keeps the selected patch and the report after the clean-up (#131).
- Each ticket has a walkthrough with its data, its flow and its telemetry, Koba stops a step when the walkthrough names something that is not in the code, and the ticket page shows the diagrams and the gaps (#45).
- Koba makes a short demo video for a release from pages with example data, checks its length, its size and its reading time, and shows it on the page Releases (#41).
- The read page of Home has the changes since your last visit, with the time of that visit (#128, #120).
- `koba status` shows the paused agents, a queue that is off and the update of Koba, and a paused ticket says that it is paused (#159).
- The cleanup of a worktree removes its database, its ports and its temporary folder (#118).
- Settings refuses the server as the place of the schedule, because a Koba on a server starts no scheduled task (#111).
- The ticket page has the button Look again for each destination of a release (#142).
- A notification without a repository has a select for the repository of its draft (#88).
- The action `rex_check` gives the Rex location of a ticket and the last lines of its pane (#146).
- A page without a connection to Koba turns its buttons off until the connection is there again (#135).
- The observation of a workflow and the default text of step 9 use the check of a ticket, mise run verify:related, and that check also runs the stories check (#155).
- The proof of the versions on the server permits no advisory of a package (#80).
- mise run checks:specs proves each criterion of the specs with a passed test of the last complete run, and it keeps a list of old gaps that can only get shorter (#40).
- A check that passed for exactly the same files does not run again, and scripts/measure.pl measures the complete check (#153).
- The page Slow delivery shows the five largest causes of slow delivery for each repository and makes the draft of a ticket from one (#54).
- A test that uses the real pool gives the sandbox back, so later tests keep their own database connection (#113).
- The configuration accepts `discord.owner`.

### Changed

- Tests now keep step 8 free of two failures of 0.32.0: a file whose move or removal is already staged, and a
  `MISE_JOBS` without a value in a commit hook (#164).
- "Done" now means that the complete ticket is done. When the steps ended and a criterion is open, Home, Tickets, the
  page of the ticket, the queue, and the notification say so, with the list of what is missing.
- An agent must give the state of each criterion of the ticket. The gate stops a step that leaves one out, and it asks
  you before an agent makes the ticket smaller.
- In the queue, a ticket that waits for another one starts only when the other one is really done.

### Fixed

- A board is busy also in the moment when its next job leaves the queue. `Upkeep.busy?` looked at the runs first and at the queue second, and a job that started between the two looks was in neither
- The test of K55-AC18 for the nine words of GitHub is one test for each word, so one test does not start Git and the gate nine times (#115)
- The test that the two modes of the runner are in different parts runs the script in the checkout and writes no second tree of 269 files. The test of K32-AC4 makes each folder one time (#115)
- A draft of the review of the runs from before the correction shows tokens and no dollars when a subscription pays, the number "cost" of the API has only the dollars that an API key pays, and each limit in dollars says "at API prices" (#168)
- When the review of the runs says that a cause makes the active runs wrong, Koba holds the runs of that repository between two steps, says why and for which ticket, and continues them when the correction is done. The button "Continue without the correction" and the action `continue_held` continue one run before that (#168)
- The checks in a machine run as the user `koba` and not as `root`, and the image of a repository has a newer Git, `lsof` and `jq`. The complete tests of this repository pass in a machine (#118)
- Koba looks for the program of a headless step in the search path of the step, and not in its own (#118)
- A test that needs Docker or macOS has a tag, and a computer without it does not run the test (#118)
- The checks of step 9 work in the machine of a ticket without Docker: `db:start` starts nothing when PostgreSQL answers already, a machine from an image has a default list of hosts or the list `machine_hosts` of `koba.json`, and the guest knows the default branch of the server (#118)
- Koba builds one prepared image for each repository for smolvm, with mise, the tools of `mise.toml`, and PostgreSQL, and builds it again only when these inputs change. A trial of a comparison runs in a machine from it (#118)
- With the setting `machine`, the check commands of step 9 run in a virtual machine of the ticket. The machine sleeps between steps, and the end of the ticket removes it (#118)
- Koba makes no machine without enough free memory or disk, and the ticket and the page Computers say for what it waits. A machine without work sleeps by itself after 10 minutes (#118)
- Evidence for #146: a trial compares a browser terminal (LiveGhostty), the inspect-only pane and the native Rex link for latency, phone keys and reconnect. It recommends the inspect-only pane with a timed read. See `evidence/gh146/terminal-trial.md`.
- The ticket page reads a shown terminal again each second, and it reads 150 ms and 850 ms after a key button (#146)
- The analytics facts have the same workspace ID as the runs. The rows of an older analytics file get this ID one time, and a repair keeps its draft (#122)
- Overview says "No project names a health page" when no koba.json names one. "Not known" stays for a read that Koba could not make (#145)
- A repair has the revision of its newest attempt, also a repair from before the facts had revisions, and Overview shows it (#145)
- A subscription shows tokens and no money on Queue & runs, Models, Slow, the drafts of the planner, a task page, and the steps of a ticket, also for old tries without a payment record (#168)
- The review of the runs makes one ticket for one cause in more than one step, and a cause that comes back gets a link to the same ticket (#168)
- The review of the runs uses no model when the weekly limit of the subscription is above a percentage that the page sets, 90 by default (#168)
- The page Computers lists each environment of this computer and offers to remove a temporary folder or a machine that belongs to no ticket. Koba makes a virtual machine for a ticket, lets it sleep, wakes it and removes it, from the page, the command and MCP (#118)
- Koba has a light virtual machine engine, smolvm, as the first engine. A sleep keeps the programs of the guest, and the network can have a list of permitted hosts. Tart is the second engine (#118)
- The page Comparisons offers a virtual machine engine when one is installed: each trial gets its own virtual machine, and the report shows idle memory, sleep, wake and recovered storage (#226)
- The pages show plain words for the state of a task run, of the ticket of a triage event, and of a look at a destination (#75)
- The page of a computer stays when it gets an event with an unknown name
- On a server, a run without a Rex server has the name "Another computer", not "This computer" (#111)
- The page Outbox shows the revision and the expected state of each write, and the text of a conflict (#141)
- The filter for a computer on Tickets, Sessions and Queue & runs is in the address, so a reload keeps it (#111)
- The triage reads the open errors of Sentry as its own source when Koba has SENTRY_AUTH_TOKEN and SENTRY_ORG. A failure that Sentry and GitHub Actions both report is one event. Without a token, the source is off, and the page Triage says so (#165)
- Koba makes the Discord thread of a project with its bot after the owner confirms the preview, and writes its number to koba.json. A thread with the same name is offered, and Koba makes no second one. Without the token or the permission of the bot, a person makes the thread (#200)
- Each new attempt of a ticket run records what pays for its session, a subscription or an API key, and the page of the ticket shows it for each step, or "not known" (#168)
- The review of the runs looks at one full repository each 7 days with a session that can only read files, and proposes at most 3 simplifications as tickets in the backlog, in the limit of new tickets for one day. A proposal that changes a check of permissions, of secrets, or of a loss of data gets no ticket and waits for the owner (#169)
- Koba shows tokens, and no money, where a subscription pays: in the step of a review run, on the page of a ticket, in the queue, on Overview, and in `koba show`. An API key shows its dollars, and without a record Koba says "at API prices, what pays: not known" (#168)
- The review of the runs starts a look when a run does not start for 15 minutes, and the queue and the state of the ticket say that it waits and since when (#168)
- The regular reads wait while no run is open, the queue is empty, and nothing changed. The page Tasks says so, and the page of a read has "Pause the schedule" (#168)
- Overview shows the failure rate of the attempts and the observation range of each metric, from the first to the last observation (#190)
- A fact has the tokens of its attempt and the revision of an agent attempt, and Koba reads the health pages that a project names into a separate table and shows the result, or "Not known", on Overview (#145)
- A write of the outbox that the tracker already has now keeps the state that Koba read, for each kind of write (#141)
- A schedule and each run of a task now carry the workspace ID, the tasks page gives it, and an old line of the queue gets it at its next write (#122)
- When Rex no longer has the session of an ended run, Koba records its tabs as closed and removes the message that it could not close them (#35)
- The complete test run is green again: the guard opens only the exact sign-in addresses, a server refuses the events of Outbox and Fields, each page event has its place, and only one module starts a program (#160, #162, #164)
- A run whose repository moved to another workspace hides its Rex location again (#122)
- The review of the runs shows the percentage of each limit of the subscription, and it shows the price of the sessions as money only when an API key pays (#152)
- The review of the runs finds a run that does not start for 15 minutes, and its page shows the complete check that works and the checks that wait in the line (#152)
- A ticket whose wait line says "not the owner" is not "Ready for you to test" any more, and the card of the test says when the text does not name the device or the version (#75)
- On a ticket page that is ready for the owner to test, "Open the issue" is the first button and "Start an agent" comes after it (#75)
- The views All, High priority and In progress of the priority list say in words what they include (#128)
- The page of a ticket shows the proof of the criteria of the specs: how many have proof, each criterion that is not proven, and the sentence that passing tests do not prove that the software has no faults (#40)
- The pages Tickets, Sessions and Queue & runs show the computer of each row, and a filter shows only one computer (#111)
- The menu has the groups Work, Tasks, History, Settings and Computers (#120)
- The preview of one repository shows the workspace, the clone, the tracker, the default branch, the workflow and the missing inputs in words (#123)
- The page of a ticket shows the saved text of the tab of each older try (#72)
- Each stall on Home now has a deadline, and Koba asks you when a node gives no answer after its deadline (#132)
- Queue & runs now compares the page latency and the cost at API prices with the 30 days before, and says "not known" without a record (#132)
- Each new write of the outbox now has a revision and the expected state of the tracker, and a tracker that changed in between is a conflict (#141)
- The area of a change in a release also comes from the labels and the project of Linear, and the timeline of releases has its spec and its tests (#151)
- Tests have the three cases of the terminal that shows the code of a new computer (#73)
- The development reference has rules for accessibility, and the startup guide names them (#147)
- A step that can leave the queue starts at once, also when the request comes while its process still ends its turn (#115)
- Koba uses one named GitHub account for each request and each command of `gh`, whatever account is active. Set
  `KOBA_GITHUB_ACCOUNT` to a name that `gh` knows. A `gh auth switch` in a terminal then changes nothing for Koba (#230).
- A fact of the analytics now has the resource peaks, the test duration and the host class of its attempt, and an older analytics file keeps its rows (#145).
- A notification without a run, each new decision, and the answer of `koba show`, the API and MCP for a ticket now have the workspace ID. A migration adds the column to the decisions (#122).
- No page shows the name of a ticket state. Home, the lists, the ticket page, the Cycle page, the field `text` of the API and `bin/koba` use the same words, for example "Building", "Running tests" and "Not started". The field `state` of the API keeps its value (#75).
- "Check now" and `koba act rex_check` confirm the Rex session, tab and pane of a run when the workspace has no registry file (#146).
- The page Repositories and the import give a workspace the same ID that its runs have (#122).
- The analytics collector uses the real program duckdb when the PATH has only a shim of mise, so each attempt writes its fact and Overview shows a measurement (#148).
- A true condition of a proof shows its evidence on the ticket page: the criteria with their tests, the checks, the reviewed commit and the files (#35).
- A problem gets the correct class: red tests that an agent reports are a failed check, a missing walkthrough is missing evidence, and a held program that did not end has an unknown result (#126).
- The queue holds a ticket before step 6 when another ticket changes the same code file, and the page Queue & runs names the file. Lists of entries (merge=union) and files with -koba-hold in the Git attributes do not hold (#154).
- `tab read` gives at most 8,000 bytes with the line end, and `tab stop` of a Rex tab prints no warning of Perl (#34).
- `koba status` and `koba show` use the same plain words for the state of a ticket as the pages, for example "Ready for you to test". The field `state` of `--json` keeps its value (#75).
- The page Notifications opens again when a notification has a repository and no ticket.
- The work server no longer stops when a closed ticket of Linear has a time with milliseconds.
- A ticket that closes ends its waiting run and closes its questions. A step that works goes on until it ends.
- When the worktree of a run is gone, the page says so and offers a new start. Before, a message had no effect.
- A message that cannot start an agent stays on the page with the reason. "Sent to the agent" comes only after it arrived.
- Koba does not end a command whose server or other program stopped at the moment when Koba looked at it.
- The script that runs all tests no longer fills the memory. After the end of its first part it used about 1 GB more each
  second, until the computer was slow, correct tests failed, and macOS ended the script (#98).
## [0.32.4] - 2026-12-29

### Changed

- The free processors do not limit how many agents work, because an agent uses almost no processor. Low memory, a full
  disk, and a saturated processor still stop new starts. The checks keep their own places (#136).
- Two tickets that change the same file work at the same time, each in its worktree. The integration joins the changes,
  and Claude corrects a conflict (#53, #154).

### Fixed

- The queue does not start more tickets while the tickets that it started wait for a place on the computer (#53, #136).

## [0.32.3] - 2026-12-29

### Changed

- The queue starts as many tickets as the computer has room for, also in one repository. The limit of one ticket for each
  repository is gone (#53, #136).

## [0.32.2] - 2026-12-29

### Changed

- The attempts of a ticket are in the order of their time, the oldest first. The row with the tries of a step is gone (#139).

### Fixed

- When a correction says that it cannot help and the program fails again, Koba asks at once. It started up to two more
  corrections with the same result (#126).
- Step 8 commits a file that Git already moved or removed. Each time, a Claude session had to correct this (#126).
- The checks and the actions of a ticket start again. Koba 0.32.0 gave them an empty `MISE_JOBS`, and mise stopped before
  each task (#126).

## [0.32.1] - 2026-12-29

### Fixed

- Overview has the same side menu, logo and width as the other pages (#120).

## [0.32.0] - 2026-12-29

### Added

- MCP, the API, and `koba act` do what the buttons of the pages do: the queue of tickets, the settings, the plans, the
  tasks, the notifications, and the computers. Your yes for the work of an agent stays on the page (#53, #119).
- The page of a ticket shows the Rex location of its run, the age of the last observation, and why an action is not
  available. The API and MCP give the same data (#129, #146).
- A start holds with a reason when the workspace, the clone or the workspace settings changed after the form opened
  (#122).
- `local:back` stops when the version before cannot count the headless steps (#124).
- Check and format Markdown stories offline with Elixir. Link each goal to its acceptance examples (#149).
- Compare three ways to inspect verified delivery after 48 hours of unattended work in the design proposal (#119).
- The development preview supports the Tidewave IDE, toolbar and MCP on loopback (#138).
- Home shows current priorities and old draft pull requests, including drafts without a linked ticket (#128).
- The menu keeps daily work visible and groups the other pages on a phone and a desktop (#120).
- `mise run local:check` reports what an update could interrupt. Use `--safe` to refuse a risky update (#124).
- Computers shows the clones on each named root and the state of each Rex connection (#121).
- Repositories previews one entry for the local workspace. Choose a clone and copy its settings (#123).
- Work on a phone keeps search and repository in view, clears each filter by itself, and returns from a ticket to
  the same list (#120, #128).
- Play the recording of an exact try in its ticket, retry a file that cannot load, and open the other tries of a step
  (#137, #139).
- Each delivery destination shows the last working version, the candidate and an earlier store review (#142).
- A local workflow keeps independent steps moving after a failed check, a quota hold or a lost worker. It looks for a
  lost result before it starts a step again (#126, #132, #140).
- A server accepts only the exact addresses in `KOBA_PRIVATE_SITE_PEERS`. Set it before you update (#135).
- Recovery examples keep a record after a restart (#144).
- The queue names the reading that limits new starts, and the server that a ticket waits for (#136).

### Fixed

- A failed capacity check can no longer block every later check. Koba keeps one pending refresh (#133).
- After a restart, Koba shows uncertain Rex panes as candidates, keeps your answer, and refuses an answer to an old
  terminal question (#125, #127, #146).
- A late receipt resolves an operation at its limit (#141). The inbox reads the workspace again before a write (#143).
- A superseded attempt creates no repair draft. A damaged timing file is no longer reported as busy (#145, #148).
- The story check reads a comment with a backtick correctly, and counts two spellings of one path as one file (#149).

## [0.31.1] - 2026-12-29

### Fixed

- A step that waits for its turn now says "in the queue", which tickets are first, and that you accepted the results. Its
  row no longer shows the result of the try before, such as "sent back".
- "Open in the Rex app" says "The Rex session of this ticket is closed." when the session is closed. Before, the page
  showed a technical error of the Rex app, because the tests used an invented text (#76).
- "Done" removes only its row. Before, the complete notification panel opened again with its animation, and the focus
  went to the top. "Start work" keeps its focus, and "Remove this computer?" stays open when the page changes (#116).
- Koba no longer ends a server of an agent after one wrong answer about its port. It needs two looks in a row, and it
  tells you before it ends a command (#96).

## [0.31.0] - 2026-12-28

### Added

- Koba updates and restarts in seconds, also while agents work. `mise run local:update` builds a release while the old
  one works, makes a backup before a migration, and shows how long Koba gave no answer. `mise run local:back` goes to the
  version before. See `docs/local.md`.
- With `KOBA_DURABLE_STEPS=on`, a step goes on when Koba stops, and Koba finds it again. It is off at the start, and it is
  only for runs with steps.
- A queue of tickets on the page Agents. Koba starts the next ticket when a place is free: two at the same time, and one
  for each repository. You can change the order, wait for another ticket, pause, and set a highest cost for a day. It
  stops after three failures. A new queue is paused.
- Koba keeps each notification until you act. The bell and the page Notifications show them.
- Koba can send a question or a failed run to the Discord thread of its project. It is off for each repository until you
  turn it on. A private ticket gives only its number, the kind, and the links.
- A notification opens its ticket, and can show the run in the Rex app. With `terminal-notifier`, a click on a
  notification of macOS does the same.
- MCP, the API, and `koba page` read what the pages of Koba show. They do not give the title or the text of a session.
- `koba errors` shows what failed in the tasks, one time for each failure, with the end of its log.
- Each page shows the version of Koba.
- A second Koba with the same database does not start.

### Fixed

- Two saves of the settings at the same time keep both changes.
- A stop during the wait for a limit of Claude also holds when the process of the step stays.
- The tables of the tasks stay in their cards on a small screen.
- In a development copy, the browser loads a changed page or style again.

## [0.30.0] - 2026-12-28

### Added

- At most two heavy steps work at the same time on one computer: the checks, the push, the tests, and the release. The
  others wait in order, also when the computer is too busy, and the page says for what. The page Agents has the settings.
- The new page "Models" has a model for each step. After a failure, the next try uses a better one. Without a setting,
  Koba works as before.
- The page of a run shows the model of each try, and a report shows the tries, the corrections, the time, and the cost.
- With a setting, a later review reads only what changed since the last one.
- When GitHub or Linear does not answer, Home and Tickets say so, and the last good tickets stay.
- `"first_view": "all"` in `koba.json` shows all open tickets first.
- Home and Tickets say how many tickets of the current cycle have no repository.
- The page of a task says which repositories failed in a read, and why.

### Fixed

- Koba keeps the tickets of a private repository when GitHub refuses only its project board. The page says that the cycle
  is not known.
- "checks not known" is on each pull request whose checks GitHub refuses. Before, some of them said nothing.
- On a server, the notice about the missing Linear key names the `.env` file of the server.

## [0.29.0] - 2026-12-28

### Added

- Home and Tickets show the current cycle first. The cycle comes from Linear, from an Iteration field of the GitHub
  board, or from its column Status. "All open" shows the rest, and a ticket that waits for your answer always stays.
- Home has one line for each project: its cycle, its tickets by state, and what waits for you.
- The tickets are in the order of priority and then date. "Date first" changes this. The address keeps the choice.
- The workflow `image.yml` publishes both images of a stable release to `ghcr.io`. A person starts it by hand. It first
  tests that the images start, it never changes a tag that exists, and GitHub can prove where each image comes from.
- Tickets shows the open Linear tickets that have no repository, with the reason and the text for `koba.json`. Home has
  their number. Before, these tickets were on no page.
- Home, Tickets, and the page of a ticket warn about a closed ticket whose pull request is still open.
- An open pull request shows "approved" and "checks passed", and not only its problems.

### Changed

- When Koba ends with an error, the whole process ends, and `mise run server` starts it again, at most 5 times one after
  the other.
- A pull request that is ready for review moves its ticket to step 10, Review. A draft is step 8.
- "Waiting for you" has your tickets first, in the order of their priority, then the ones without an assignee, and then the
  ones of other persons. Each line says whose ticket it is. The tracker says who you are, and Koba saves no name.
  On GitHub, the priority is the field `Priority` of the board.

### Fixed

- A slow database does not stop Koba. Koba waits longer after each try, keeps its state, and goes on with each step one
  time. The page says that the database does not answer.
- A part that fails again and again does not end the pages and the agents.
- Koba shows the pull requests also when the GitHub token cannot read the checks. The page then says "checks not known".
- A ticket that is "In Progress" is not "unknown" any more when Git or a pull request shows work. Its state then comes
  from the same evidence as its step, and its page shows the reason.
- "Waiting for you" has a ticket with work in two repositories one time, with both names.
- Koba finds a program, such as `claude`, in the same `PATH` that the program gets.
- A command of an agent no longer waits for an answer that nobody can give. Its input is closed, and `cp`, `mv`, and
  `ln` do not ask, also when the shell of the owner has an alias for it. Koba tells the owner when a command does
  nothing for 5 minutes or works for 30 minutes. After 10 minutes without work, Koba ends only this command, and the
  step goes on. A server that listens on a port stays.

## [0.28.1] - 2026-12-28

### Fixed

- A ticket no longer goes around in a circle when no test can prove one of its criteria, for example a criterion about a
  real computer. The agent now gives what it checked by hand. Koba asks one time if you accept it, after all other
  corrections, and the push obeys your answer. The API cannot give this yes.
- Koba no longer recommends "Go on" when you already said it and the same step failed again.
- The agents get rules for each text that you read: Simplified Technical English, as one colleague to another. A question
  of Koba says what a criterion means, and not only its identifier.
- The page shows the full summary of each step, and the full reason of a question. A text of Claude Code, such as
  `<task-notification>`, is not in the list of the agent any more, and it does not close a question.

## [0.28.0] - 2026-12-28

### Added

- Koba can run on a server with Docker Compose, behind a reverse proxy with HTTPS. The new guide `docs/server.md` has
  each step. The `Dockerfile` makes one image for Koba and one for its PostgreSQL 18, for `linux/arm64` and
  `linux/amd64`. Koba is not root there and writes only to memory, and `deploy/compose.yaml` opens no port of the
  server. Each deploy makes a backup before the migration, and `deploy/back.sh` goes back to an image and a backup.
- `KOBA_CONFIG_JSON` gives Koba the text of `koba.json` from the environment. On a server, Koba reads only the GitHub
  accounts of this text. Without one, the page Repositories says which setting is missing.
- `Koba.Release.migrate` runs the new migrations of a release. It refuses a database that is newer than the release.
- `mise run verify:server` proves the images, the backup, the way back, the sign-in, and a connector with real
  containers.

### Fixed

- A `koba.json` whose `linear` is not an object now shows its error. Before, Koba stopped.
- On a busy computer, a ticket that needs more than 5 seconds to save no longer stops the read of the repositories. Koba
  now waits up to 40 seconds.
- Three tests failed on a computer with much other work, and that stopped a push. They no longer depend on its speed.

## [0.27.1] - 2026-12-28

### Fixed

- "Open in the Rex app" shows the tab of the step that works now, and not only the session. It is also there between two
  steps and after the end of a run, for the newest tab. The state "works now" does the same, and each step with an open
  tab has a small button for it. The message names the tab, and says when it is closed.

## [0.27.0] - 2026-12-28

### Added

- Koba can run on a server behind a proxy with HTTPS. The setting `KOBA_SERVER=true` turns this on, and only the owner
  can sign in there, with an OpenID provider. Each page, the API, and MCP need this session, which ends after 24 hours
  or with "Sign out". The page "Sign-ins" shows each try. A connector of another computer can connect to such a server.
  The server starts no agent and no program, and its pages say so. `README.md` has the settings. On one computer,
  nothing changes. The build for production now starts only with these settings.

## [0.26.1] - 2026-12-28

### Fixed

- The gate does not ask the owner about lost data any more when a new migration only makes new tables and has a
  reference with `on_delete: :delete_all`. It still asks for a table that exists, for each other word that removes
  data, and for a migration that it cannot read completely.

## [0.26.0] - 2026-12-27

### Added

- The page Computers shows the clones, the worktrees, and the Rex server of each computer that you add. A code adds a
  computer one time, in 10 minutes, and "Remove" closes its connection at once. The new command
  `mix koba.connector` connects a computer. It only reads, only in the folders of `~/.koba/connector.json`, and it
  comes back by itself after sleep or a lost network. In this version, the connector must be on the computer of the
  server. `README.md` has the commands. The connector starts no program that the settings of a clone name, such as a
  filter. When Git gives no good answer, the page says "not known". A clone with a value that Koba cannot send does not
  stop the state of the other clones. The connector reads nothing of a clone with a link in its branch data.

### Fixed

- A named pipe with the name `.git` in the workspace does not stop Koba any more. Koba skips its folder.
- `mix setup` and `mise run checks:setup` get Tailwind again in a new clone. The Tailwind package refused the new
  certificates of GitHub. Koba now also compares the file with the checksum of its release.

## [0.25.1] - 2026-12-27

### Changed

- Koba sees the end of each program at once. Before, it looked only each 0.1 s, so a short Git command took
  about 0.1 s longer.
- `mise run verify` takes less than half of the time, with the same tests. It has three parts with almost the same
  time in place of two halves. `mise run checks:test` runs the same three parts.
- When a test fails, `mise run verify` and `mise run checks:test` run the other parts to their end. The names of all
  failed tests are in the last lines.

### Fixed

- A test run that fails or that somebody stops leaves no process and no test database. If a database stays, the run
  ends with an error and names it.

## [0.25.0] - 2026-12-27

### Added

- An AI application on this computer can use Koba through MCP. It reads the status, the tickets, and the open
  questions, and it can start a ticket with the rules of `koba start`. It cannot answer a question, permit an action,
  or stop a run. An agent of Koba cannot use the tool that starts a ticket. `README.md` says how to add Koba to
  Claude Code without the key in a settings file.

## [0.24.0] - 2026-12-27

### Added

- `koba start`, `koba wait`, `koba stop`, and `koba answer` start, follow, stop, and answer the run of a ticket
  from a terminal. The API has the same actions for a program. A new ticket starts at once, because Koba reads
  its repository first.
- The API and the command never give the yes of the owner. Koba refuses each answer from there to a question
  about an action that the gate refused, or about a permission. Only the page can answer it.
  When Koba does not know how the last push, release, or deployment ended, for example after a stop, only the page
  can start the ticket again.
- The page of a ticket says when an answer came from the API.
- The page Tickets has a button "Read now". Koba reads at most one time in 60 seconds, and the page says when the
  next read can start.

### Fixed

- An open page of a ticket shows an answer that came from another page at once, also when the agent already
  works.

## [0.23.2] - 2026-12-27

### Fixed

- The page shows which command a step runs when the step is a program. Before, Koba did not get this line, and the
  terminal showed a warning of Perl.
- A program that waits for a person or a check can wait longer than an hour. Before, Koba ended it after 60 minutes
  as a program that hangs.

## [0.23.1] - 2026-12-27

### Fixed

- A Git command of a test cannot change the real repository. Git now looks only in the folder that the test
  names, and the tests do not start when their temporary folder is in a Git repository.
- Two test runs in one checkout do not disturb each other. Each run has its own temporary folder outside the
  checkout.
- A test run uses at most 8 connections of PostgreSQL for each half, on each computer. Three complete runs at
  the same time leave free connections for Koba.

## [0.23.0] - 2026-12-26

### Added

- `koba status` shows the open questions, the tickets that wait for you, and the agents that work. `koba show`
  shows one ticket with its steps, decisions, time, and cost. Both have `--json` for a program.
- An API that only reads gives the same state as the pages: `/api/status`, `/api/tickets`, one ticket, and
  `/api/questions`. It answers only this computer, and it needs the key that Koba makes in `~/.koba/api-key`.

## [0.22.1] - 2026-12-26

### Fixed

- Koba asks at once when a ticket changes a file that controls the checks or the agents, and the plan does
  not name it. The question shows the change and the reason of the agent. One yes is enough while the change
  stays the same, also on a new base. The question says when a part of the change is not shown, because it is
  too long or because it looks like a key.
- Koba asks after the second refusal when the round before it changed no file, and not after the third one.
- A question about a commit closes by itself when a later step replaced this commit.
- After a push in the middle of a ticket, the next review and the next push start from the new main branch.
  A release and a deployment still ask again when an earlier push removed data without a way back.
- The agent now knows that a release commit names only its own ticket, also when the changelog has lines of
  other tickets.

## [0.22.0] - 2026-12-26

### Added

- Koba takes a ticket through steps 1 to 20 by itself. Each step is a program or a new, small Claude
  session, in Rex with one tab for each step. Koba pushes and releases only with complete evidence,
  and asks only when the ticket does not answer something.
- The ticket page shows which step works, what each finished step did and decided, and the proof of each
  push and release. A question says before which step Koba waits, and one button accepts all
  recommendations.
- Koba merges a pull request without an approval only when `.nakama/delivery.json` says `solo` or `agent`,
  or when `.koba/steps/12.md` says `Program: koba:pull-request without-approval`.
- A program that ends with status 13 says that a rule forbids its action. Koba then asks at once, and
  starts no correction. After an error of a push, Koba looks if the server has the commit.
- A Claude step gives a structured result, and Koba refuses a wrong one at once. The tab shows readable
  text, and the ticket page shows what the session does now. The program of a finished step ends.
- A session that gave its result but does not end loses nothing. Koba ends it after 60 seconds and keeps the
  result, but not while a command works in the background.
- Koba starts no session of a step when Claude Code does not have the trust of the owner for the repository.
- One notification says when a run with steps needs an answer, failed, or is done.
  `KOBA_NOTIFICATIONS=off` turns all notifications off.
- The page says when Rex does not answer for 5 minutes. The form and the page say at the start when a
  repository has no checks, because Koba then asks before the push.
- The first line of a step file can name a program, for example `Program: mise run verify`. The next
  line can give it more than 60 minutes, for example `Limit: 120 minutes`.
- No step hangs for ever. Koba ends a silent session after 15 minutes, a command or a program after 60
  minutes, and an attempt after 4 hours. It tries one more time, and then it asks.
- After a usage limit or an overload of Claude, the same conversation goes on by itself. When the sign-in
  ended, the page says `claude auth login`.

### Changed

- The form to start an agent has no "May push", and starts at step 1. An active agent from before this
  version keeps its conversation and its rules.

### Fixed

- An agent that stopped without a question shows "finished its turn" and not "your turn". The page
  says that nothing is necessary.
- An agent in Rex can run `gh release list` and `gh release view` without a question in the terminal.
- The icons of five warnings are visible again: the message of an error, an error in `koba.json`, the error
  of a run, the error before a report goes out, and "check first". A test finds an icon name that does not
  exist.
- `mise run checks:test` uses a new database for each run, and removes it at the end. An old test database
  without the last columns does not stop the tests now.
- `mise run verify` also uses new databases for each run. Two worktrees can run it at the same time, and one
  run does not wait for the rows of the other.

## [0.21.0] - 2026-12-26

### Added

- The page "Sessions" shows the agent sessions in local Entire checkpoints, by day, with the title, the agent,
  the model, the tokens, and the branch. Koba reads them every 30 minutes, without the network and without a
  change of the repository.
- The page says which checkpoints are not on this computer, and shows a `git fetch` command to get them.
- The page of one session shows its prompts, responses, tool calls, subagents, and checkpoints. It has filters
  with counts, "Save as default", a jump to a checkpoint, and links to the tickets of its commits.
- "Download the transcript" gives the raw file of a session.
- `KOBA_TRANSCRIPT_ACCESS` says who can open the agent sessions. The default, `local`, permits only this
  computer.

## [0.20.1] - 2026-12-26

### Fixed

- A ticket shows "waiting answer" only for a real open question. The state of an active agent decides
  the badge, "Waiting for you", and Home. Without an agent, a requirement in the text of an issue is
  not a question now.
- A closed issue, and an issue that is "Done" on the board, shows "done", also when the last step of its
  agent was an earlier one.

## [0.20.0] - 2026-12-26

### Added

- The top menu has "Plan". The page offers each repository with a clone on this computer, and shows the
  last plans of all repositories.

### Changed

- The planner is not on the Tickets page now. The link "Plan new work" there opens the Plan page with the
  same selected repositories.
- An error of the planner keeps your text and the selected repository.

## [0.19.0] - 2026-12-26

### Added

- The planner writes its drafts with the rules of `.koba/spec.md` and `.koba/plan.md` of a repository,
  and of the same files in a part. The Steps page shows these files.
- A draft shows the parts of the repository that it changes. You can correct them, write the drafts
  again for them, and the ticket names them in the line `Parts:`.

## [0.18.2] - 2026-12-26

### Changed

- An agent works only on its own ticket. For other work, it says that you start a new agent, so that
  a conversation stays short and costs less.

### Fixed

- The page of a ticket shows the active agent, also when a later start failed.

## [0.18.1] - 2026-12-26

### Changed

- The question of an agent is shorter. The whole box of an answer is the button, and only an answer
  that you cannot undo says so. What waits and what continues are in "Context".
- A ticket says one time that it needs your decision. Before, it said it three times.

## [0.18.0] - 2026-12-26

### Added

- `mix koba.setup --repository owner/name` shows what Koba found for one repository, with the source
  of each value: the tracker, the project, the default branch, the branch names, the worktree folder,
  and the statuses. You correct a value by hand, add a file, or ask an agent in plain words. Only
  `yes` writes `koba.json`.
- A repository can have its own `default_branch`, `branch_names`, `worktrees`, and `statuses` in
  `koba.json`. New worktrees of agents and the tickets use them. An older Koba refuses a file with
  these fields, so update Koba first.

## [0.17.0] - 2026-12-26

### Added

- A ticket shows the question of an agent as a decision: what it asks, each answer with its result,
  the recommended one, and the context. One click sends the answer to the same conversation.
- An agent asks with the program `ask`, which checks each part of the question. Koba keeps each
  question with its answer, or with how it closed.
- Each state of an agent has one sentence that says what you must do.
- Home, the tickets, and the Agents page show an open question in one line with a link.
- `KOBA_SESSION_PREFIX=test-` gives the Rex sessions of a second Koba server another name.

### Fixed

- The message of an agent goes away when you answer it, or when the agent works again.
- The message of an agent shows its Markdown: bold text, lists, links, tables, and code. It has no
  HTML of its own, no image, and only `https` links. The lists show it in one line of plain text.
- The first line of the message has no wrong indent.
- After a new start of Koba, a ticket keeps the last message of a headless agent.
- A quick message to a headless agent waits for the end of its last program.

## [0.16.1] - 2026-12-26

### Changed

- The pages show at once what an agent on this computer does, also when you write in its terminal.
  Each hook of the agent now tells Koba that there is news. Before, Koba looked every 3 seconds.

### Fixed

- The change of a file in a worktree does not load your open pages again.

## [0.16.0] - 2026-12-26

### Added

- When the default place is Rex, each plan and each report of a review runs in a Rex session of this
  computer. The session shows what the model writes and which files it reads, and it closes at the
  end. The model has the same limits as before, and gets no key of your shell.

### Fixed

- A push from a worktree runs the tests on temporary repositories only. Before, Git gave the tests
  the folder of the real repository, and they changed its configuration.

## [0.15.2] - 2026-12-26

### Changed

- An agent in Rex waits only for a decision of the owner: a push, a pull request, a merge, a release,
  or a real question. Koba refuses each other permission question at once, and the agent finds a
  simpler way.
- An agent keeps the name of its Rex session.

## [0.15.1] - 2026-12-26

### Added

- A repository keeps the instructions of the steps in `.koba/steps/`, and a part of a monorepo can
  add its own. An agent gets them after the text of Koba, and the later text wins. The line
  `Parts: apps/web` in a ticket names the parts.
- The Steps page shows each text with its source, and the files of the selected repository.

## [0.15.0] - 2026-12-26

This release is empty by mistake. Use 0.15.1.

## [0.14.2] - 2026-12-26

### Fixed

- "Open in the Rex app" also brings the app to the front.

## [0.14.1] - 2026-12-26

### Fixed

- "Open in the Rex app" works when more than one Rex app is connected. It uses the one of this
  computer.
- The step of a ticket follows its agent, on the ticket and in the lists. Before, it stayed at
  "Backlog" until the next read of Git and the board.

## [0.14.0] - 2026-12-26

### Added

- Plan new work at the top of a repository. Write an idea, and Koba makes drafts of backlog items,
  each with a spec and a plan. Change them by hand, or ask for a change.
- Add a draft to Backlog or to Todo in Linear or in GitHub, move it to Todo, and start an agent.

### Security

- The model that plans only reads files. The usual places of keys are closed for it.
- Koba makes a ticket only after a click, and it never sends the request a second time by itself.

## [0.13.0] - 2026-12-26

### Added

- Start an agent for a ticket: from the ticket, from each list of tickets, and from Home. It works
  in the worktree of the ticket, headless or in a new session on a Rex server.
- The ticket shows the state of the agent, its step, and its last answer. You can write to it, send
  it to a step, see its terminal, send a key, or stop it.
- The Agents page has the last agents, the Rex servers that Koba finds, and the default place. It
  can start the Rex server of this computer on the tailnet.
- The Steps page changes what an agent does in each of the 20 steps, for all repositories or for
  one. A step can be skipped.

### Security

- Without a yes, an agent cannot push. A merge and a release always need the owner.
- Koba starts an agent only for this computer, or for a person that Tailscale names.

## [0.12.1] - 2026-12-26

### Changed

- Koba does each of its regular reads every 30 minutes. Before, it read the tickets and the pull
  requests every 5 minutes, the workspace every 10 minutes, and the leftovers and the repository
  tasks every hour. "Run now" still reads at once.

## [0.12.0] - 2026-12-26

### Added

- Each kind of work has its own queue: checks, network, reports, and Discord. A check starts
  only when the processor has free time, and runs with a low priority. The page shows the queues.
- Up to 3 runs go at the same time. A second run of a task, or another step in a run that works,
  waits in a list, and the page can remove it.
- A dry run of "Publish to Discord" shows the exact message and sends nothing.

### Changed

- Projects with the same repository share its checks in a run.
- The trace shows one line for each project, and the page gets the parts, the report, and the
  output only when they are open.

## [0.11.1] - 2026-12-26

### Added

- `OSHABERI_API_TOKEN` can be a reference to 1Password. Koba reads the token at each start.

## [0.11.0] - 2026-12-26

### Added

- Run one step of a review by hand, for one project or for all that skipped it. The workflow
  and the trace say that the step ran by hand, when, and what its state was before.
- "Publish to Discord" by hand: Koba shows each thread, waits for a confirmation, and sends
  the report through Oshaberi. It needs `discord` in `koba.json` and `OSHABERI_API_TOKEN`.

### Changed

- The page of a task reads its data at most two times each second during a run.

### Fixed

- A regular read that broke stayed "running" in the history.

## [0.10.0] - 2026-12-26

### Added

- The page of a task has the trace of each run: every piece of work with its start, its time,
  and its log. The log grows while the program runs.
- Metrics: the time of each run, the usual time and the failures of each check, and the
  tokens and the cost of the reports.
- Warnings when a task gets slower, gets worse, or is stuck, on the pages and as a
  notification of macOS.

### Changed

- Koba keeps every run. Before, it kept the last 50.

## [0.9.0] - 2026-12-26

### Added

- A repository defines its checks itself, as `mise` tasks that start with `checks:`. A review
  runs them one by one, and shows the step that runs now, its code, its output, and its time.
- A page with every `mise` task of every repository and its code, with a search.
- The page of a task shows the code of each step of Koba: queries, commands, and the prompt.

### Changed

- `checks` in a task of `koba.json` is now optional. Without it, the repository decides.

## [0.8.0] - 2026-12-26

### Added

- A Tasks page with all that Koba does at fixed times: its regular reads, and reviews from
  `tasks` in `koba.json`. Each task can start by hand, and its page shows the workflow, the
  step that it is at, each project, and the last runs.
- Daily and weekly reviews of each active Linear project. Koba runs the `mise` checks of its
  repositories in its own copy, and a Claude model without tools writes a short report. The
  reports stay in Koba: nothing goes to Discord yet.
- Specs for K8 and K9, an index of all specs, and a page about the project board. The
  older specs now say what later releases changed.

## [0.7.2] - 2026-12-25

### Fixed

- A stage from a pattern reads "on a branch integration/*", not as the name of a branch.

## [0.7.1] - 2026-12-25

### Fixed

- Work that a force-update removed from a branch shows "no longer on dev", for
  example. Koba 0.7.0 said that it was still there, and could show its local branch as
  "safe to clean" although no other branch had the work.
- "Safe to clean" needs a proof in Git for each part of the way to a stage. A name of a
  branch is not sufficient.
- The pages are faster with thousands of merged pull requests.

## [0.7.0] - 2026-12-25

### Added

- `flow` in `koba.json` names the branches in order, and the pattern of a production
  tag. Koba shows how far the merged work of each ticket is: on an integration
  branch, on a development branch, on main, or in production. It follows squash merges.

### Changed

- The steps use the stage of the merged work: 12 before main, 13 on main, and 19 in
  production.
- A commit that a merged pull request has is no longer "not merged", and its branch
  can be "safe to clean" after a squash merge.

## [0.6.0] - 2026-12-24

### Added

- Each ticket shows its pull requests from all repositories: open, draft, stuck
  with the reason, or merged. Koba finds them by the link in the tracker, the
  branch name, and the title.

### Changed

- The developer dashboard at `/dev/dashboard` is off by default.

## [0.5.1] - 2026-12-24

### Fixed

- Tickets load when the GitHub token has no `read:project` scope. Only the board
  status is then not known, and the log says so.
- `mix koba.setup` also finds a completed Linear project that still has open issues.

## [0.5.0] - 2026-12-24

### Added

- `linear.tickets: "active"` in `koba.json` reads only the current cycle and the
  started tickets, for a workspace with thousands of tickets.
- A ticket number in a branch or worktree finds its Linear issue, also when
  `koba.json` does not have the project of the issue.
- `skip_folders` in `koba.json` names folders that are not a part of the workspace.

## [0.4.0] - 2026-12-24

### Added

- `koba.json` describes a workspace: the trackers, the submodules, and the related
  repositories of each repository. Keep it in the root repository.
- `mix koba.setup` finds these values and writes the file. It keeps what you wrote.
- Tickets from Linear, next to GitHub issues. One repository can have more than one
  Linear project, and one project can belong to more than one repository.
- Branches such as `feature/app-7-example` match the Linear issue, also when the
  issue moved to another team.
- The Map page shows the repositories that work together.

### Changed

- Home shows a card only for a repository with work in progress.
- Tickets shows the first 150 tickets. Those that nobody started are last.
- Koba saves only the tickets that changed.

## [0.3.0] - 2026-12-24

### Added

- Home shows what waits for you and what is in work, in all repositories.
- Koba reads the tickets of each repository that has open issues on GitHub.
- The Tickets page has a filter for one or more repositories. The address keeps it.
- Each repository has a link to its tickets in Koba and a link to GitHub, also with
  a right-click on its name. Select more than one to open them together.
- A repository that tracks its work in Linear shows its Linear project.
- Local settings for the workspace and the GitHub owners, in `mise.local.toml`.

### Changed

- The address of a ticket has its repository: `/tickets/owner/name/1`.
- Koba compares local work with the default branch of each repository.

## [0.2.0] - 2026-12-24

### Added

- Show the closed tickets that left worktrees or branches on this computer, with
  their size, and say which are safe to clean. Koba removes nothing.
- Show the size of the caches that all worktrees share.

### Fixed

- A ticket that waits for a release or a deploy does not show "Released" or
  "Deployed". Each step has the name of its work.

## [0.1.0] - 2026-12-24

### Added

- Read the open issues of one GitHub repository, with no write request.
- Infer a state for each issue from its board status, comments, and tags.
- Show "Waiting for you" and the evidence for each state on a local page.
- Keep each state in PostgreSQL through one durable Jido agent for each issue.
- Show each repository of the workspace with its children, activity, open issues,
  and pull requests.
- Show the local work of a ticket that is not in `main`.
- Show the step of each ticket, from 1 (backlog) to 20 (published and reported).
- Give each state a color, and each wait an icon above its text.

### Changed

- The interface uses shadcn components from SaladUI. daisyUI is removed.
- A menu selects the light, dark, or system theme.

### Fixed

- The page had no styles, because macOS stopped the Tailwind 4.3.0 binary.
  Koba uses Tailwind 4.3.5, and `mise run verify` builds the stylesheet.
