-- MySQL 8.0.18+ | run the full script once in a new schema.
CREATE DATABASE IF NOT EXISTS university_super_shop
    CHARACTER SET utf8mb4 COLLATE utf8mb4_0900_ai_ci;
USE university_super_shop;

CREATE TABLE categories (
    category_id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    category_name VARCHAR(80) NOT NULL UNIQUE
) ENGINE=InnoDB;

CREATE TABLE suppliers (
    supplier_id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    supplier_name VARCHAR(120) NOT NULL,
    email VARCHAR(150) NOT NULL UNIQUE
) ENGINE=InnoDB;

CREATE TABLE products (
    product_id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    category_id INT UNSIGNED NOT NULL,
    barcode VARCHAR(32) NOT NULL UNIQUE,
    product_name VARCHAR(120) NOT NULL,
    sale_price DECIMAL(10,2) NOT NULL CHECK (sale_price > 0),
    reorder_level INT UNSIGNED NOT NULL DEFAULT 5,
    FOREIGN KEY (category_id) REFERENCES categories(category_id)
) ENGINE=InnoDB;

CREATE TABLE purchases (
    purchase_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    supplier_id INT UNSIGNED NOT NULL,
    invoice_no VARCHAR(50) NOT NULL,
    received_on DATE NOT NULL,
    UNIQUE (supplier_id, invoice_no),
    FOREIGN KEY (supplier_id) REFERENCES suppliers(supplier_id)
) ENGINE=InnoDB;

CREATE TABLE stock_batches (
    batch_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    purchase_id BIGINT UNSIGNED NOT NULL,
    product_id INT UNSIGNED NOT NULL,
    lot_code VARCHAR(40) NOT NULL,
    expiry_date DATE NULL,
    unit_cost DECIMAL(10,2) NOT NULL CHECK (unit_cost >= 0),
    qty_received INT UNSIGNED NOT NULL CHECK (qty_received > 0),
    qty_available INT UNSIGNED NOT NULL,
    CHECK (qty_available <= qty_received),
    UNIQUE (purchase_id, product_id, lot_code),
    KEY ix_batch_product_expiry (product_id, expiry_date),
    FOREIGN KEY (purchase_id) REFERENCES purchases(purchase_id),
    FOREIGN KEY (product_id) REFERENCES products(product_id)
) ENGINE=InnoDB;

CREATE TABLE sales (
    sale_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    receipt_no VARCHAR(50) NOT NULL UNIQUE,
    sold_at DATETIME NOT NULL,
    KEY ix_sales_sold_at (sold_at)
) ENGINE=InnoDB;

CREATE TABLE sale_lines (
    sale_line_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    sale_id BIGINT UNSIGNED NOT NULL,
    batch_id BIGINT UNSIGNED NOT NULL,
    quantity INT UNSIGNED NOT NULL CHECK (quantity > 0),
    unit_price DECIMAL(10,2) NOT NULL CHECK (unit_price > 0),
    UNIQUE (sale_id, batch_id),
    FOREIGN KEY (sale_id) REFERENCES sales(sale_id),
    FOREIGN KEY (batch_id) REFERENCES stock_batches(batch_id)
) ENGINE=InnoDB;

CREATE TABLE sale_returns (
    return_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    return_ref VARCHAR(50) NOT NULL UNIQUE,
    sale_line_id BIGINT UNSIGNED NOT NULL,
    quantity INT UNSIGNED NOT NULL CHECK (quantity > 0),
    returned_at DATETIME NOT NULL,
    disposition ENUM('RESTOCK','DISCARD') NOT NULL,
    reason VARCHAR(200) NOT NULL,
    KEY ix_returns_returned_at (returned_at),
    FOREIGN KEY (sale_line_id) REFERENCES sale_lines(sale_line_id)
) ENGINE=InnoDB;

-- Apply the same store timezone in every client connection.
CREATE VIEW v_stock_levels AS
SELECT p.product_id, p.barcode, p.product_name, p.reorder_level,
       COALESCE(SUM(b.qty_available), 0) AS sellable_units
