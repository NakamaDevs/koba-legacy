# K34: Work with many computers from one Koba

Issue: [#56](https://github.com/NakamaDevs/koba/issues/56). Release: part 1 in `v0.26.0`. State: part 1 is released.
Part 2 has no release yet.

## Goal

One Koba, the **server**, shows the work on many computers. A small Koba on each computer, the **connector**, reads
its clones, its worktrees, and its Rex server, and sends their state. Later, the owner also selects the computer
where the work on a ticket runs.

## Two parts

| Part | What it gives | Criteria |
|---|---|---|
| 1, this release | Add and remove a computer, connect again, and show its state. It only reads | K34-AC1 to K34-AC19 |
| 2, a later ticket | Start and follow a step on a computer, keep its result without a connection, and one ticket on one computer | K34-AC21 to K34-AC26 |

**In part 1, the server and the connector must be on the same computer.** Koba has no sign-in yet
([#57](https://github.com/NakamaDevs/koba/issues/57)), so the server listens only on its own computer. A connector
from another address is not possible in this release. Part 1 is the base for the server of
[#58](https://github.com/NakamaDevs/koba/issues/58). [K36](k36-sign-in-to-the-server.md) changes this: in its server
mode, a connector from another address can connect.

## Decisions

**The connection**

1. **The owner decided: each computer connects out to the server, with one Phoenix channel and fixed messages.** The
   server is never in a BEAM cluster with a computer of the owner, because a node of a cluster can run any code on
   each other node. The connector does not start the distribution of Erlang.
2. **The connector is the same program with another command:**

   | Command | What it does |
   |---|---|
   | `mise exec -- mix koba.connector --add` | Asks for the code, adds this computer, and ends |
   | `mise exec -- mix koba.connector` | Connects, and works until somebody stops it |

3. **The connector opens no port and uses no database in part 1.** It starts no page, API, task, agent, or poller of
   Koba.
4. **The client is `websockex` 0.5.2.** Phoenix has no channel client for Elixir. This package is already in `mix.lock`
   through `req_llm`, so `mix.exs` only names it, and `mix.lock` gets no new package.
5. **The connection must be encrypted, except on the same computer.** An address of the server with `http://` is good
   only for `127.0.0.1`, `localhost`, and `::1`. For another one, the connector ends before it sends something. With
   `https://`, it checks the certificate, and no setting stops this check.
6. **The server checks each connection before the code or the key,** with the rule of the API
   ([K29](k29-use-koba-from-outside.md)): the request comes from this computer, has a local `Host` name, and has no
   header of a proxy. It also refuses each request with an `Origin`, because only a browser sends one. The socket does
   not go through the plugs of the API and the pages, so it needs its own check. Long polling is off.

**Add a computer**

7. **The page makes a code.** The owner writes a name for the computer, and Koba shows the code one time. The name has
   1 to 40 characters, and no other computer has it. The computer does not send its own name.
8. **A code works one time, for 10 minutes.** It has 80 random bits. A new code ends the code before it. Two connectors
   that use the same code at the same time cannot both get in.
9. **The connector asks for the code on its standard input,** so the code is not in a command, in the history of the
   shell, or in the list of processes. Ctrl+C at this question sends nothing to the server.
   In a terminal, Erlang shows its menu first, and a second Ctrl+C ends the command.
10. **The connector makes its own key** of 32 random bytes, and sends only the SHA-256 hash of it with the code. A
    connection with a code can only add a computer. The key replaces an earlier key only when the server accepts it.
    When the answer is lost, the connector tries the new key before it reports an error.
11. **The key is in `~/.koba/connector-key`,** with the same rules as the key of the API: only its user can read it.
    When another user can read it or write its folder, the connector does not start.
12. **The code and the key go in the field for the `auth_token` of Phoenix,** which is a header. They are never in an
    address, a log, or an error, also when a process ends with an error. The server keeps only the hash of each one.

**Remove a computer**

13. **"Remove" needs a confirmation.** Koba then deletes the computer, the hash of its key, and its state, and it closes
    the connection at once. The clones and the files of the computer do not change.
14. **A removed computer cannot connect again.** The server looks for the computer again at the join and at each
    message, so a connection that starts during the removal also ends. The connector then ends with the text that the
    server does not know this computer. The owner can add it again with a new code.

**Connect again**

15. **The connector connects again by itself** after sleep, a lost network, or a new start of the server. It waits 1 s,
    and then longer, up to 30 s. It sends a sign of life every 15 s. When the answer does not come in 10 s, it closes
    the connection and connects again. Only an unknown key, or decision 16, ends the connector.
16. **A computer has one connection, and the newest one wins.** The server tells the older one, and that connector ends.
    So a connection that died during sleep does not stop a new one, and two connectors do not fight.
17. **The page says "Connected" only for a connection that is there now.** Otherwise it says "Not connected since 14:05"
    and keeps the last state with its time. This is not an error of the work on that computer.

**The messages**

18. **The list of messages is fixed.** Except for the messages of the Phoenix channel itself, there are only these:

    | From | Message | Fields | What it does |
    |---|---|---|---|
    | Server | `read` | `id` | Asks for the complete state |
    | Server | `read_folder` | `id`, `folder` | Asks for the state of one clone |
    | Server | `replaced` | None | A newer connection is there |
    | Computer | `add` | `key_hash` | Adds the computer. Only with a code |
    | Computer | `state` | `id` or null, `version`, `rex`, `clones` | The complete state |
    | Computer | `folder` | `id`, `clone` | The state of one clone |
    | Computer | `refused` | `id` or null, `reason` | The computer does not do the request |

19. **The computer refuses each other message,** and also a known one with an unknown, missing, or wrong field, or with
    more than 16,000 bytes. It starts no program, sends `refused`, and stays connected. The reasons are
    `unknown_message`, `wrong_message`, `unknown_folder`, `file_error`, and `read_failed`. The answer does not repeat
    the message.
20. **The server does not trust a computer.** It checks each field of a message, and refuses one with an unknown field
    or with more than 1,000,000 bytes. The last good state stays. A computer can change only its own state, and the
    page shows each value as plain text. A state has at most 2,000 clones. Single clones (`folder`) cannot make it larger
    than one message `state` can be: the server refuses the clone. The computer uses the same rules before it sends a
    state, so one clone cannot stop the others: a value that the server would refuse is null, and no folder is there two
    times. With more than 2,000 clones, it sends `refused` with `file_error`. A time must be in the years 1970 to 9999
    in UTC, because a page cannot show each other one. The page shows "not known" for a wrong time in an old row.
21. **The computer sends its state** when it connects, every 5 minutes, and when the owner presses "Read again". That
    button is there for the computer (`read`) and for each clone (`read_folder`). The computer does one read at a time:
    a request during a read gets the result of the next one. One command of Git has 30 seconds, one clone has 2
    minutes, and a complete read has 4 minutes. After that, the computer sends that it does not know this number or
    this clone, or it sends `refused` with `read_failed`. Then the next read starts.

**The limits of the computer**

22. **The file `~/.koba/connector.json` decides what the server can see.** The owner writes it on the computer:

    ```json
    {
      "server": "http://127.0.0.1:4150",
      "folders": [{"name": "work", "path": "~/Developer/example", "skip": ["old"]}]
    }
    ```

    Each folder is a clone, or it has clones below it. `skip` is optional. To permit only one repository, name only its
    folder. A submodule is only in the state when the clone above it is also in the folder. A name in `skip` means the
    real folder: on a disk that ignores upper and lower case, `Old` also skips `old`. The connector gives a warning at
    its start about a name in `skip` that is missing.
23. **No message can change this file, and the connector never writes it.** The connector reads it before each read, so a
    change counts for the next one. With an error in the file, an unknown field, or a file that another user can write,
    the connector does not start. When this occurs later, it refuses each request with `file_error`.
24. **The server names a clone as `work/app`,** the name of the folder and the path below it. The connector accepts only
    a name that its own search found in the folders of the file. It refuses an absolute path, `..`, and a link that
    goes out of the folder, before it starts a program there. A clone whose Git folder uses the branches of another
    repository, with `commondir` or with a link that goes out, is also not in the state.

    **With a link in the branch data, the connector reads nothing there with Git.** This data is `HEAD`, `config`,
    `config.worktree`, `packed-refs`, `commondir`, `worktrees` with its entries, and `refs` and `reftable` with all below them. The rule
    is the same for a clone and for a worktree, and the connector does not look behind a link. When all these links stay
    in the folder, the clone or the worktree is in the state as not known. The link of `.git` itself is not a part of
    this rule: it must stay in the folder.
25. **A worktree outside the folders of the file stays private.** The connector does not read it, and sends only the
    number of such worktrees. A clone or a worktree in a folder can also name a work folder outside, with
    `core.worktree`. The connector does not look for changes there, and `changes` is null. Git also keeps old entries of
    worktrees. The connector reads a worktree only when its Git folder belongs to this clone. An entry whose folder is
    gone, which Git calls `prunable`, does not count.

**The data**

26. **Only these fields go to the server:**

    | Part | Fields |
    |---|---|
    | The computer | The version of Koba, and its Rex server: `works`, `off`, or `not_installed` |
    | Each clone | `folder`, `repository` (`OWNER/NAME` or null), `branch`, `changes` (a number or null), `last_commit_at`, `worktrees`, and `worktrees_outside` (a number or null) |
    | Each worktree | `folder` (relative to the folder of the file), `branch`, `changes` (a number or null), and `last_commit_at` |

    Null in a number says that Git gave no good answer. The page then says "not known", and never "no changes".
    Null in `branch` or `repository` says that there is none, or that Koba cannot send its name. The page then says "no
    known branch", or shows no repository. `last_commit_at` is a time, `"none"` when Git says that there is no
    commit, or null when Git gave no good answer. All are null when the branch data has a link (decision 24).

    Code, names of changed files, commit messages, transcripts, keys, logins, absolute paths, and the address of a
    remote stay on the computer. An address of a remote can have a token.
27. **Each computer reports only its own Rex server,** and not the other servers that its Rex knows. Those belong to
    other computers.
28. **The connector only reads.** Its reads of Git do not fetch and do not write the index. The settings of a clone can
    name programs, and Git starts none of them for a read: no filter (Git LFS uses one), no file watcher, and no program
    for signatures. When a filter has a name that Koba cannot give to Git again, because it is not UTF-8, `changes` is
    null and Git does not look for changes. The present read of the state of Rex does not start a server. The server
    cannot start, stop, or change something on a computer.

**The pages**

29. **"Computers" is a new link in the menu.** The page has an entry for this computer, with links to its repositories
    and agents, and one for each other computer: its name, its connection, its Rex server, and the numbers of its clones
    and worktrees. Each other computer has its own page with its clones and worktrees.
30. **The other pages, the API, the command, and MCP do not change in part 1.** They show only the computer of the server.
31. **"Add a computer", "Remove", and "Read again" need the same right as a start of an agent**
    ([K17](k17-agents.md)). An agent must not press "Add a computer" or "Remove" in a real Koba without the yes of the
    owner, and `AGENTS.md` says so.
32. **The computers and their state have their own tables.** The row of the workspace of the server does not change.
33. **A Koba without another computer works as before,** without a new setting or file.

**Part 2**

These decisions of the ticket stay for part 2. This spec gets their details before the build of part 2:

34. **New fixed messages:** start a step, follow it, read its result, send a text to its session, and stop it. There is
    no message "run this command".
35. **The computer checks its own rules** for a push, a merge, a release, and a deploy. The server cannot permit what the
    file of the computer forbids.
36. **A lost connection does not stop a step.** The computer saves the result with an identifier, and sends it until the
    server confirms it. The server uses each identifier one time.
37. **One ticket runs on one computer.** The server refuses a second start, also when the first computer is not
    connected.
38. **The work on the computer of the server uses the same code** as the connector.

## Limits

- Part 1 has no use for a second real computer yet, because of the limit in "Two parts". Koba cannot see a raw tunnel,
  such as SSH port forwarding: its requests look like requests from this computer. Do not make one for a connector
  before #57.
- Each program of the same user can read the key of the connector, as it can read the key of the API.
- The names of folders, repositories, and branches go to the server and are on its pages. Do not name a folder in the
  file when these names must stay private.
- When the server ends without a normal stop, the time in "Not connected since" can be up to 5 minutes too early.
- After sleep, the connection can need up to 60 seconds.
- The connector does not start by itself after a new login of the user.
- A change in the state of a clone can take 5 minutes to be on the page.
- No filter starts, so a file of Git LFS, or of another filter, can count as changed when only its time changed. The
  number is then too high. `git status` in this clone corrects it.
- The number of changes of a clone does not count changes inside a submodule. The submodule is a clone of its own in the
  state, except in a folder that the search does not open, such as `vendor`.
- When a folder of the file is itself a submodule or a worktree, it is not in the state, and nothing says why. Its Git
  folder is in another clone, and the connector does not read outside the folders. Name the folder of that clone.
- With a Git before 2.36, no worktree and no value of a clone is known. With a Git before 2.43, a clone without a commit
  has "Last commit: not known" in place of "none".
- The connector skips a folder whose `.git` it cannot read, or whose `.git` is not a file or a folder. Only its terminal
  says so.
- Koba cannot send a name that is too long or has a character that cannot be printed. The limits are 1,000 characters for
  a folder, 500 for a branch, and 100 for the owner and for the name of a repository. A clone in a folder with such a
  name is not in the state, and nothing says so. For such a worktree, and for more than 2,000 worktrees, the page says
  "Worktrees not known" at the clone.

## Criteria of part 1

All computers are invented. Each server and each connector has its own home folder, port, database, and
`KOBA_SESSION_PREFIX=test-`, and a false `rex`. No test uses port 4150, `koba_dev`, `~/.koba`, or a real Rex session.

```gherkin
Scenario: K34-AC1 Two computers
  Given a server and two connectors with different folders, clones, worktrees, and Rex states
  When both connect
  Then the page shows both names as connected, each with its own repositories, worktrees, and Rex state
  And a change in a clone is on the page after "Read again"

Scenario: K34-AC2 A code works one time for 10 minutes
  Given a code from the page
  When two connectors use it at the same time
  Then exactly one computer is added
  And a code that is used, 10 minutes old, or older than a newer code adds nothing

Scenario: K34-AC3 The own key of each computer
  When two computers are added
  Then each one has a different key in a file that only its user can read, and the server has only the hashes
  And a connector whose key another user can read does not start

Scenario: K34-AC4 Remove a computer
  Given two connected computers
  When the owner removes one and confirms it
  Then its connection closes in one second, its connector ends, and its key and state are not in the database
  And it cannot connect again with its key, also when the removal occurs during a connect
  And the other computer stays connected

Scenario: K34-AC5 Connect again
  Given a connected computer
  When the network stops without a close, or the server starts again
  Then the page says "Not connected since" with the time, and keeps the last state
  And at most 60 seconds after the network is back, the same computer is connected with a new state

Scenario: K34-AC6 A message that is not on the list
  When the server sends an unknown message, or a known one with an unknown, missing, or wrong field, or too many bytes
  Then the connector refuses it with a reason that does not repeat it, and starts no program
  And the next correct message works on the same connection

Scenario: K34-AC7 A folder that is not on the list
  When the server asks for another folder, an absolute path, a path with "..", or a link that goes out
  Then the connector refuses it with "unknown_folder", and starts no program there
  And a worktree outside the folders is only a number in the state
  And a clone with a link in its branch data that stays in the folder is not known, and Git reads nothing in it

Scenario: K34-AC8 The file of the computer
  When the server sends each message of the list
  Then the file of the computer has the same bytes as before
  And after the owner removes a folder from it, the next state does not have this folder
  And with an error in the file, or a file that another user can write, the connector gives no state

Scenario: K34-AC9 Data stays on the computer
  Given a clone with a secret in a file, in a commit message, in a file name, and in the address of its remote
  When its computer sends its state
  Then each message has only the fields of decision 26
  And no secret and no absolute path is in the messages, the database, or the page

Scenario: K34-AC10 No code or key in a text
  Given a log of the server and of the connector at the level debug
  When a computer is added, connects, uses a wrong key, and has an error in its process
  Then no code and no key is in a log, an address, an error, the arguments of a process, or the database
  And a new load of the page does not show the code again

Scenario: K34-AC11 No access
  Given a correct key
  When a connection has an Origin, another Host name, or a header of a proxy, or comes from another address
  Then the server refuses it
  And it also refuses no key, a wrong key, and the key of the API, and saves nothing

Scenario: K34-AC12 The server only reads
  When the server sends each message of the list
  Then the connector starts only reads of Git and the read of the state of Rex
  And no filter, file watcher, or program for signatures of a clone starts
  And the files, the index, and the refs of each clone are the same, and no Rex server or session starts

Scenario: K34-AC13 The connector opens nothing
  Given a connector with an own port and database in its settings
  When it is connected
  Then its process listens on no port and has no connection to a database
  And it is not a node of Erlang

Scenario: K34-AC14 A wrong message from a computer
  When a computer sends an unknown field, a wrong type, too many bytes, or the identifier of another computer
  Then the server saves nothing from it, and the last good state of each computer stays
  And a branch name with HTML is plain text on the page
  And both pages show the lowest and the highest value of each field, and an old row with a wrong time

Scenario: K34-AC15 A Koba without another computer
  Given the settings of the version before
  When Koba starts
  Then all tests from before pass, no connector starts, and no file of a connector exists
  And mix.lock has no new package

Scenario: K34-AC16 Only the owner adds and removes
  Given a visitor who cannot start an agent
  When the visitor sends the events to add, remove, or read again
  Then nothing changes, and no message goes to a computer

Scenario: K34-AC17 The address of the server
  When the file has an address with http:// that is not this computer, or https:// with a wrong certificate
  Then the connector sends no code and no key, and says why

Scenario: K34-AC18 Two connectors with one key
  When a second connector connects with the same key
  Then the newer connection stays, and the older connector ends and does not connect again

Scenario: K34-AC19 The texts
  Then README.md has both commands and the format of the file
  And it says that a connector from another address is not possible in this release
  And AGENTS.md says that an agent adds or removes a computer only with the yes of the owner
```

## Criteria of part 2

Part 2 is not in this release, and no test has these identifiers yet.

```gherkin
Scenario: K34-AC21 A step on another computer
  When the owner starts a ticket and selects a computer
  Then the step works in the clone of this computer, and the page of the ticket shows the step and the computer

Scenario: K34-AC22 The network stops for 10 minutes
  Given a step that works on a computer
  When the network stops for 10 minutes, and the step ends in this time
  Then the page says "Not connected since", and not that the step failed
  And its result comes exactly one time after the network is back

Scenario: K34-AC23 One ticket on one computer
  Given a ticket that runs on one computer, connected or not
  When somebody starts it on another computer
  Then no second run starts

Scenario: K34-AC24 The rules of the computer
  Given a computer whose file forbids a push, a merge, a release, or a deploy
  When the server asks for a step that does it
  Then the computer refuses the action

Scenario: K34-AC25 No free command
  When the server sends a message that is not on the list of part 2, or a command in a field
  Then the computer refuses it, and starts no program

Scenario: K34-AC26 A new start of the connector
  Given a result that the server did not confirm
  When the connector starts again
  Then it sends this result, and the server uses it one time
```

## Proof

The tests have the identifiers in their names. `evidence/k34/NOTES.md` gets:

- the proof with one server and two real connector processes on this computer, with invented data, for K34-AC1, K34-AC4,
  K34-AC5, and K34-AC13;
- the pages in a real browser, at 1280 and 375 pixels;
- the text of the ticket for part 2. Koba and its agents do not make this ticket.

Before a long proof, rebase on `main`, as #61 showed. Look at the settings of each invented server before its start.
