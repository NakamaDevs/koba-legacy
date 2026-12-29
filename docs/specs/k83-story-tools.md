# K83. Check and format stories before design

Issue [#149](https://github.com/NakamaDevs/koba/issues/149). Part of [#119](https://github.com/NakamaDevs/koba/issues/119).
Target release `v0.32.0`.

## Goal

Keep the reason for a change close to its acceptance examples. Catch omissions before a developer implements the wrong behavior.
Let a writer use a plain editor without network access, credentials or a database.

## Decisions

Use a small Markdown convention. The words are the story. The title and checks connect it to other work.
Use a fenced block with the language `story`. Each block contains one story with five lines.
Use an ID such as `J01` or `US-17` and a short title. Use two spaces for the four fields.
Order the fields as in these examples. A comma after the first two clauses is optional.

````markdown
```story
Story: J01 Leave work overnight
  When I leave a long test running,
  I want to see the last confirmed result,
  so I can decide whether to intervene.
  Checks: K82-AC1, K82-AC3
```

```story
Story: US-17 Inspect a delivery
  As a release owner,
  I want to check the running version,
  so that my status report reflects what people can use.
  Checks: K82-AC3
```
````

- Resolve `Checks` against named `Scenario:` or `Scenario Outline:` entries in `gherkin` fences in the supplied files.
  An example may serve several stories. Report duplicate story IDs across files. Do not count examples in outer code fences.
- Lint the shape, required text, obvious placeholders, repeated references and missing references.
  Report the path, original line, stable rule name and repair. Keep the original order.
- Format indentation, field spacing, separators and trailing whitespace inside the story only.
  Preserve content, line endings, surrounding Markdown, other fences and Gherkin. Do not guess a missing field.
  Parse all inputs before writing. Keep the file mode. Avoid links and unrequested files.
- Use dependency-free Elixir. Supply a small interface for lint, formatting, and checking formatting.
  Include a nonzero exit for invalid input, usage errors and a pending format change in check mode.

## Limits

This is a project convention. Job Stories and User Stories have no required global file format.
The checker cannot judge the value of a goal, validate all Gherkin syntax or prove a test passes.
Do not make story entry a condition for an operator to start a task.

## Criteria

```gherkin
Scenario: K83-AC1 Read the two templates and resolve references
  Given story and scenario blocks in separate Markdown files
  When the writer checks the files offline
  Then both story types resolve to their named scenarios

Scenario: K83-AC2 Explain a mistake
  Given invalid fields, a duplicate ID and an unknown example
  When the writer checks the files
  Then each error has the source path, line, rule and a correction

Scenario: K83-AC3 Format a story twice
  Given a story with irregular indentation and unrelated Markdown
  When the writer applies the formatter twice
  Then only the intended lines change on the first pass
  And the second pass changes nothing

Scenario: K83-AC4 Protect input files
  Given a batch with a malformed story or an unsafe target
  When the writer asks to format the batch
  Then no input file changes

Scenario: K83-AC5 Keep checks read only
  Given a file that needs formatting
  When the writer runs a format check
  Then the program reports the first difference without changing any file
  And the exit status indicates failure
```
