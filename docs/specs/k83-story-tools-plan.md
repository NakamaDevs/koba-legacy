# K83 plan

1. Check the examples in [the spec](k83-story-tools.md). Start with two valid stories and a broken reference.
2. Exercise `Koba.Stories.check/1` with multiple documents in `test/koba/stories_test.exs`.
   Require useful failures before implementing the parser. Try nested fences and text that a writer must not lose.
3. Exercise `Koba.Stories.CLI.run/1` in `test/koba/stories_cli_test.exs` before implementing disk access.
   Compare the bytes and permissions before and after a write. Put an invalid file last.
4. Make the same commands available through `scripts/stories.exs` and Mise. Keep the default check read only.
   Run the checks against the journey documents and an isolated copy with a broken reference.
5. Record the results and limits in `evidence/gh149/`. Add a changelog entry and run the project checks.
