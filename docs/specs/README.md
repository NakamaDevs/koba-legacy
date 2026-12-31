# Specs

Each delivered part of Koba has one spec. A later spec can change an earlier one, and the
earlier one then names it.

| Spec | What it does | Issue | Release |
|---|---|---|---|
| [K1](k1-observe.md) | Show the real state of each ticket | [#15](https://github.com/NakamaDevs/koba/issues/15) | `v0.1.0` |
| [K2](k2-shadcn.md) | Use shadcn components | [#16](https://github.com/NakamaDevs/koba/issues/16) | `v0.1.0` |
| [K3](k3-repositories.md) | Show each repository and the local work | [#1](https://github.com/NakamaDevs/koba/issues/1) | `v0.1.0` |
| [K4](k4-steps.md) | Show how near a ticket is to its end | [#2](https://github.com/NakamaDevs/koba/issues/2) | `v0.1.0` |
| [K5](k5-leftovers.md) | Show what finished tickets left on this computer | [#4](https://github.com/NakamaDevs/koba/issues/4) | `v0.2.0` |
| [K6](k6-many-repositories.md) | Show every repository | [#6](https://github.com/NakamaDevs/koba/issues/6) | `v0.3.0` |
| [K7](k7-workspace-file.md) | One file describes the workspace, and Linear tickets | [#7](https://github.com/NakamaDevs/koba/issues/7), [#10](https://github.com/NakamaDevs/koba/issues/10) | `v0.4.0` |
| [K8](k8-active-tickets.md) | Read only the tickets that matter now | [#18](https://github.com/NakamaDevs/koba/issues/18) | `v0.5.0` |
| [K9](k9-token-without-boards.md) | Read tickets with a token that has no board access | [#19](https://github.com/NakamaDevs/koba/issues/19) | `v0.5.1` |
| [K10](k10-pull-requests.md) | Show the pull requests of each ticket | [#14](https://github.com/NakamaDevs/koba/issues/14) | `v0.6.0` |
| [K11](k11-flow.md) | Follow work to production | [#13](https://github.com/NakamaDevs/koba/issues/13) | `v0.7.0` |
| [K12](k12-tasks.md) | See, start, and schedule tasks | [#22](https://github.com/NakamaDevs/koba/issues/22) | `v0.8.0` |
| [K13](k13-repository-tasks.md) | The checks and tasks of each repository | [#24](https://github.com/NakamaDevs/koba/issues/24) | `v0.9.0` |
| [K14](k14-telemetry.md) | The history of each run, and warnings | [#25](https://github.com/NakamaDevs/koba/issues/25) | `v0.10.0` |
| [K15](k15-step-by-hand.md) | Run one step by hand, and publish a report | [#26](https://github.com/NakamaDevs/koba/issues/26) | `v0.11.0` |
| [K16](k16-queues.md) | Queues for the work of a review, and dry runs | [#27](https://github.com/NakamaDevs/koba/issues/27) | `v0.12.0` |
| [K17](k17-agents.md) | Start work on a ticket, follow it, and change the steps | [#11](https://github.com/NakamaDevs/koba/issues/11) | `v0.13.0` |
| [K18](k18-planner.md) | Plan backlog items from a prompt | [#28](https://github.com/NakamaDevs/koba/issues/28) | `v0.14.0` |
| [K19](k19-instruction-files.md) | Instructions in the files of a repository | [#29](https://github.com/NakamaDevs/koba/issues/29) | `v0.15.1` |
| [K20](k20-models-in-rex.md) | Plans and reports in a Rex session | [#31](https://github.com/NakamaDevs/koba/issues/31) | `v0.16.0` |
| [K21](k21-questions.md) | The question of an agent as a clear decision | [#32](https://github.com/NakamaDevs/koba/issues/32) | `v0.17.0` |
| [K22](k22-repository-setup.md) | Detect and correct the configuration of each repository | [#8](https://github.com/NakamaDevs/koba/issues/8) | `v0.18.0` |
| [K23](k23-steps-to-the-end.md) | Each step as a program or a small session, to the end | [#33](https://github.com/NakamaDevs/koba/issues/33) | `v0.22.0`, corrected in `v0.23.2` ([#60](https://github.com/NakamaDevs/koba/issues/60)) |
| [K24](k24-planner-rules.md) | The planner uses the spec and plan files of a repository | [#30](https://github.com/NakamaDevs/koba/issues/30) | `v0.19.0` |
| [K25](k25-plan-page.md) | A Plan page in the top menu | [#36](https://github.com/NakamaDevs/koba/issues/36) | `v0.20.0` |
| [K26](k26-sessions.md) | Agent sessions from local Entire checkpoints | [#37](https://github.com/NakamaDevs/koba/issues/37) | `v0.21.0` |
| [K27](k27-icon-names.md) | Show the missing warning icons | [#42](https://github.com/NakamaDevs/koba/issues/42) | `v0.22.0` |
| [K28](k28-ask-at-once.md) | Ask at once when only the owner can permit a change | [#44](https://github.com/NakamaDevs/koba/issues/44) | `v0.22.1` |
| [K29](k29-use-koba-from-outside.md) | Use Koba from an API, a command, and MCP | [#43](https://github.com/NakamaDevs/koba/issues/43) | part 1: `v0.23.0` |
| [K30](k30-tests-outside-the-repository.md) | Keep the Git commands of the tests out of the real repository | [#59](https://github.com/NakamaDevs/koba/issues/59) | `v0.23.1` |
| [K31](k31-act-from-outside.md) | Start, follow, and answer a ticket from the API and the command | [#62](https://github.com/NakamaDevs/koba/issues/62) | `v0.24.0` |
| [K32](k32-faster-tests.md) | Run the full tests in less than half of the time | [#61](https://github.com/NakamaDevs/koba/issues/61) | `v0.25.1` |
| [K33](k33-use-koba-through-mcp.md) | Use Koba from an AI application through MCP | [#63](https://github.com/NakamaDevs/koba/issues/63) | `v0.25.0` |
| [K34](k34-many-computers.md) | Work with many computers from one Koba | [#56](https://github.com/NakamaDevs/koba/issues/56) | part 1: `v0.26.0` |
| [K35](k35-new-tables-lose-no-data.md) | A migration that only makes new tables loses no data | [#67](https://github.com/NakamaDevs/koba/issues/67) | `v0.26.1` |
| [K36](k36-sign-in-to-the-server.md) | Sign in to the server with the OpenID provider of the owner | [#74](https://github.com/NakamaDevs/koba/issues/74) | `v0.27.0` |
| [K37](k37-run-on-a-server.md) | Run Koba on a server with Docker Compose | [#58](https://github.com/NakamaDevs/koba/issues/58) | part 1: `v0.28.0` |
| [K38](k38-open-the-tab-of-a-step.md) | Open the right tab of a step in the Rex app | [#76](https://github.com/NakamaDevs/koba/issues/76) | `v0.27.1` |
| [K39](k39-correct-ticket-states.md) | Show what the evidence says about each ticket | none | `v0.29.0` |
| [K42](k42-no-loop.md) | Ask one time about what no test can prove, in plain words | [#97](https://github.com/NakamaDevs/koba/issues/97) | `v0.28.1` |
| [K43](k43-end-a-command-that-waits.md) | End a command that waits for an input, and go on with the step | [#96](https://github.com/NakamaDevs/koba/issues/96) | `v0.29.0` |
| [K45](k45-see-what-jido-does.md) | See what Jido does, with Jido Studio | [#99](https://github.com/NakamaDevs/koba/issues/99) | in work: `v0.32.0` |
| [K44](k44-keep-the-board-current.md) | Keep the board of each project up to date, with a preview that the owner accepts | [#98](https://github.com/NakamaDevs/koba/issues/98) | not released |
| [K46](k46-stay-up-on-a-busy-computer.md) | Stay up on a busy computer | [#78](https://github.com/NakamaDevs/koba/issues/78), [#105](https://github.com/NakamaDevs/koba/issues/105) | part 1: `v0.29.0`, part 2: `v0.30.0` |
| [K47](k47-current-cycle-first.md) | Show the current cycle first, by priority and date | [#92](https://github.com/NakamaDevs/koba/issues/92) | part 1: `v0.29.0`, part 2: `v0.30.0` |
| [K48](k48-durable-steps.md) | A step goes on when Koba stops | [#100](https://github.com/NakamaDevs/koba/issues/100) | `v0.31.0` |
| [K49](k49-notifications-and-discord.md) | Keep each notification, and ask the owner in Discord | [#86](https://github.com/NakamaDevs/koba/issues/86), [#104](https://github.com/NakamaDevs/koba/issues/104) | `v0.31.0` |
| [K50](k50-model-of-a-step.md) | A model for each step, and a better one after a failure | [#103](https://github.com/NakamaDevs/koba/issues/103) | `v0.30.0` |
| [K51](k51-fast-restart.md) | Run Koba as a built release, with a fast restart | [#71](https://github.com/NakamaDevs/koba/issues/71) | `v0.31.0` |
| [K52](k52-read-everything-through-mcp.md) | Read all that the pages show through MCP, the API, and the command | [#109](https://github.com/NakamaDevs/koba/issues/109) | `v0.31.0` |
| [K53](k53-say-why-a-read-failed.md) | Say why a read failed | [#107](https://github.com/NakamaDevs/koba/issues/107) | part 1: `v0.29.0`, the rest: `v0.30.0` |
| [K54](k54-queue-of-tickets.md) | Work through a queue of tickets | [#53](https://github.com/NakamaDevs/koba/issues/53) | `v0.31.0` |
| [K55](k55-navigation.md) | Find daily work and configuration | [#120](https://github.com/NakamaDevs/koba/issues/120) | `v0.32.0` |
| [K56](k56-restart-check.md) | Check the work at risk before an update | [#124](https://github.com/NakamaDevs/koba/issues/124) | `v0.32.0` |
| [K57](k57-rex-inventory.md) | Compare clones across computers and roots | [#121](https://github.com/NakamaDevs/koba/issues/121) | `v0.32.0` |
| [K58](k58-repository-preview.md) | Preview one repository | [#123](https://github.com/NakamaDevs/koba/issues/123) | `v0.32.0` |
| [K59](k59-queue-recovery.md) | Recover a capacity check | [#133](https://github.com/NakamaDevs/koba/issues/133) | `v0.32.0` |
| [K60](k60-cycle-overview.md) | Start on the current cycle | [#128](https://github.com/NakamaDevs/koba/issues/128) | `v0.32.0` |
| [K83](k83-story-tools.md) | Check and format stories in Markdown | [#149](https://github.com/NakamaDevs/koba/issues/149) | `v0.32.0` |
| [K84](k84-act-through-mcp.md) | Do all that the pages do through MCP, the API, and the command | [#53](https://github.com/NakamaDevs/koba/issues/53) | `v0.32.0` |
| [K86](k86-release-in-the-queue.md) | Put a release in the queue, and update the local version | [#158](https://github.com/NakamaDevs/koba/issues/158) | Not decided |
| [K90](k90-one-true-state.md) | Show one true state for each ticket | [#112](https://github.com/NakamaDevs/koba/issues/112), [#39](https://github.com/NakamaDevs/koba/issues/39) | Not decided |
| [K97](k97-step-8-without-the-two-failures.md) | Keep step 8 free of two known failures | [#164](https://github.com/NakamaDevs/koba/issues/164) | `v0.32.5` |
| [K100](k100-release-timeline.md) | Show a timeline of releases with the tickets of each one | [#151](https://github.com/NakamaDevs/koba/issues/151), [#185](https://github.com/NakamaDevs/koba/issues/185) | `v0.32.4`, in work |
| [K102](k102-mado-a2ui.md) | Speak A2UI, so the client Mado can be the whole interface | None yet | Not decided |

## Not written yet

These issues have the status `Needs spec` on the [board](../project-board.md). Work on [#119](https://github.com/NakamaDevs/koba/issues/119) reserves K55 through K82.
The next free number is K87. Other branches have K40, K41, K44, K45, K48 and K85.

| Issue | What the spec must decide |
|---|---|
| [#5](https://github.com/NakamaDevs/koba/issues/5) | How the owner confirms each removal, and what Koba lists before it |
| [#9](https://github.com/NakamaDevs/koba/issues/9) | Where a saved group of repositories is kept |
| [#12](https://github.com/NakamaDevs/koba/issues/12) | Which events start a triage, and with which read access |

## Write a spec

1. Give it the next number, and add it to the table above and to the README.
2. Write the issue, the release, the goal, the decisions, the limits, and the criteria in
   Gherkin. Give each criterion an identifier, such as `K13-AC1`.
3. Put the identifier in the name of the test. When only a browser can prove a criterion,
   say so in "Proof", and put the result in `evidence/`.