FROM products AS p
LEFT JOIN stock_batches AS b
  ON b.product_id = p.product_id AND (b.expiry_date IS NULL OR b.expiry_date >= CURRENT_DATE())
GROUP BY p.product_id, p.barcode, p.product_name, p.reorder_level;

CREATE VIEW v_low_stock AS
SELECT product_id, barcode, product_name, reorder_level, sellable_units
FROM v_stock_levels WHERE sellable_units <= reorder_level;

CREATE VIEW v_expiring_batches AS
SELECT b.batch_id, b.product_id, p.product_name, b.lot_code, b.expiry_date, b.qty_available
FROM stock_batches AS b JOIN products AS p USING (product_id)
WHERE b.expiry_date BETWEEN CURRENT_DATE() AND CURRENT_DATE() + INTERVAL 7 DAY
  AND b.qty_available > 0;

CREATE VIEW v_daily_sales AS
SELECT activity_day, SUM(gross_sales) AS gross_sales, SUM(refunds) AS refunds,
       SUM(gross_sales) - SUM(refunds) AS net_activity
FROM (
    SELECT DATE(s.sold_at) AS activity_day, l.quantity * l.unit_price AS gross_sales, 0 AS refunds
    FROM sales AS s JOIN sale_lines AS l USING (sale_id)
    UNION ALL
    SELECT DATE(r.returned_at), 0, r.quantity * l.unit_price
    FROM sale_returns AS r JOIN sale_lines AS l USING (sale_line_id)
) AS activity
GROUP BY activity_day;

CREATE VIEW v_product_sales AS
SELECT p.product_id, p.product_name, SUM(l.quantity) AS gross_units,
       SUM(l.quantity - COALESCE(r.refunded_quantity, 0)) AS net_units
FROM sale_lines AS l
JOIN stock_batches AS b USING (batch_id)
JOIN products AS p USING (product_id)
LEFT JOIN (
    SELECT sale_line_id, SUM(quantity) AS refunded_quantity
    FROM sale_returns GROUP BY sale_line_id
) AS r USING (sale_line_id)
GROUP BY p.product_id, p.product_name;

DELIMITER $$
CREATE PROCEDURE receive_batch(
    IN p_purchase_id BIGINT UNSIGNED, IN p_product_id INT UNSIGNED,
    IN p_lot VARCHAR(40), IN p_expiry DATE, IN p_cost DECIMAL(10,2), IN p_quantity INT
)
BEGIN
    DECLARE v_product INT UNSIGNED DEFAULT NULL;
    DECLARE v_received DATE DEFAULT NULL;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_lot IS NULL OR TRIM(p_lot) = '' OR p_quantity IS NULL OR p_quantity <= 0
       OR p_cost IS NULL OR p_cost < 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid lot, cost or quantity';
    END IF;
    START TRANSACTION;
    SELECT product_id INTO v_product
    FROM products WHERE product_id = p_product_id FOR UPDATE;
    SELECT received_on INTO v_received
    FROM purchases WHERE purchase_id = p_purchase_id FOR SHARE;
    IF v_product IS NULL OR v_received IS NULL OR (p_expiry IS NOT NULL AND p_expiry < v_received) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid product, purchase or expiry date';
    END IF;
    INSERT INTO stock_batches (purchase_id, product_id, lot_code, expiry_date, unit_cost,
                               qty_received, qty_available)
    VALUES (p_purchase_id, p_product_id, TRIM(p_lot), p_expiry, p_cost, p_quantity, p_quantity);
    COMMIT;
END$$

