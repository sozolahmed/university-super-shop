# University Super Shop

A MySQL inventory and sales management database for a university super shop, submitted for the Database Fundamentals & Systems course.

## Project scope

- Supplier invoices and batch-level stock receiving
- Products, categories, lot codes and expiry dates
- First-expiring, first-out allocation of eligible stock
- Sales and receipt lines with historical prices
- Returns with restock or discard dispositions
- Views for sellable stock, low stock, expiring batches, daily sales and product sales
- InnoDB transactions, foreign keys and validation checks
- A repeatable index comparison using `EXPLAIN ANALYZE`

This is a database course project using synthetic demonstration data. MySQL Workbench or the MySQL client provides the interface; a separate checkout application is not included.

## Repository contents

| Path | Contents |
| --- | --- |
| [`university_super_shop.sql`](university_super_shop.sql) | Schema, eight tables, five views, three procedures and synthetic seed data |
| [`demo.sql`](demo.sql) | Sale and return demonstration |
| [`performance.sql`](performance.sql) | Repeatable query-plan comparison |
| [`University_Super_Shop_Report_With_Screenshots.docx`](University_Super_Shop_Report_With_Screenshots.docx) | Editable course report with Workbench screenshots |
| [`University_Super_Shop_Report_With_Screenshots.pdf`](University_Super_Shop_Report_With_Screenshots.pdf) | Print-ready course report |
| [`Super_Shop_ERD.png`](Super_Shop_ERD.png) | Entity relationship diagram |
| `report_image*.png` | Original images extracted from the supplied report |
| [`MySQL_Verification_Results.txt`](MySQL_Verification_Results.txt) | Recorded MySQL 8.0.46 performance results |

## Database design

The eight tables are `categories`, `suppliers`, `products`, `purchases`, `stock_batches`, `sales`, `sale_lines` and `sale_returns`.

![University Super Shop entity relationship diagram](Super_Shop_ERD.png)

The procedures are `receive_batch`, `record_sale` and `record_return`. They manage their own transaction boundaries and should be called at the top level. All store connections should use a consistent session time zone.

## Run in MySQL Workbench

Requires MySQL **8.0.18 or newer** and permission to create a database, tables, views and routines.

1. Connect to a MySQL server and use a fresh `university_super_shop` schema. The import is intended to run once; do not run it over an existing project database.
2. Open `university_super_shop.sql` and execute the complete file, including `DELIMITER` statements and seed calls.
3. Open `demo.sql` and run it once. This modifies the synthetic demonstration records.
4. Open `performance.sql` and execute it in a single connection to compare the two access paths.

The scripts do not create database accounts and do not require publishing a database password.

## Demonstration and recorded results

The supplied demonstration sells seven milk units from two eligible lots and one pen on receipt `DEMO-001`. It then records one restock return and one discard return. The expected net activity changes from 44.00 to 32.00.

The supplied performance evidence compares a table scan with a composite product-and-expiry index on 100,000 synthetic batches. Both queries returned six rows. The report records median final iterator times of 36.1 ms and 0.0583 ms across five paired repetitions. These are previously recorded measurements; timings vary by machine and run. Uploading this repository does not rerun the database experiment.

## Course report

Download the DOCX to view **University Super Shop Inventory and Sales Management System**, including the full report and screenshots.

- **Group leader:** ISLAM MD THOHIDUL
- **Member:** CHOWDHURY MD ZARIF HASAN
- **Major:** CST
- **University:** Nanjing University of Information Science and Technology

Both student IDs are included on the report cover. The submission date remains blank for completion before submission.

The report cover includes the repository link: https://github.com/sozolahmed/university-super-shop. The PDF is suitable for printing or electronic submission.
