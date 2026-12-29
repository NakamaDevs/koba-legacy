# Koba delivery

Koba coordinates software work and records evidence of the result.
These terms describe what the owner can ask for and verify.

## Language

### Scope

**Workspace** — A boundary for projects, identities, permissions, budgets and evidence. A workspace can include several roots and computers.

**Repository copy** — One checkout of a repository on one computer. Two copies can have different changes, instructions and permissions.

**Cycle** — A named period with planned results. Membership can be confirmed, excluded or unknown.

**Ticket** — A tracked request in one project. A ticket can contribute to more than one outcome.

**Outcome** — A change a person can observe and verify. One outcome can require work in several repositories.

**Criterion** — One condition a result must meet. An example shows what satisfies or violates it.

### Work

**Plan** — The checks and actions for a particular version of the outcome, with dependencies, limits and exclusions.

**Policy** — Standing rules for a workspace, repository and operation. The worker checks them again before a consequential action.

**Workflow** — A set of dependent operations that can change with the evidence. Independent operations can run together.

**Repair** — A linked attempt to reproduce and remove a cause of failure. A check must verify the correction.

**Run** — One execution of part or all of a plan. A run can survive a restart.

**Attempt** — One try at a particular action in a run. A fresh attempt preserves the previous result.

**Thread** — A sequence of related work and decisions with enough context to continue it.

**Decision** — A choice only a person can make after Koba exhausts the viable paths. A timed wait stays with Koba.

**Hold** — A reason to defer an action. The hold names what must change and who can check it.

### Evidence

**Observation** — A dated statement from one source. Its scope and age limit what it can support.

**Evidence** — A record that lets a person or a program check a claim against a specific input.

**Receipt** — Evidence that a destination recorded a particular operation. A receipt alone cannot establish current behavior.

**Destination** — A specific place where people receive a result. A test environment, a store and a package registry have separate criteria.

**Acceptance** — Evidence that the required behavior works for the specified version at the required destination.
