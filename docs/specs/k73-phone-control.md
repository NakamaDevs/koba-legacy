# K73. Check a phone control

Issue [#129](https://github.com/NakamaDevs/koba/issues/129). Target release `v0.32.0`.

## Goal and limits

Describe a control for one workspace, node and ticket. Check the current configuration version,
node binding, role and allowed action before a later program acts. A test command has no effects.
This increment does not send input, start an agent or grant a remote session access.

## Criteria

```gherkin
Scenario: K73-AC1 A scoped control
  Given a workspace, a node and a ticket in that workspace
  When a person previews a supported action
  Then the result identifies its workspace, node, ticket and configuration version
  And it names whether the policy permits the action

Scenario: K73-AC2 A stale or foreign target
  Then another workspace, an unknown node and a stale version are refused
  And no control acts during the check

Scenario: K73-AC3 The reason on the page of a ticket
  Given a ticket with a run
  When a person opens "Rex location" on its page
  Then each action has the result of the preview for the saved version of the workspace
  And an action that is not available has its reason: the policy, the role, the permission to push,
    a changed version, or the computer
  And without workspace settings, each action is unknown
  And the disclosure has no button, link or input
```

The preview says why it denies an action: `denied_by` is `policy`, `role`, or null.
