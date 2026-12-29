# Plan for K69

1. Write the spec and the failing tests in `test/koba/delivery/targets_test.exs`.
2. Validate the policy and the evidence of K69-AC1 through K69-AC5 in `Koba.Delivery.Targets`.
3. Keep a timeline per destination and restrict retries. Test K69-AC6 and K69-AC7.
4. Read the receipts of the selected ticket through `Targets.for_ticket/1`. Test K69-AC8.
5. Give the page the synthetic example and record the results in `evidence/gh142/NOTES.md`.
   Update the indexes and changelog, inspect the page and run `mise run verify`.
