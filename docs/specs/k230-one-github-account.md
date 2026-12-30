# K230: Use one named GitHub account

Issue: [#230](https://github.com/NakamaDevs/koba/issues/230). Release: the next one. State: in work.

## Goal

`gh` can know two accounts, and one of them is active. Koba used the active one. After `gh auth switch` in a
terminal, each read of Koba failed. Now the owner names the account of Koba, and a switch changes nothing for it.

## Decisions

1. **The setting is `KOBA_GITHUB_ACCOUNT`,** with the name of one account that `gh` knows. Without it, or when it is
   empty, Koba uses the active account as before.
2. **Koba never uses `gh auth switch`.** That command changes the account for each terminal of the owner.
3. **Each command gets the account by itself.** `gh` has no option for the account of a command. So Koba asks
   `gh auth token --user NAME`, and gives the answer to this one command as `GH_TOKEN`.
4. **A program of a step gets only the name,** in `input.json`. It asks for the token itself, immediately before it uses
   `gh`. So no token is in a file, in a log, or in an argument.
5. **A token in `GITHUB_TOKEN` wins,** as before. In a program of a step, `GH_TOKEN` also wins.
6. **A run on another computer does not get the name,** because the `gh` there can have other accounts.

## Limits

- An agent session and a program of a repository, such as its own release task, use the active account of `gh`.
- A push of a step uses the sign-in of Git for the remote, for example an SSH key, and not this account.
- The name is one for all repositories. An account for each owner needs another ticket.

## Criteria

```gherkin
Scenario: K230-AC1 Another account is active
  Given the setting names an account
  When another account is active in gh
  Then Koba reads GitHub with the named account

Scenario: K230-AC2 No setting
  Then Koba uses the active account

Scenario: K230-AC3 An account that gh does not know
  Then the error names the account, and Koba uses no other one

Scenario: K230-AC4 Git
  Then a fetch or a push of Koba with the sign-in of gh uses the named account

Scenario: K230-AC5 The programs of the steps and of a release
  Then each command of gh gets the token of the named account, and input.json has only the name

Scenario: K230-AC6 Another computer
  Then the input of a run there has no name of an account
```

## Proof

The tests have the identifiers in their names. They use a false `gh` with two accounts.
