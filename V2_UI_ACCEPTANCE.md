# V2 browser acceptance evidence

Environment: local dashboard with restricted shop_manager account, isolated MySQL 8.0.46 test instance, synthetic course fixtures.

1. Restored the dedicated test server after a stopped database caused a visible connection error; reloading recovered the Manager dashboard.
2. Added one Blue Ballpoint Pen to checkout and saved receipt UI-V2-001. The UI confirmed “Sale recorded. Receipt saved successfully” and showed one pen, total CU 2.00. Batch 6 changed from 5 to 4 units.
3. Recorded DAMAGED disposal UI-DAMAGE-001 for one pen in batch 6 with reason “UI acceptance test: damaged pen”. The UI confirmed “Change recorded and audited”; the batch changed from 4 to 3 units.
4. Movement history showed SALE -1 with balance 4 and DISPOSAL -1 with balance 3, both under v2_manager@localhost. The disposal audit entry recorded quantity, reference and reason.

The JPG files are genuine browser captures. These checks supplement the 11 database integration groups. Returns, concurrency and permission enforcement were exercised by the integration suite, not claimed as additional browser tests. No original user database was migrated during these tests.
