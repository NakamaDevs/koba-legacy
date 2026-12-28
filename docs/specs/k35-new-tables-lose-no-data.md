# K35: A migration that only makes new tables loses no data

Issue: #67. Release: `v0.26.1`. State: released. This spec makes decision 20 of
[K23](k23-steps-to-the-end.md) more exact.

## Goal

The gate does not ask the owner about lost data when a migration only makes new tables. It still asks in each
other case in which it asks today.

## Cause

The condition `data` of the gate looks for the words `drop`, `remove`, `delete`, `truncate`, and `delete_all` in
each new line of a migration. The option `on_delete: :delete_all` of a reference has one of these words. The option
removes nothing during the migration. It only says what the database does later, when a row goes away.

Five migrations of Koba only make tables and have this option. For each one, the gate asks without a reason.

## Decisions

1. **The gate ignores only the option `on_delete: :delete_all`, and only in a safe file.** The space or the new line
   between `on_delete:` and `:delete_all` can have any length. The gate takes out only this text. Then it looks for
   the same words as before, in the same lines, also in comments and in strings.
2. **A safe file is a migration that the gate can read completely, and that only makes new things.** All these points
   must be true:
   - The change adds the file. The file is not in the base.
   - The file starts with `defmodule`, and then `use Ecto.Migration`. It names no other module.
   - Outside of strings and comments, it has only words that the gate knows, atoms, names of options, numbers, and
     simple signs.
3. **The gate has a list of the words that it knows, and not a list of dangerous words.** The list is: `defmodule`,
   `use`, `def`, `defp`, `do`, `end`, `change`, `up`, `create`, `table`, `index`, `unique_index`, `constraint`,
   `add`, `timestamps`, `references`, `fragment`, `true`, `false`, and `nil`. The name of a private function without
   arguments that the same file defines is also good, because the gate reads its text too. An unknown word makes the
   file not safe. So `alter`, `execute`, `drop_if_exists`, `create_if_not_exists`, `repo`, `flush`, and a helper of
   another module need no rule of their own.
4. **One unknown word counts for the full file.** When `create table` and `alter table` are in one file, each
   `on_delete: :delete_all` in it asks, also the one in the new table. The gate does not look for the end of a block.
   A person can write each new table in its own migration, or the review can give a way back.
5. **A comment or a string cannot change the result to safe.** A comment ends at the end of its line. The gate reads
   a string only when it is on one line, without `\` and without `#{`. For each other form, such as a heredoc or a
   sigil, the file is not safe.
6. **All other rules of the condition `data` stay.** The answer `destroys: true` of the review without a way back
   asks. A push that removed data before asks again (K28). A way back in the review is still sufficient.

## Forms of the text

| Form | Result |
|---|---|
| `references` on one line, or on more lines, with or without parentheses | Passes in a safe file |
| The option in a private function of the file, outside of `create table` | Passes in a safe file |
| A comment or a string with the word `alter` or `execute` | Passes in a safe file |
| A comment or a string with `remove`, `delete`, or another word of the cause | Asks, as before |
| The option in `alter table`, with `add` or `modify` | Asks |
| `create table` and `alter table` in one file | Asks |
| `execute` with any SQL in a file that has the option | Asks |
| `drop_if_exists` in a file that has the option | Asks |
| The option in a migration that is already in the base | Asks |
| The option as `:on_delete, :delete_all`, or in a variable or a module attribute | Asks |

## Limits

- A mixed migration gives a question that is possibly not necessary. Two migrations of Koba have this form.
- The gate finds no new kind of loss. `execute` with other SQL, `drop_if_exists`, or `on_delete: :nilify_all` in a
  file without a word of the cause passes today, and it still passes. The review must see it.
- The rule is only for migrations of Ecto. For each other migration file, nothing changes.
- The change is only in `sub data` of `priv/work/gate.pl`. The proof and the text of the question stay the same.

## Criteria

"Asks" means that the gate ends with status 3, pushes nothing, and gives the condition `data` with the reason
`destroys_data`. In each scenario, the review has no way back. Only K35-AC8 has `destroys: true`.

```gherkin
Scenario: K35-AC1 Only new tables
  Given a new migration with only create table and create unique_index
  And one column has references(:computers, on_delete: :delete_all)
  When the gate checks it
  Then the condition data is true, and the push goes on

Scenario: K35-AC2 Other forms of the same option
  Given a new migration that only makes tables
  And the option is on a line of its own, or has a new line before :delete_all, or is in a private function
    without arguments, or is in references without parentheses
  And a comment has the word alter, and a string has the sign #
  When the gate checks each form
  Then the condition data is true

Scenario: K35-AC3 A table that exists
  Given a new migration with alter table, and add or modify with on_delete: :delete_all
  When the gate checks it, with the option on the same line or on another line
  Then it asks
  And it also asks when a comment or a string in this file has the words create table

Scenario: K35-AC4 A new table and a table that exists
  Given a new migration with create table and alter table
  And the option is only in the new table, or only in the table that exists
  When the gate checks each one
  Then it asks

Scenario: K35-AC5 The other words
  Given a new migration that makes a table with on_delete: :delete_all
  And it also has drop, remove, delete, truncate, or Repo.delete_all, on a line of its own or on the line of the
    option
  When the gate checks it with each word
  Then it asks
  And it also asks when the word is only in a comment

Scenario: K35-AC6 Commands that the gate does not know
  Given a new migration that makes a table with on_delete: :delete_all
  And it also has execute with SQL, drop_if_exists, create_if_not_exists, repo().query!, or a function of another
    module
  When the gate checks it with each one
  Then it asks
  And it also asks when the command is in the #{} of a string, or after a string on the same line

Scenario: K35-AC7 A file that the gate cannot be sure about
  Given the option in a migration that is already in the base, or in a file with a heredoc, a sigil, or a string
    with a \ sign, or in a file that does not start as a migration of Ecto
  When the gate checks each one
  Then it asks

Scenario: K35-AC8 The review says that data goes away
  Given a new migration that only makes tables, and a review with destroys: true
  When the gate checks it
  Then it asks

Scenario: K35-AC9 More than one migration
  Given a change with a migration that only makes tables, and a second one that asks
  When the gate checks it
  Then it asks, and the text names only the second file
```

## Proof

The tests are in `test/koba/gate_test.exs`, with the identifiers in their names. K35-AC1 and K35-AC2 fail before the
correction. The other tests pass before and after it, except K35-AC9, because the text names both files today.
A run of the gate on each migration of Koba, in an invented repository, shows which ones ask before and after. The
result goes in `evidence/`.
