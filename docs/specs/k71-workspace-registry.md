# K71. Register workspaces

Issue [#122](https://github.com/NakamaDevs/koba/issues/122). Target release `v0.32.0`.

## Goal

Describe workspaces, their roots and policies before Koba uses them for work.
Keep one workspace working with the current configuration.

## Decisions and limits

- Give each workspace a stable ID. Bind named roots to node IDs and workspace IDs.
- Keep repository and ticket identities inside a workspace. Reject a cross-workspace lookup.
- Store account references, not credentials. Keep actions, instructions, budget, model and Rex target per workspace.
- Keep each configuration version by its content hash. A pinned assignment keeps its original version.
- Preview a local import before an explicit save. Count repeated repositories and conflicting roots.
- Repeating the same import must not add a workspace or version.
- This increment does not change the operational database, tracker credentials, dispatch, API or MCP.
  A workspace filter alone is not isolation. Do not present this registry as multi-tenant execution.
- A preview of a start gives the workspace ID, the settings version, the node, the root and the clone.
  A start with this preview holds with a reason when one of them changed. Then the person previews again.
  A repository name alone never selects a workspace or a clone. A local clone also keeps its folder identity,
  so another folder at the same path holds the start. On a Rex server, Koba compares only the paths.
- A Rex run saves the ID and the version in its scope. A headless run saves only its clone.
  A start without a preview keeps its earlier behavior.
- The page shows counts, not local paths or account values. It does not save or inspect a new folder.

## Criteria

```gherkin
Scenario: K71-AC1 Preview and import
  Given the existing local configuration
  When a person previews and imports it twice
  Then the preview shows repository and collision counts
  And the registry has one workspace and one version
  And the current configuration stays unchanged

Scenario: K71-AC2 Separate identities
  Given two workspaces on one node with the same repository and ticket number
  Then their ticket identities are different
  And one workspace cannot look up another workspace's repository
  And their policy and account references stay separate

Scenario: K71-AC3 Pin an assignment
  Given an assignment pinned to one configuration version
  When a later version changes its roots or policy
  Then the assignment keeps the earlier version
  And no active work moves

Scenario: K71-AC4 Local access
  Then a registry file is read only when its path is explicit
  And a save uses a private temporary file and an atomic replacement
  And a remote visitor cannot request the local preview
```

```gherkin
Scenario: K71-AC5 Keep the preview
  Given a preview of a start
  When nothing changed before the start
  Then the saved run has the clone of the preview
  And a Rex run has its workspace ID and settings version

Scenario: K71-AC6 Hold a changed start
  Given a preview of a start
  When the root, the clone or the settings version changed
  Then the start holds with the reason and saves no run
  And two clones with the same repository name do not swap
```

## Proof

Use synthetic workspaces, repositories, accounts and temporary files. Do not change a real tracker,
workspace or credential. Test the page through LiveView. Browser acceptance is outside this step.
