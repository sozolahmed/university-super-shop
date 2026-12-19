# V2 setup and verification

This is a local MySQL course application with synthetic data. The dashboard uses a restricted MySQL account configured for each running application instance. It does not provide separate browser logins. Keep it on your own computer; it binds to 127.0.0.1.

## Database installation

Requires MySQL 8.0.18 or later with InnoDB, and Python 3.10 or later. Tested on MySQL 8.0.46. A database administrator performs installation and account provisioning; the application must not use root.

1. For a fresh database, execute university_super_shop.sql once in MySQL Workbench, including DELIMITER statements. Optionally run demo.sql once for synthetic sales and returns before installing V2. Never import the base schema over an existing database.
2. For an existing project database, take a complete backup including routines and triggers, and verify a restore into a separate server before upgrading. Compare the schema with the supplied base version. Do not proceed against a different schema.
3. Execute upgrade_v2.sql once as the database administrator. It adds tables, views, roles, triggers and procedures, and replaces record_return to integrate movement classification. Existing quantities are retained and entered as OPENING ledger balances. It does not reconstruct historical movements before installation. MySQL DDL commits implicitly; a backup is required for recovery from a partial migration. Do not rerun a partially completed migration blindly.
4. Provision an operator account privately. Replace the password placeholder before executing the following, and never commit the actual password:

```sql
CREATE USER 'shop_operator'@'localhost' IDENTIFIED BY '<choose-a-private-password>';
GRANT 'shop_manager' TO 'shop_operator'@'localhost';
SET DEFAULT ROLE 'shop_manager' TO 'shop_operator'@'localhost';
```

Use shop_cashier for checkout and returns only, or shop_manager for stock operations and reporting. shop_admin currently inherits manager permissions and is an application role, not a server DBA. Account creation and grants remain a DBA responsibility.

## Start the local dashboard

Open PowerShell in the extracted project folder. Install the pinned dependency in a virtual environment, then configure your own account. The rsa extra supports the MySQL caching_sha2_password authentication method through the established dependency library.

```powershell
py -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
$env:SHOP_DB_HOST='127.0.0.1'
$env:SHOP_DB_PORT='3306'
$env:SHOP_DB_USER='shop_operator'
$env:SHOP_DB_PASSWORD=Read-Host 'Enter your private database password'
.\.venv\Scripts\python.exe app.py
```

The password is entered locally and retained only in this PowerShell process environment and its child processes. Do not include a terminal capture containing credentials in the report. Open http://127.0.0.1:8765/ in a browser. Keep the application running while using it. Stop it with Ctrl+C and close the terminal after use. Do not expose this course server to the Internet. Use a consistent MySQL session time zone for all store clients.

## Workflow

- Overview shows sellable stock, profit, reorder suggestions and expiry alerts. Expired stock is excluded from checkout availability.
- Checkout accepts a barcode or product selection and allocates eligible batches using the original sale procedure. Keep a receipt reference after a failed connection and check whether that receipt exists before retrying; duplicate references are rejected.
- Receipts and returns displays historical line prices. Use the sale line ID for a RESTOCK or DISCARD return. A discard return refunds the sale without adding units to stock.
- Stock operations records expired or damaged disposal, signed stock correction, and audited price changes. A correction is bounded by the original batch capacity. New deliveries use receive_batch in Workbench; a receiving form is not included.
- Movement history shows the latest 100 movement and audit entries. Managers can query the underlying tables for full history; pagination and export are future work.

## Reports and calculations

Net revenue equals sales less all refunds. Net cost of goods equals sold batch cost less the cost of RESTOCK returns only. Gross profit equals net revenue less net cost of goods. Disposals are a separate cost; margin after disposals subtracts that cost from gross profit. It is not net business profit because wages, rent, tax and other expenses are excluded.

Reorder target is the larger of the existing product threshold and the ceiling of 30-day gross daily sales times lead plus review days, plus safety stock. Suggested order is max(0, target minus sellable stock). Defaults are seven lead days, seven review days and zero safety units. This simple rule uses gross sales, a fixed 30-calendar-day denominator and no seasonality. A manager can request policy changes from the DBA; no policy editor is included.

Verify ledger consistency with:

```sql
SELECT * FROM university_super_shop.v_stock_reconciliation WHERE difference <> 0;
```

An empty result is expected. Keep direct table editing restricted so stock changes go through the supplied procedures.

## Evidence and tests

V2_TEST_RESULTS.json records 11 passing integration groups on a dedicated disposable MySQL 8.0.46 instance. The UI acceptance test saved receipt UI-V2-001 for one pen at CU 2.00, reducing batch 6 from five to four units, then recorded UI-DAMAGE-001 for one damaged pen, reducing four to three. The movement ledger recorded SALE and DISPOSAL with matching balances and a disposal audit entry. All V2 screenshots are genuine captures of this synthetic test instance, not a live university shop.

test_v2.py creates its own synthetic schema and temporary test accounts. Run it ONLY on a separate empty disposable MySQL server, using SHOP_TEST_PORT, SHOP_TEST_USER and SHOP_TEST_PASSWORD. It refuses an existing university_super_shop schema and never drops a database. It leaves the test schema and users for inspection. It creates a private .v2_test_account.json file for local UI testing; never publish that file. The integration suite does not test Internet deployment or load capacity. Original performance.sql timings in the report are earlier evidence, not a new V2 benchmark.

## Submission

Submit the updated DOCX or PDF electronically and print the report as requested by the teacher. The report includes https://github.com/sozolahmed/university-super-shop. Database design documents and source files are provided individually in that repository; the complete ZIP is a convenience package. No email has been sent automatically.
