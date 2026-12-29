# K79. Route an authorized message

Issue [#143](https://github.com/NakamaDevs/koba/issues/143). Target release `v0.32.0`.

## Goal and limits

Keep a bounded typed inbox of messages that an authorized source supplied. Deduplicate a source
message and bind it to one workspace and repository. Preview the backlog draft without creating a
tracker issue or sending a message. A later writer must check the scope and policy again.

`route_file/5` and `append/5` accept the path of the workspace registry. With a path, they read the registry under the
lock of the inbox, immediately before the check and the write. With a copy of the registry, the caller must keep it current.
The registry has its own lock, so a change at the same moment can still come after the check. The text of a message is
data: it cannot change the workspace, the repository or `executable: false`. No planner reads the backlog yet.
A reader must check the scope with `preview/5` for each entry.

## Criteria

```gherkin
Scenario: K79-AC1 A duplicate source message
  Given an authorized source and a repository in its workspace
  When the same source message is recorded twice
  Then the inbox keeps one entry and one scoped draft

Scenario: K79-AC2 A foreign or malformed message
  Then Koba refuses an unapproved source, a foreign repository and extra fields
  And no tracker or external channel changes

Scenario: K79-AC3 A workspace that changed
  Given a saved message and the path of the registry
  When the workspace changes before the message goes to the backlog
  Then Koba refuses the message as stale and changes no file

Scenario: K79-AC4 A text that looks like an instruction
  Then the title and the body stay the same text in a draft that cannot execute

Scenario: K79-AC5 An ambiguous route
  Given rules that send one source and repository to two workspaces
  Then Koba refuses the route and changes no file
```
