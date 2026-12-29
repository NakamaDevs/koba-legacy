# K70. Select an agent profile

Issue [#130](https://github.com/NakamaDevs/koba/issues/130). Target release `v0.32.0`.
This adds a check to [K23](k23-steps-to-the-end.md) and keeps the settings of [K50](k50-model-of-a-step.md).

## Goal

Show which agent can do a step on a computer, why Koba excludes each other profile, and what it can spend.
Check the same rules before each model attempt. Keep credentials on the computer.

## Decisions

- The local owner can save a profile on Models. Use a short ID and a fixed adapter.
  Choose Claude Code, Codex, Antigravity, Cursor or optional Pi Durable.
  Use only a reference to an account. Accept `default`, `work` or `personal`.
  Store no key, command, path, prompt or token in a profile.
- Each profile has a node, permitted models, actions, a reserve in cents and a resume rule.
  The actions are a model step, a correction and inspection. Inspection never starts a program.
  The resume rule allows only the same profile and model of the open attempt, or no resume.
- The page uses the known local node, configured Rex servers and registered computers.
  A guest inventory does not prove that any agent works there. It cannot select a runner.
  An installed program does not prove access. Check the recent results of Koba on that node.
  An observed successful Claude step with the same requested model gives evidence for 24 hours.
  An account error is missing access. An old result, a different account or an unknown model gives no proof.
  The preview reads only metadata. It runs no program and reads no credentials.
- The existing runner supports Claude Code with the default account. Antigravity and Cursor can use
  a manual editor handoff. Codex and Pi Durable have no verified runner here. A handoff never starts a tool.
  A profile cannot give a program permission to push, merge, release or deploy.
- The owner must select IDs in a workspace policy before Koba uses profiles.
  A repository policy can only reduce this list and the ticket budget. A missing repository entry denies access.
  The owner can disable the policy. Without a workspace policy, K50 stays in effect.
  A policy belongs to the current workspace. Store its identifier as a digest of the absolute workspace root.
  A missing or invalid configuration cannot authorize an attempt.
- For a step, use the model from K50 when it is set. Otherwise use the first permitted model with current proof.
  If none has proof, show the first model and the reason for exclusion.
  The Repositories page links to Models with the known repository selected.
  Show local support before the owner creates a profile. Give a reason for each unavailable adapter.
  For one configured local clone, offer a first profile with the default Claude Code account.
  Show the verified model, actions, resume rule and reserve. The owner sets the ticket budget.
  Save the profile and workspace policy together. Check the clone, proof and empty settings again.
  A preview does not grant access. Use manual settings for an existing policy or several repositories.
  Check each candidate in the order of the selected IDs. Give the first eligible profile the step.
  Show the exclusions, the reserve and the remaining budget. A preview reserves nothing.
  The preview uses the last run of that ticket for the K50 retry rule.
- The task is one ticket in a repository, across all its runs. Use integer cents.
  In the transaction that starts the model attempt, lock the workspace, check policy and reserve first.
  Keep one reservation per attempt. Use the larger of the reserve and the reported cost for an open attempt.
  For an ended attempt, use its reported cost. Round up to cents. Never lose a charge when a step starts again.
  Count the cost of older attempts without a profile. An open attempt without a reserve blocks a new start.
  Recheck before a new process or resume. If the policy changed, stop the attempt with the reason.
  The reserve is an admission limit. It cannot cap an external charge during a turn.
- The server that only reads data has no profile editor or preview. It cannot save or reserve.
  The owner still has to approve actions that need a decision. A profile never replaces that decision.
- The migration adds a workspace configuration table and a reservation table.
  Rollback removes these two tables. Save the local configuration before rollback if it is necessary later.

## Criteria

```gherkin
Scenario: K70-AC1 Safe settings
  Then Koba accepts only known fields, labels and adapters
  And it rejects a key, a command, a duplicate ID or an unsupported action
  And profile data stays in its workspace

Scenario: K70-AC2 Evidence on a node
  Then a recent result can prove a supported CLI and an account error shows missing access
  And a manual editor handoff stays separate from dispatch
  And an unknown or old result cannot authorize a new attempt

Scenario: K70-AC3 Effective choice
  When the owner previews a ticket and a step
  Then Koba shows the choice and each exclusion
  And repository restrictions cannot expand workspace permission
  And the preview changes no reservation

Scenario: K70-AC4 Reservation
  When two claims compete for the same ticket budget
  Then the first reserve counts before dispatch
  And a retry cannot spend the same reserve twice
  And Koba counts charges across each run of the ticket
  And a failure before admission leaves no attempt or orphan reservation

Scenario: K70-AC5 Resume
  Then Koba rechecks the original profile, account, node, action, model and budget
  And it refuses a changed or disabled profile
  And an open attempt cannot resume under a new policy without its own reserve

Scenario: K70-AC6 Models
  Then the local owner can configure profiles and inspect the choice
  And a visitor or the read-only server cannot change it
  And a workspace without a policy keeps its model of each step
```

## Plan and proof

1. Test profile validation, node evidence and policy intersection in `Koba.ProfilesTest`.
2. Add the local configuration and reservation tables. Test concurrent claims, rollback and resume.
3. Check `Runner.insert/6`, `launch/6` and `turn/2` before a model can work.
   Keep the checks and actions of programs in K23.
4. Use SaladUI in `ModelsLive` and test the forms and the read-only page in `ModelsLiveTest`.
5. Record the commands, controlled evidence and limits under `evidence/gh130/`.
   The owner requested no browser run for this change.
6. Test the path from a known clone to a preview. Change the proof or configuration before save.
   Check that one save creates both records or neither. Test the order of models and K50 overrides.
