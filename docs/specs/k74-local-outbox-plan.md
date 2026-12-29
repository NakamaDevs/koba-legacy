# Plan for K74

1. Write the failing cases in `test/koba/outbox_test.exs`.
2. Add the local journal and the operation rules in `Koba.Outbox`. Test K74-AC1 and K74-AC2.
3. Add the test destination and recovery. Test K74-AC3 through K74-AC6.
4. Run the local pilot and save results in `evidence/gh141/NOTES.md`.
5. Update the indexes and changelog and run `mise run verify`.
