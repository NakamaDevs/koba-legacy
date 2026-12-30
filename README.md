# Koba

Koba (工場, a small workshop) is a small software delivery center on
[Jido](https://github.com/agentjido/jido). It shows the real state of each
ticket and the evidence for it.

The server reads trackers and connector inventories. Local Koba can run work that the owner starts.
It can add selected drafts to a tracker. A permitted step can publish changes.
A review runs the checks in Koba's own copy of a repository.

- **Home:** what waits for you, and what is in work, in all repositories.
- **Tickets:** the open GitHub and Linear issues of all repositories, or of a
  selection. Each one has a state, a step from 1 (backlog) to 20 (published and reported), what it waits for, and
  the local work that is not in `main`.
- **Done, still on this computer:** the worktrees, branches, and build output of
  closed tickets, and which of them are safe to clean.
- **Repositories:** each repository of a workspace, with its children, its
  activity in 30 days, and its open issues and pull requests.
- **Map:** the repositories that work together, and why.
- **Jido:** why a save of a ticket failed, and the numbers of the Jido agents. "Open Jido Studio" shows each agent, its
  state, and its last turns. Both only read, they are only in the memory of Koba, and a server does not have them.
- **Computers:** the clones, the worktrees, and the Rex server of each computer that you add. Koba only reads them.
- **Tasks:** what Koba does at fixed times. Start a task by hand, open its workflow, and
  see the step that it is at. A daily or weekly review runs the `mise` checks of each
  active Linear project, and Claude writes a short report.

Koba is an early version. The steps and the state rules follow the project board
of [Atode](https://github.com/NakamaDevs/atode), so another board needs changes in
`lib/koba/tickets/`.

## Run

You need mise, Docker, and a `gh` login that can read the repository.

```sh
mise trust
mise exec -- mix deps.get
mise run server
```

This is a development copy: a changed file changes Koba at once. For each day, use the built release. It updates in
seconds, also while agents work, and one command goes back. [This guide](docs/local.md) has each step:

```sh
mise run local:update
mise run local:start
```

Two copies of Koba cannot use one database. For a development copy next to the release, set `PORT` and
`KOBA_DATABASE_URL`, for example `ecto://postgres:postgres@localhost:54391/koba_copy`.

Open <http://127.0.0.1:4150>. The page listens on loopback only and has no
sign-in. Koba reads the tickets, the pull requests, and the repositories every
30 minutes. "Run now" on the Tasks page reads at once.

When the process of Koba ends with an error, `mise run server` starts it again, at most 5 times one after the other.
Ctrl+C stops it. When the database does not answer, Koba stays, and its page says so.

To open Koba from your other computers, share the port on your Tailscale network
with `tailscale serve --bg 4150`. Stop it with `tailscale serve --https=443 off`.
Each device that can reach this computer can then read Koba, and start, stop, and pause
its tasks. Do not use Funnel, which is public.

Put your own settings in
`mise.local.toml`. Git ignores this file, so private names stay on your computer:

```toml
[env]
KOBA_WORKSPACE = "~/Developer/example"   # the folder that holds your repositories
KOBA_OWNERS = "example-org"              # GitHub accounts, with commas between them
KOBA_GITHUB_ACCOUNT = "example-user"     # The account of `gh` for Koba, whatever account is active
KOBA_SESSION_PREFIX = "test-"            # Only for a second server: another name for its Rex sessions
KOBA_TRANSCRIPT_ACCESS = "local"         # Who can open the agent sessions: "local" or "person"
KOBA_NOTIFICATIONS = "off"               # Only if you do not want the notifications of macOS
KOBA_DURABLE_STEPS = "on"                # New runs with steps go on when Koba stops. It is off at the start
```

### On a server

Koba can run on a server, behind a reverse proxy with HTTPS. There, only one owner can sign in, with an OpenID
provider such as the one of your other private sites. This needs the build for production, and these settings of
its environment. [The guide for a server](docs/server.md) has each step with Docker Compose.
Without one of these settings, Koba does not start. Only `PHX_SERVER`, `GITHUB_TOKEN`, and
`KOBA_CONFIG_JSON` are different.

| Setting | What it has |
|---|---|
| `KOBA_SERVER` | `true` |
| `KOBA_PRIVATE_SITE_PEERS` | The exact IP address of the proxy on its network, such as `172.20.0.2`. Put a comma between two addresses. Koba refuses each other client. Set it before the update |
| `PHX_SERVER` | `true`. A release needs it. Without it, a release starts but opens no port, and shows no error |
| `PHX_HOST` | The name of the server, for example `koba.example.com`, without `https://`, a port, or a path |
| `KOBA_OPENID_ISSUER` | The address of the provider, exactly as its `issuer` in `/.well-known/openid-configuration` |
| `KOBA_OPENID_SUBJECT` | The fixed subject ID (`sub`) of the owner. Not a name or an email address |
| `KOBA_OPENID_CLIENT_ID` | The client of Koba at the provider |
| `KOBA_OPENID_CLIENT_SECRET` | The secret of this client |
| `DATABASE_URL` | The PostgreSQL database, as `ecto://USER:PASSWORD@HOST/DATABASE`. Encode special characters of the password, for example `#` as `%23` |
| `SECRET_KEY_BASE` | A random text of at least 64 bytes, from `mix phx.gen.secret` |
| `GITHUB_TOKEN` | Optional. Koba reads GitHub only with it |
| `KOBA_CONFIG_JSON` | Optional. The text of `koba.json`, with the GitHub accounts in `github_owners` |

At the provider, make a client with the code flow, a secret, and `RS256`. Its only address for the return is
`https://PHX_HOST/sign-in/callback`, with your name of the server. The client must accept its secret with
`client_secret_basic`, in the `Authorization` header. With only `client_secret_post`, each sign-in fails, and the page
says only "The sign-in did not work".

- The proxy must keep the `Host` header, set `x-forwarded-proto`, and pass WebSocket connections. `GET /health` gives
  `ok` without a sign-in, and no data.
- A session ends after 24 hours. "Sign out" ends it at once, but only in Koba and not at the provider. To end all
  sessions, change `SECRET_KEY_BASE` and start Koba again.
- The server starts no agent and no program. It reads GitHub, Linear, and `koba.json`, and it has no clones and no agent
  sessions. Use Koba on your computer for this work.
- A connector of your computer can connect to it, with the address `https://PHX_HOST` in `connector.json`.
- The command `koba` and an AI application cannot sign in, so they work only with a Koba on their own computer.
- The clock of the server must be correct, because a token is good only for a short time.

### Agent sessions

The Sessions page shows the agent sessions in the [Entire](https://entire.io) checkpoints of your local
clones, with their prompts, responses, tool calls, and subagents. Koba reads only Git data on this computer. It
does not fetch, it changes nothing in a repository, and it keeps no text except a title of 120 characters.

- By default, the pages and the download open only in a browser on this computer, at `localhost`. With
  `KOBA_TRANSCRIPT_ACCESS = "person"`, a person that `tailscale serve` names can also open them. Start Koba again
  after a change.
- Koba cannot see a raw tunnel, such as SSH port forwarding or `tailscale serve --tcp`. Its requests look like
  requests from this computer. Do not make such a tunnel to Koba for a person who must not read your sessions.
- The redaction of Entire can miss secrets, and it does not cover images. Read a downloaded file before you
  share it.

### Describe the workspace

```sh
mise exec -- mix koba.setup --dry-run
mise exec -- mix koba.setup
```

This writes `koba.json` in the workspace folder. For each repository it says where
its tickets are, and which repositories work with it. Correct it by hand: the next
setup keeps your values, and Koba reads a change in a few seconds. Commit it in the
root repository of the workspace, not in Koba. `KOBA_CONFIG` can name another path.
See [the format](docs/specs/k7-workspace-file.md).

To look at one repository, and to correct it:

```sh
mise exec -- mix koba.setup --repository owner/name
```

It shows the tracker, the project, the default branch, the branch names, the worktree folder, and
the statuses, each with its source. Answer `yes`, `no`, `change default_branch dev`,
`path docs/delivery.toml`, or `ask` with plain words for an agent. Only `yes` writes the file.
See [the rules](docs/specs/k22-repository-setup.md).

When work goes through more branches than main, name them in order in `koba.json`.
Koba then shows how far each ticket is, also after a squash merge:

```json
"flow": {"branches": ["integration/*", "dev", "main"], "production_tag": "prod-*"}
```

It is for all repositories, and a repository can have its own `flow`. Koba finds
production tags in the clones and does not fetch, so run `git fetch` there.
See [the rules](docs/specs/k11-flow.md).

Reviews are in `tasks` in `koba.json`. They need the `claude` program with a login:

```json
"tasks": [{"id": "daily-review", "name": "Daily review",
           "schedule": {"every": "day", "at": "09:00"},
           "only_changes": true}]
```

A check is a program from the default branch of your repository, and it runs with your
user account. The data of the project goes to the model. Nothing goes to Discord yet.
See [all fields](docs/specs/k12-tasks.md).

Each repository defines its checks as `mise` tasks: `checks` names all steps, and each step
is a task `checks:<step>`. See [the contract](docs/specs/k13-repository-tasks.md). The page
"Repository tasks" shows every task of every repository, with its code.

Koba keeps every run with its trace, logs, and metrics in its own database. On macOS, it
shows a notification when a task gets slower, gets worse, or is stuck. See
[the rules](docs/specs/k14-telemetry.md).

A step that a run skipped can start by hand on the page of the task. "Publish to Discord"
always starts by hand. It sends a report through Oshaberi after you confirm it, and it needs
`OSHABERI_API_TOKEN` in `mise.local.toml` (a reference such as `op://vault/item/field` is best:
Koba then asks 1Password at each start, and no file has the token) and [the threads](docs/specs/k15-step-by-hand.md) in
`koba.json`.

A task can keep the board of a repository up to date. Write the rules in `.koba/board.json` of the repository, and turn
the task on in `koba.json`:

```json
{"repository": "example/app", "board": {"schedule": {"every": "day", "at": "08:30"}}}
```

The page Tasks then has "Board of example/app". Koba shows each change first, and only your click changes GitHub. Without
the file, Koba makes a draft of the rules. To write, the sign-in for GitHub needs the rights `repo` and `project`. See
[the rules](docs/specs/k44-keep-the-board-current.md).

The bell shows what waits for you: a question of an agent, a failed run, a warning, a review that is ready, or a
computer that disconnected. Koba keeps each one until you act. On the page "Notifications", you can also turn on
Discord for a repository. Koba then sends each question and each failed run to its thread, with the same token. It is
off at the start, and a private ticket gives only its number, the kind, and the links. In `discord` in `koba.json`,
`feed` is the thread for a repository without its own one. `page` is the https address of Koba on your private network.
With it, a message has a link to the ticket, and one that shows the run in the Rex app. For a click on the notification
of macOS, install `terminal-notifier`. See [the rules](docs/specs/k49-notifications-and-discord.md).

A repository can add to the instructions of an agent with files such as `.koba/steps/07.md`, and a
part of it with `apps/web/.koba/steps/07.md`. A ticket names its parts in a line
`Parts: apps/web`. See [the rules](docs/specs/k19-instruction-files.md).

Open "Plan" in the menu, select a repository, and write an idea. Koba makes drafts of tickets from
it. See [the rules](docs/specs/k25-plan-page.md). The planner writes its drafts with the rules of
`.koba/spec.md` and `.koba/plan.md`, and of the same files in a part. You can correct the parts of a
draft before you add it. See [the rules](docs/specs/k24-planner-rules.md).

Each step of an agent can use its own model of Claude: open "Agents", and then "Models". After a failure,
the next try uses a better one. Without a setting, each step uses the default of Claude Code. The same page
shows what each model costs in each step. See [the rules](docs/specs/k50-model-of-a-step.md).

When the default place on the Agents page is Rex, each plan and each report of a review also runs in
a Rex session of this computer, where you can watch it. See
[the rules](docs/specs/k20-models-in-rex.md).

When an agent needs you, its ticket shows the question with answers that you can click. Home and the
lists show it in one line. See [the rules](docs/specs/k21-questions.md).

For Linear, set `LINEAR_API_KEY` in `mise.local.toml`. A key with read access is
sufficient. `LINEAR_API_KEY_EXAMPLE` is for the workspace `example` only.

`GITHUB_TOKEN` replaces the token of `gh`. Use a token with read access only
if you can: the `gh` token can also write, although Koba has no code that does.

### Use Koba without the pages

`bin/koba` shows the state of the Koba that works on this computer, and it starts, follows, stops, and answers
the run of a ticket. Make a link to it from a folder of your `PATH`, for example:

```sh
ln -s "$PWD/bin/koba" ~/.local/bin/koba
```

```sh
koba status                   # the open questions, the agents, and the repositories
koba show 'owner/name#7'      # one ticket with its steps, decisions, time, and cost
koba show 'owner/name#APP-7'  # a Linear ticket
koba show 'owner/name#7' --now  # read it from GitHub or Linear first
koba status --json            # the answer of the API, for a program
koba errors                   # what failed in the tasks, with the end of each log
koba page                     # the pages that Koba can read to you
koba page tickets --repository owner/name

koba start 'owner/name#7'     # the same as the button, or the active run
koba wait 'owner/name#7'      # until the run is done, failed, or needs a person
koba answer 'owner/name#7' 'CSV'
koba stop 'owner/name#7'      # the worktree stays
koba act                      # all other actions of the pages, with their fields
koba act queue_add 'owner/name#7' --due today
```

`KOBA_PORT` names another port than 4150. The exit status says what occurred, and `koba --help` shows the list.
For example, `koba wait` gives 6 for a run that is done, 7 for one that failed, and 8 for one that needs you.

**Some questions need the page.** When a rule of Koba refused an action, or an agent asks for a permission, only
the owner can answer on the page of the ticket. The command and the API refuse each answer to such a question,
and they do not start the ticket again after you said no.

A program can also ask the API:

| Address | Answer |
|---|---|
| `/api/status` | The version, the number of open questions, and the numbers of each repository |
| `/api/tickets` | All open tickets, or those of `?repository=owner/name` |
| `/api/tickets/owner/name/7` | One ticket with its run |
| `/api/questions` | The questions that wait for you |
| `/api/pages` | The names of the pages and their options |
| `/api/pages/home` | What this page shows. `/api/pages/errors` gives the failures of the tasks |

These addresses act. Each one needs `POST`, the type `application/json`, and a JSON object:

| Address | Fields |
|---|---|
| `/api/tickets/owner/name/7/start` | `kind`, `place`, `step`, and `message`, each one optional |
| `/api/tickets/owner/name/7/stop` | None: `{}` |
| `/api/questions/ID/answer` | `answer` |
| `/api/actions/NAME` | The fields of the action. `GET /api/actions` gives all actions with their fields |

```sh
printf 'Authorization: Bearer %s\n' "$(cat ~/.koba/api-key)" |
  curl --noproxy '*' -H @- http://127.0.0.1:4150/api/status
```

- Koba makes the key in `~/.koba/api-key` when it starts. To get a new key, remove the file and start Koba
  again.
- The API answers only this computer, and not through `tailscale serve`. Koba cannot see a raw tunnel.
- Each program of your user can read the key, also an agent. So a program can start and stop your tickets, and
  this uses your allowance of the models.

See the rules [to read](docs/specs/k29-use-koba-from-outside.md) and [to act](docs/specs/k31-act-from-outside.md).

### Use Koba from an AI application

An AI application on this computer can use Koba through MCP, at `http://127.0.0.1:4150/api/mcp`. It gets seven tools:

| Tool | What it does |
|---|---|
| `status`, `tickets`, `ticket`, `questions` | They only read, and they give the answers of the API |
| `page` | It only reads: Home, Tickets, the tasks with their runs, logs, and errors. An answer has at most 30,000 bytes, and says how to read the rest |
| `start` | It starts a ticket with the rules of `koba start`, or gives the active run |
| `act` | It does what a button does: the queue, the settings, the plans, the tasks, and more. Without a name, it gives the list |

No tool gives your yes for the work of an agent: a blocked push or release, a permission to push, a trust in a
repository, and the profiles with their budgets stay on the page.
See [the rules](docs/specs/k84-act-through-mcp.md).

For Claude Code, run this command one time. `headersHelper` reads the key from its file for each connection, so the
settings do not have the key:

```sh
claude mcp add-json --scope user koba "$(cat <<'JSON'
{
  "type": "http",
  "url": "http://127.0.0.1:4150/api/mcp",
  "headersHelper": "printf '{\"Authorization\": \"Bearer %s\"}' \"$(cat ~/.koba/api-key)\""
}
JSON
)"
```

`claude mcp get koba` says if the connection works, and `claude mcp remove --scope user koba` removes it. Another
application needs the same address and the header `Authorization: Bearer KEY`. If it can only save this header as
text, its settings then have the key. An application that only starts a program (stdio), or that connects from a
cloud, cannot use Koba.

- **Let the application ask you before it calls `start` or `act`.** A run uses your allowance of the models, and it can push,
  merge, and release. A text in a ticket can try to make a model start one. Koba marks these texts as data, but a
  model can still obey them.
- **`--scope user` gives the tools to each session of Claude Code, also to the agents of Koba.** They work without
  a question to you, so Koba refuses `start` and `act` for them. Keep `koba` in the name of the server, because Koba knows
  the tool by this name. This stops a mistake and not an attack: an agent can still run `koba start`.
- An application that can also run commands can use `koba stop` and `koba answer`.

See [the rules](docs/specs/k33-use-koba-through-mcp.md).

### Show another computer

A small Koba, the connector, sends the state of the clones, the worktrees, and the Rex server of its computer to your
Koba. It only reads, it opens no port, and it needs no database.

**Without the settings of [a server](#on-a-server), a connector from another address is not possible.** Then the Koba
that shows the page and the connector must be on the same computer. Do not make a tunnel for a connector, such as SSH
port forwarding.

1. On the computer of the connector, write `~/.koba/connector.json`. It decides what the server can see:

   ```json
   {
     "server": "http://127.0.0.1:4150",
     "folders": [{"name": "work", "path": "~/Developer/example", "skip": ["old"]}]
   }
   ```

   Each folder is a clone, or it has clones below it. `skip` is optional. Koba never writes this file.
   A folder that is itself a submodule or a worktree is not on the page. Name the folder of its clone.
2. Open "Computers" in Koba, press "Add a computer", and write a name. The code works one time, for 10 minutes.
3. In the folder of Koba on that computer, add it, and write the code when the command asks. Then start the connector:

   ```sh
   mise exec -- mix koba.connector --add
   mise exec -- mix koba.connector
   ```

- The second command works until you stop it with Ctrl+C. It connects again by itself after sleep or a lost network. It
  does not start by itself after a new login.
- The key of the computer is in `~/.koba/connector-key`, and the server has only its hash. "Remove" on the page of the
  computer ends the key and the connection at once.
- The names of folders, repositories, and branches go to the server. Code, names of files, commit messages, keys,
  absolute paths, and the addresses of remotes stay on the computer.

- The connector starts no filter of a clone. So a file of Git LFS can count as changed when only its time changed.
  `git status` in this clone corrects the number.
- "Not known" on the page says that Git gave no good answer. It does not say that nothing changed.
- The connector reads nothing of a clone or a worktree with a link in its branch data, such as `.git/refs`. The page
  then says "not known". When the link goes out of the folder, the page does not show the clone.

See [the rules](docs/specs/k34-many-computers.md).

## Check

```sh
mise run verify
mise run git-hooks:install   # run it before each push
```

## Design

Read the [delivery journeys](docs/design/journeys.md) and their [acceptance examples](docs/design/examples.md).
Run `mise run check:stories` to check references and formatting without a database.
See [writing and formatting stories](docs/design/story-tools.md) for examples.

- [K1: show the real state of each ticket](docs/specs/k1-observe.md)
- [K2: use shadcn components](docs/specs/k2-shadcn.md). Use a
  [SaladUI](https://salad-storybook.fly.dev) component before you write one.
- [K3: show each repository and the local work](docs/specs/k3-repositories.md)
- [K4: show how near a ticket is to its end](docs/specs/k4-steps.md)
- [K5: show what finished tickets left on this computer](docs/specs/k5-leftovers.md)
- [K6: show every repository, not only one](docs/specs/k6-many-repositories.md)
- [K7: one file describes the workspace](docs/specs/k7-workspace-file.md)
- [K8: read only the tickets that matter now](docs/specs/k8-active-tickets.md)
- [K9: read tickets with a token that has no board access](docs/specs/k9-token-without-boards.md)
- [K10: show the pull requests of each ticket](docs/specs/k10-pull-requests.md)
- [K11: follow work to production](docs/specs/k11-flow.md)
- [K12: see, start, and schedule tasks](docs/specs/k12-tasks.md)
- [K13: the checks and tasks of each repository](docs/specs/k13-repository-tasks.md)
- [K14: the history of each run, and warnings](docs/specs/k14-telemetry.md)
- [K15: run one step by hand](docs/specs/k15-step-by-hand.md)
- [K16: queues and dry runs](docs/specs/k16-queues.md)
- [K17: start work on a ticket](docs/specs/k17-agents.md)
- [K18: plan backlog items](docs/specs/k18-planner.md)
- [K19: instructions in the files of a repository](docs/specs/k19-instruction-files.md)
- [K20: plans and reports in a Rex session](docs/specs/k20-models-in-rex.md)
- [K21: the question of an agent](docs/specs/k21-questions.md)
- [K22: detect and correct the configuration of each repository](docs/specs/k22-repository-setup.md)
- [K23: each step as a program or a small session](docs/specs/k23-steps-to-the-end.md)
- [K24: the planner uses the spec and plan files of a repository](docs/specs/k24-planner-rules.md)
- [K25: a Plan page in the top menu](docs/specs/k25-plan-page.md)
- [K26: agent sessions from local checkpoints](docs/specs/k26-sessions.md)
- [K27: show the missing warning icons](docs/specs/k27-icon-names.md)
- [K28: ask at once when only the owner can permit a change](docs/specs/k28-ask-at-once.md)
- [K29: use Koba from an API, a command, and MCP](docs/specs/k29-use-koba-from-outside.md)
- [K30: keep the Git commands of the tests out of the real repository](docs/specs/k30-tests-outside-the-repository.md)
- [K31: start, follow, and answer a ticket from the API and the command](docs/specs/k31-act-from-outside.md)
- [K32: run the full tests in less than half of the time](docs/specs/k32-faster-tests.md)
- [K33: use Koba from an AI application through MCP](docs/specs/k33-use-koba-through-mcp.md)
- [K34: work with many computers from one Koba](docs/specs/k34-many-computers.md)
- [K35: a migration that only makes new tables loses no data](docs/specs/k35-new-tables-lose-no-data.md)
- [K36: sign in to the server with the OpenID provider of the owner](docs/specs/k36-sign-in-to-the-server.md)
- [K37: run Koba on a server with Docker Compose](docs/specs/k37-run-on-a-server.md)
- [K38: open the right tab of a step in the Rex app](docs/specs/k38-open-the-tab-of-a-step.md)
- [K39: show what the evidence says about each ticket](docs/specs/k39-correct-ticket-states.md)
- [K42: ask one time about what no test can prove, in plain words](docs/specs/k42-no-loop.md)
- [K43: end a command that waits for an input, and go on with the step](docs/specs/k43-end-a-command-that-waits.md)
- [K45: see what Jido does, with Jido Studio](docs/specs/k45-see-what-jido-does.md)
- [K44: keep the board of each project up to date](docs/specs/k44-keep-the-board-current.md)
- [K46: stay up on a busy computer](docs/specs/k46-stay-up-on-a-busy-computer.md)
- [K47: show the current cycle first, by priority and date](docs/specs/k47-current-cycle-first.md)
- [K48: keep a step across a restart](docs/specs/k48-durable-steps.md)
- [K49: keep each notification, and ask the owner in Discord](docs/specs/k49-notifications-and-discord.md)
- [K50: a model for each step, and a better one after a failure](docs/specs/k50-model-of-a-step.md)
- [K51: update the local release](docs/specs/k51-fast-restart.md)
- [K52: read all that the pages show through MCP](docs/specs/k52-read-everything-through-mcp.md)
- [K53: say why a read failed](docs/specs/k53-say-why-a-read-failed.md)
- [K54: work through a queue of tickets](docs/specs/k54-queue-of-tickets.md)
- [K55: find daily work and configuration](docs/specs/k55-navigation.md)
- [K56: check the work at risk before an update](docs/specs/k56-restart-check.md)
- [K57: compare clones across computers and roots](docs/specs/k57-rex-inventory.md)
- [K58: preview one repository](docs/specs/k58-repository-preview.md)
- [K59: recover a capacity check](docs/specs/k59-queue-recovery.md)
- [K60: start on the current cycle](docs/specs/k60-cycle-overview.md)
- [K83: check and format stories](docs/specs/k83-story-tools.md)
- [K84: do all that the pages do through MCP, the API, and the command](docs/specs/k84-act-through-mcp.md)
- [K86: put a release in the queue](docs/specs/k86-release-in-the-queue.md)
- [K90: show one true state for each ticket](docs/specs/k90-one-true-state.md)
- [K97: keep step 8 free of two known failures](docs/specs/k97-step-8-without-the-two-failures.md)
- [K100: show a timeline of releases with the tickets of each one](docs/specs/k100-release-timeline.md)
- [All specs, with their issues and releases](docs/specs/README.md)
- [The project board](docs/project-board.md)
- `lib/koba/tickets/rules.ex` holds the state rules. They do not use Jido.
- `lib/koba/tickets/ticket_agent.ex` is one durable Jido agent for each issue.

Jido is a beta, so `mix.exs` pins `3.0.0-beta.3` exactly.

## License

[MIT](LICENSE)