CREATE PROCEDURE record_sale(
    IN p_receipt VARCHAR(50), IN p_cart JSON, OUT p_sale_id BIGINT UNSIGNED
)
BEGIN
    DECLARE v_complete BOOLEAN DEFAULT FALSE;
    DECLARE v_invalid BOOLEAN;
    DECLARE v_product_id INT UNSIGNED;
    DECLARE v_remaining BIGINT UNSIGNED;
    DECLARE v_price DECIMAL(10,2);
    DECLARE v_batch_id BIGINT UNSIGNED;
    DECLARE v_available INT UNSIGNED;
    DECLARE v_take INT UNSIGNED;
    DECLARE v_sold_at DATETIME;
    DECLARE cart_cursor CURSOR FOR
        SELECT c.product_id, SUM(c.quantity)
        FROM JSON_TABLE(p_cart, '$[*]' COLUMNS (
            product_id BIGINT PATH '$.product_id' ERROR ON EMPTY ERROR ON ERROR,
            quantity BIGINT PATH '$.quantity' ERROR ON EMPTY ERROR ON ERROR
        )) AS c
        GROUP BY c.product_id ORDER BY c.product_id;
    DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_complete = TRUE;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    SET p_sale_id = NULL;
    IF p_receipt IS NULL OR TRIM(p_receipt) = '' OR p_cart IS NULL
       OR JSON_TYPE(p_cart) <> 'ARRAY' OR JSON_LENGTH(p_cart) = 0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'A receipt and nonempty cart are required';
    END IF;
    SELECT EXISTS (
        SELECT 1 FROM JSON_TABLE(p_cart, '$[*]' COLUMNS (item JSON PATH '$')) AS c
        WHERE COALESCE(JSON_TYPE(JSON_EXTRACT(c.item, '$.product_id')), '') NOT IN ('INTEGER','UNSIGNED INTEGER')
           OR COALESCE(JSON_TYPE(JSON_EXTRACT(c.item, '$.quantity')), '') NOT IN ('INTEGER','UNSIGNED INTEGER')
           OR CAST(JSON_UNQUOTE(JSON_EXTRACT(c.item, '$.product_id')) AS DECIMAL(65,0)) NOT BETWEEN 1 AND 4294967295
           OR CAST(JSON_UNQUOTE(JSON_EXTRACT(c.item, '$.quantity')) AS DECIMAL(65,0)) NOT BETWEEN 1 AND 4294967295
    ) INTO v_invalid;
    IF v_invalid THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Cart products and quantities must be positive integers';
    END IF;

    SET v_sold_at = CURRENT_TIMESTAMP();
    START TRANSACTION;
    INSERT INTO sales (receipt_no, sold_at) VALUES (TRIM(p_receipt), v_sold_at);
    SET p_sale_id = LAST_INSERT_ID();
    OPEN cart_cursor;
    cart_loop: LOOP
        FETCH cart_cursor INTO v_product_id, v_remaining;
        IF v_complete THEN LEAVE cart_loop; END IF;

        SET v_price = NULL;
        SELECT sale_price INTO v_price FROM products WHERE product_id = v_product_id FOR UPDATE;
        IF v_price IS NULL THEN
            SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Product does not exist';
        END IF;

        WHILE v_remaining > 0 DO
            SET v_batch_id = NULL;
            SELECT batch_id, qty_available INTO v_batch_id, v_available
            FROM stock_batches
            WHERE product_id = v_product_id AND qty_available > 0
              AND (expiry_date IS NULL OR expiry_date >= DATE(v_sold_at))
            ORDER BY expiry_date IS NULL, expiry_date, batch_id
            LIMIT 1 FOR UPDATE;
            IF v_batch_id IS NULL THEN
                SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Insufficient sellable stock for cart';
            END IF;
            SET v_take = LEAST(v_remaining, v_available);
            UPDATE stock_batches SET qty_available = qty_available - v_take
            WHERE batch_id = v_batch_id;
            INSERT INTO sale_lines (sale_id, batch_id, quantity, unit_price)
            VALUES (p_sale_id, v_batch_id, v_take, v_price);
            SET v_remaining = v_remaining - v_take;
        END WHILE;
    END LOOP;
    CLOSE cart_cursor;
    COMMIT;
END$$

