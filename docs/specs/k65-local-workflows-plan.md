# Plan for K65

1. Specify the local workflow and write the failing cases in `test/koba/workflow_test.exs`.
2. Validate the graph in `Koba.Workflow.Plan` and project the next work in `Koba.Workflow.preview/1`.
   Test K65-AC1, K65-AC2 and K65-AC7.
3. Record revisions and bounded batches through `Koba.Workflow.Agent` and `Koba.Workflow.run/1`.
   Test K65-AC3 through K65-AC9, including restart and replay.
4. Exercise the example with `mix koba.workflow`. Record the results in `evidence/gh132/NOTES.md`.
5. Integrate the ticket view, update the indexes and changelog, inspect the page and run `mise run verify`.
