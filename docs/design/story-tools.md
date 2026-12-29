# Write and check a story

Koba accepts two templates in Markdown. [Job Stories](https://www.intercom.com/blog/accidentally-invented-job-stories) start with a situation.
A [User Story](https://cucumber.io/docs/terms/user-story/) starts with a role.
Koba adds a stable identifier and links to examples. This file format is a Koba convention.

## Try it

From the repository root, use the following commands.

| Command | Effect |
| --- | --- |
| `mise run lint:stories` | Check the structure, IDs and references. |
| `mise run check:stories` | Also report formatting changes. Write nothing. |
| `mise run format:stories` | Format valid story blocks in place. |

The default scope is `docs/design/*.md`. The static project check uses the read-only command.
The script uses only Elixir and OTP. It never starts Phoenix or contacts a service.
To check specific files, include both the stories and the files that define their examples.

```sh
elixir scripts/stories.exs lint docs/design/stories.md docs/design/examples.md
elixir scripts/stories.exs format --check docs/design/stories.md docs/design/examples.md
elixir scripts/stories.exs format --write docs/design/stories.md docs/design/examples.md
```

## A complete example

Copy the contents of the next block into a Markdown file. Give that file to the script.

````markdown
```story
Story: J02 Verify the result
  When I return after a release,
  I want to see the installed version,
  so I can tell what changed for customers.
  Checks: K1-AC1
```

```story
Story: US-17 Inspect the evidence
  As a maintainer,
  I want the receipt and the behavior check together,
  so that I can distinguish installation from submission.
  Checks: K1-AC1
```

```gherkin
Scenario: K1-AC1 Verify the running version
  Given a release receipt for B
  When the server reports A after a rollback
  Then the current version stays A
```
````

## Rules

- Use one top-level `story` fence per story. Write the title and four fields on five separate lines.
  Start the first clause with `When`, `As a` or `As an`. Give the goal after `I want`.
  State the benefit after `so` or `so that`. A comma after each of the first two clauses is optional.
- Start an ID with an uppercase ASCII letter. Include a digit. Use uppercase letters, digits and single internal hyphens.
  Use a unique story ID. List example IDs once per story after `Checks:`, separated by commas.
- Use `Scenario:` or `Scenario Outline:` in a `gherkin` fence. Follow the ID with a visible title.
  The same example ID can repeat with the same title. Different titles for the same ID are ambiguous.
- Use matching backtick or tilde fences with up to three leading spaces. Use the exact lowercase language.
  An outer code fence hides a nested example. HTML comments in prose and Gherkin do not supply examples.
  The scanner skips Gherkin doc strings with triple quotes or backticks. Use a longer outer fence if necessary.
- The formatter adjusts field spacing, indentation, comma spacing and trailing spaces inside stories.
  It preserves the words, line endings, examples and surrounding text. It never fills an empty clause.

A diagnostic gives the original path, line, rule and repair. For example, a missing reference looks like this.

```text
work.md:6: [missing-reference] Add a named scenario for K1-AC9 or correct the reference.
```

Exit status 0 means success. Status 1 indicates invalid content, a file problem or pending changes in check mode.
Status 2 means incorrect arguments. Use `--help` for usage.

Use ordinary files in a trusted checkout. A write rejects linked files and linked parent directories.
The command checks every input and stages replacements before changing any original. It preserves ordinary permission bits.
Each rename is atomic. A system failure during multiple renames can still leave a partial batch. Review the diff.
Do not run a second writer against the same files.

## What a pass means

A pass connects a stated reason to named examples. It does not prove that the goal is useful.
This tool checks a documented subset of Markdown. It does not parse all Gherkin or run the examples.
Use examples to challenge assumptions during [Example Mapping](https://cucumber.io/blog/bdd/example-mapping-introduction/).
Test the actual behavior separately. An operator never has to write a story to use Koba.
