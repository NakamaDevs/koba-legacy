# K58. Preview one repository

Issue [#123](https://github.com/NakamaDevs/koba/issues/123). Target release `v0.32.0`. This extends [K22](k22-repository-setup.md).

## Goal and limits

The owner opens Repositories and selects a known clone or types an owner and a repository.
Show a validated entry for the current workspace. Preserve existing tracker and workflow choices.
Use only the saved inventory and configuration. Never inspect a folder from the form.
Make the entry easy to copy. Keep the rest of the configuration private.
Explain how to check it with the local setup tool.
A preview writes no file and contacts no tracker. External setup belongs to #94.
A remote owner cannot use this form to read local paths.

## Criteria

```gherkin
Scenario: K58-AC1 A new repository
  Given a valid repository in the saved inventory or a new name
  Then the owner can preview one valid entry and see the next step
  And the preview distinguishes a missing clone from an existing one

Scenario: K58-AC2 An existing repository
  Given the owner changes the case of its name
  Then the preview keeps its configuration and adds no duplicate
  And two matching clones require an explicit choice

Scenario: K58-AC3 An invalid or restricted request
  Then an invalid name or a stale choice gives a useful error
  And an invalid workspace or a restricted connection cannot reveal a preview
  And no input changes any file or starts a program
```

## Proof

Test `Koba.Setup.Preview` and `KobaWeb.RepositoriesLive`. Check the form, copy and reset in a browser.
Use only synthetic names and paths.
