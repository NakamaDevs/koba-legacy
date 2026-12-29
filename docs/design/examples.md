# Acceptance examples for the Koba journeys

[Stories](stories.md) · [Design review #119](https://github.com/NakamaDevs/koba/issues/119)

These are design examples with synthetic data. A valid example is not a passing application test.
The K119 prefix identifies the examples for issue #119.

## J01 · See what changed

```gherkin
Scenario: K119-AC1 Show the risk to this cycle
  Given Studio has one urgent item and a lower priority item due today
  When I open Work with the default scope
  Then I see both items and why each is here
  And an item with no cycle stays available outside the current cycle
```

```gherkin
Scenario: K119-AC2 Find a ticket without losing my place
  Given I have a result open under a priority filter
  When I remove the filter or a new check moves the result
  Then the chosen result and evidence stay open in their workspace
  And Back restores the current search and list position
```

## J02 · Continue in the right repository

```gherkin
Scenario: K119-AC3 Recover the right copy
  Given Studio and Lab both contain Orbit issue 41
  When the incoming event matches the edited Studio copy and its attempt
  Then the proposed plan names its root, node, source and permissions
  And the plan cannot read or change Lab evidence
```

```gherkin
Scenario: K119-AC4 Reuse an eligible choice
  Given a repository has a saved copy and policy
  When the next ticket uses the same valid settings
  Then Koba reuses the choice and shows its origin
  And an unavailable copy cannot silently redirect the work
```

## J03 · Define the right change

```gherkin
Scenario: K119-AC5 Make success observable
  Given a draft has 300 rows and a disconnect occurs at row 180
  When Koba prepares the check for resuming the import
  Then the check requires 300 distinct rows and the original manual edits
  And changing the file format stays out of scope
```

```gherkin
Scenario: K119-AC6 Plan only applicable work
  Given the outcome changes the wording of a help page
  When Koba reads the repository rules
  Then the plan includes the required text and link checks
  And it excludes store submission with a recorded reason
```

## J04 · Work without a visit

```gherkin
Scenario: K119-AC7 Run without an operator
  Given Studio has eligible work, an existing policy and an available worker
  When no browser connects for 48 hours
  Then Koba selects, checks, repairs and delivers the change within policy
  And it records verified results without a start request, approval or renewal
```

```gherkin
Scenario: K119-AC8 Contain a revoked capability
  Given the package destination loses its permission while checks run
  When a new publication becomes eligible
  Then Koba prevents that write and retains the verified artifact
  And permitted work continues without a request to expand access
```

## J05 · Recover without wasting work

```gherkin
Scenario: K119-AC9 Keep independent results
  Given the desktop check passed and only the phone fixture changed
  When the phone check fails within its correction budget
  Then Koba records both attempts and rechecks the affected inputs
  And the desktop proof survives only with the same input identity
```

```gherkin
Scenario: K119-AC10 Respect a changed version
  Given all checks passed for revision A
  When the repair produces a new source revision B
  Then a check bound to revision A cannot certify B
  And the original evidence stays available for comparison
```

## J06 · Continue the same thread

```gherkin
Scenario: K119-AC11 Reconnect to a unique session
  Given Koba holds a reservation for a specific Rex pane
  When the coordinator restarts and the pane still belongs to that attempt
  Then Koba reconnects to that pane and retains the thread
  And another pane with the same title receives no command
```

```gherkin
Scenario: K119-AC12 Keep an uncertain action reserved
  Given a deployment has no reply and the local plan has changed
  When Koba restores the reservation after a restart
  Then Koba checks the original operation before another write
  And the uncertainty alone creates no product decision
```

## J07 · Avoid unnecessary interruptions

```gherkin
Scenario: K119-AC13 Resolve from existing evidence
  Given a ticket omits the duplicate rule and a prior test requires preserving edits
  When the first solution loses an edit
  Then Koba reproduces the failure and repairs it against the existing criterion
  And no owner decision is created
```

```gherkin
Scenario: K119-AC14 Reject an old answer in an exceptional dispute
  Given a person alone could settle an unresolved conflict and the requirement has since changed
  When an answer arrives from the older phone view
  Then no action uses the obsolete answer
  And Koba rechecks the conflict against current evidence
```

## J08 · Trust a quiet morning

```gherkin
Scenario: K119-AC15 Distinguish silence from success
  Given no decisions appear and the latest node read failed
  When I open the morning brief
  Then I see the last successful read and the affected scope
  And Koba makes no claim that everything is clear
```

```gherkin
Scenario: K119-AC16 Use a stable reading position
  Given my last visit ended at event 70
  When an earlier event arrives later and gets sequence 71
  Then the next brief includes the newly recorded event with its original time
  And a background refresh cannot mark it read
```

## J09 · Inspect evidence in context

```gherkin
Scenario: K119-AC17 Follow a check from failure to recovery
  Given two attempts have recordings on different inputs
  When I open the passing attempt and compare the previous one
  Then each attempt shows its input, time, result and available media
  And an unavailable recording remains marked as missing
```

```gherkin
Scenario: K119-AC18 Protect a private result
  Given a device has lost access to the workspace
  When it opens a saved link to an attempt or recording
  Then the application denies access before returning any metadata
  And the same restriction applies to a live connection
```

## J10 · Know what shipped

```gherkin
Scenario: K119-AC19 Separate package, server and store
  Given a clean package install passed, the server is unknown and a required store is reviewing
  When I check the release
  Then only the package shows verified acceptance
  And the outcome stays open even if the tracker closed it
```

```gherkin
Scenario: K119-AC20 Honor a newer rollback
  Given the server rolled back from B to A after deploying B
  When the original deployment receipt for B arrives late
  Then the current server version stays A
  And the receipt remains evidence of the earlier operation
```

## J11 · Keep useful work moving

```gherkin
Scenario: K119-AC21 Respect separate budgets
  Given Studio has no remaining provider budget and Lab has a local check
  When the scheduler evaluates both requests
  Then the account hold affects only the matching work
  And Koba checks again on reset without crossing accounts
```

```gherkin
Scenario: K119-AC22 Recover an offline update
  Given the tracker recorded a write before losing its response
  When the connection returns
  Then Koba reads the original operation and records its receipt
  And the destination has one update
```

## J12 · Try alternatives and recover space

```gherkin
Scenario: K119-AC23 Compare equivalent runs
  Given two candidate fixes use different data sets or machine classes
  When I inspect the comparison
  Then Koba marks the results as incomparable and explains the difference
  And it does not recommend the faster time alone
```

```gherkin
Scenario: K119-AC24 Keep the last copy
  Given a guest has the only copy of a recording or a local change
  When the host reports low disk space
  Then Koba holds new allocations and retains the guest
  And cleanup waits for verified export and proof that no worker depends on it
```

## US-13 · Detect regressions

```gherkin
Scenario: K119-AC25 Group repeated findings
  Given several comparable runs show a sustained regression
  When the same cause appears on a second sample
  Then Koba updates one linked repair with the baseline and affected version
  And a single unrelated outlier cannot reopen it
```

## US-14 · Route new work

```gherkin
Scenario: K119-AC26 Preserve the intake boundary
  Given a permitted source sends the same event twice
  When Koba resolves its workspace and project
  Then one traceable local item enters its eligible workflow
  And an ambiguous destination holds the proposal without publishing it
```

## US-15 · Use Koba to improve Koba

```gherkin
Scenario: K119-AC27 Recover after a coordinator update
  Given the old coordinator recorded a running check and a pending operation
  When the new coordinator starts with the same journal
  Then it locates the original worker and reconciles the pending operation
  And it shows the running version and the result of a user check separately
```

## Cross-checks for the complete journey

```gherkin
Scenario: K119-AC28 Skim the current result on a phone
  Given the server runs the fix and the phone release awaits store review
  When the owner visits at 390 CSS pixels
  Then the first view shows the outcome, destination, status and time
  And the owner can play the proof with one tap without opening a terminal
```

```gherkin
Scenario: K119-AC29 Prove that a reader has no effect
  Given the same events, scope, capacity and clock in two runs
  When one has a connected reader and the other has none
  Then they produce the same operations, receipts and verified outcomes
  And neither run needs a response from the owner
```

```gherkin
Scenario: K119-AC30 Repair a real verification failure
  Given the phone loses an edit and the documentation check is running
  When the agent isolates the faulty checkpoint
  Then a new regression test fails before the repair and passes afterward
  And independent documentation finishes without repeating
  And the delivery program verifies the final revision and its observed behavior
```

```gherkin
Scenario: K119-AC31 Continue after three failures
  Given three attempts have failed and a different repository has eligible work
  When Koba investigates the affected dependencies
  Then the eligible work proceeds within its available capacity
  And each failure retains a repair or a specific condition for its next check
```

```gherkin
Scenario: K119-AC32 Escalate only when a person can unlock the work
  Given incompatible product requirements remain after investigation and independent review
  And there is no permitted alternative or condition that Koba can await
  When only the product owner can choose which behavior applies
  Then Koba records one question with the attempted remedies, evidence, impact and recommendation
  And unrelated work continues even if the owner never replies
```

```gherkin
Scenario: K119-AC33 Follow a result back to its execution
  Given two workers have a pane with the same title
  When an authorized reader inspects the evidence for one attempt
  Then the result identifies the Jido thread, Rex server, session, tab, pane and microVM
  And it shows only the corresponding inputs, artifacts and exit status
```

```gherkin
Scenario: K119-AC34 Compare two isolated solutions
  Given two Rex panes run separate guests with the same base revision and fixture
  When the faster solution loses a row and the other preserves all rows and edits
  Then Koba rejects the incomplete result and verifies the chosen candidate
  And both attempt records remain available after the guests end
```