CREATE PROCEDURE record_return(
    IN p_reference VARCHAR(50), IN p_sale_line_id BIGINT UNSIGNED, IN p_quantity INT,
    IN p_disposition VARCHAR(12), IN p_reason VARCHAR(200)
)
BEGIN
    DECLARE v_product_id INT UNSIGNED;
    DECLARE v_locked_product INT UNSIGNED;
    DECLARE v_batch_id BIGINT UNSIGNED;
    DECLARE v_sold INT UNSIGNED;
    DECLARE v_refunded BIGINT UNSIGNED;
    DECLARE v_expiry DATE;
    DECLARE v_returned_at DATETIME;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION
    BEGIN
        ROLLBACK;
        RESIGNAL;
    END;

    IF p_reference IS NULL OR TRIM(p_reference) = '' OR p_quantity IS NULL OR p_quantity <= 0
       OR p_disposition IS NULL OR BINARY p_disposition NOT IN ('RESTOCK','DISCARD')
       OR p_reason IS NULL OR TRIM(p_reason) = '' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Invalid return details';
    END IF;

    START TRANSACTION;
    SELECT b.product_id INTO v_product_id
    FROM sale_lines AS l JOIN stock_batches AS b USING (batch_id)
    WHERE l.sale_line_id = p_sale_line_id;
    IF v_product_id IS NULL THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Original sale line does not exist';
    END IF;

    SELECT product_id INTO v_locked_product FROM products
    WHERE product_id = v_product_id FOR UPDATE;
    SELECT l.quantity, l.batch_id, b.expiry_date INTO v_sold, v_batch_id, v_expiry
    FROM sale_lines AS l JOIN stock_batches AS b USING (batch_id)
    WHERE l.sale_line_id = p_sale_line_id FOR UPDATE;
    SELECT COALESCE(SUM(quantity), 0) INTO v_refunded
    FROM sale_returns WHERE sale_line_id = p_sale_line_id FOR UPDATE;
    IF v_refunded + p_quantity > v_sold THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Return exceeds quantity sold on original line';
    END IF;
    SET v_returned_at = CURRENT_TIMESTAMP();
    IF p_disposition = 'RESTOCK' AND v_expiry < DATE(v_returned_at) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'Expired items cannot be restocked';
    END IF;
    INSERT INTO sale_returns (return_ref, sale_line_id, quantity, returned_at, disposition, reason)
    VALUES (TRIM(p_reference), p_sale_line_id, p_quantity, v_returned_at, p_disposition, TRIM(p_reason));
    IF p_disposition = 'RESTOCK' THEN
        UPDATE stock_batches SET qty_available = qty_available + p_quantity
        WHERE batch_id = v_batch_id;
    END IF;
    COMMIT;
END$$
DELIMITER ;

INSERT INTO categories (category_id, category_name) VALUES
    (1,'Dairy'),(2,'Snacks'),(3,'Stationery');
INSERT INTO suppliers (supplier_id, supplier_name, email) VALUES
    (1,'Campus Dairy Supplier','dairy@example.test'),
    (2,'Campus Wholesale Supplier','wholesale@example.test');
INSERT INTO products (product_id, category_id, barcode, product_name, sale_price, reorder_level) VALUES
    (1,1,'10000001','Fresh Milk 500 mL',6.00,6),
    (2,2,'10000002','Oat Biscuits 150 g',4.50,8),
    (3,3,'10000003','A5 Notebook',8.00,5),
    (4,3,'10000004','Blue Ballpoint Pen',2.00,10);
INSERT INTO purchases (purchase_id, supplier_id, invoice_no, received_on) VALUES
    (1,1,'DAIRY-001',CURRENT_DATE() - INTERVAL 12 DAY),
    (2,1,'DAIRY-002',CURRENT_DATE() - INTERVAL 2 DAY),
    (3,2,'WHOLESALE-001',CURRENT_DATE() - INTERVAL 1 DAY);

CALL receive_batch(1, 1, 'MILK-OLD', CURRENT_DATE() - INTERVAL 2 DAY, 3.40, 3);
CALL receive_batch(2, 1, 'MILK-SOON', CURRENT_DATE() + INTERVAL 2 DAY, 3.60, 5);
CALL receive_batch(2, 1, 'MILK-LATER', CURRENT_DATE() + INTERVAL 8 DAY, 3.80, 10);
CALL receive_batch(3, 2, 'BISCUITS-A', CURRENT_DATE() + INTERVAL 30 DAY, 2.00, 25);
CALL receive_batch(3, 3, 'NOTEBOOKS-A', NULL, 4.50, 20);
CALL receive_batch(3, 4, 'PENS-A', NULL, 0.80, 8);
