-- MySQL 8.0.18+ | Run after the import in a single connection.
USE university_super_shop;
DROP TEMPORARY TABLE IF EXISTS benchmark_stock_batches;
CREATE TEMPORARY TABLE benchmark_stock_batches (
    batch_id BIGINT UNSIGNED PRIMARY KEY,
    product_id INT UNSIGNED NOT NULL,
    expiry_date DATE NULL,
    qty_available INT UNSIGNED NOT NULL,
    KEY ix_batch_product_expiry (product_id, expiry_date)
) ENGINE=InnoDB;

INSERT INTO benchmark_stock_batches (batch_id, product_id, expiry_date, qty_available)
WITH digits AS (
    SELECT 0 AS d UNION ALL SELECT 1 UNION ALL SELECT 2 UNION ALL SELECT 3
    UNION ALL SELECT 4 UNION ALL SELECT 5 UNION ALL SELECT 6 UNION ALL SELECT 7
    UNION ALL SELECT 8 UNION ALL SELECT 9
), ids AS (
    SELECT 1 + a.d + 10*b.d + 100*c.d + 1000*d.d + 10000*e.d AS n
    FROM digits AS a CROSS JOIN digits AS b CROSS JOIN digits AS c
    CROSS JOIN digits AS d CROSS JOIN digits AS e
)
SELECT n, 1 + MOD(n - 1, 100), DATE_ADD('2025-01-01', INTERVAL ((n - 1) DIV 100) DAY),
       CASE WHEN (n - 1) DIV 100 % 7 = 0 THEN 0 ELSE 1 + MOD(n, 37) END
FROM ids ORDER BY n;

SELECT COUNT(*) AS rows_in_fixture, COUNT(DISTINCT product_id) AS products_in_fixture
FROM benchmark_stock_batches;

SET @baseline_count = (
    SELECT COUNT(*) FROM benchmark_stock_batches IGNORE INDEX (ix_batch_product_expiry)
    WHERE product_id = 42 AND expiry_date >= '2025-06-01' AND expiry_date < '2025-06-08'
      AND qty_available > 0
);
SET @indexed_count = (
    SELECT COUNT(*) FROM benchmark_stock_batches
    WHERE product_id = 42 AND expiry_date >= '2025-06-01' AND expiry_date < '2025-06-08'
      AND qty_available > 0
);
SELECT @baseline_count AS baseline_matches, @indexed_count AS indexed_matches;

SELECT 'Baseline index excluded' AS scenario;
EXPLAIN ANALYZE
SELECT batch_id, expiry_date, qty_available
FROM benchmark_stock_batches IGNORE INDEX (ix_batch_product_expiry)
WHERE product_id = 42 AND expiry_date >= '2025-06-01' AND expiry_date < '2025-06-08'
  AND qty_available > 0
ORDER BY expiry_date;

SELECT 'Composite index allowed' AS scenario;
EXPLAIN ANALYZE
SELECT batch_id, expiry_date, qty_available
FROM benchmark_stock_batches
WHERE product_id = 42 AND expiry_date >= '2025-06-01' AND expiry_date < '2025-06-08'
  AND qty_available > 0
ORDER BY expiry_date;
DROP TEMPORARY TABLE benchmark_stock_batches;
