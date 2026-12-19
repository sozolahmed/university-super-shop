-- University Super Shop V2. One-time additive upgrade after the base import.
-- Back up an existing database first. DDL is not transactional in MySQL.
-- Opening entries describe balances at migration time, not reconstructed history.
USE university_super_shop;

CREATE TABLE shop_migrations (
    version VARCHAR(30) PRIMARY KEY,
    installed_at TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

CREATE TABLE stock_movements (
    movement_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    batch_id BIGINT UNSIGNED NOT NULL,
    kind ENUM('OPENING','RECEIVE','CHANGE','SALE','RETURN_RESTOCK','DISPOSAL','ADJUSTMENT') NOT NULL,
    quantity_delta BIGINT NOT NULL,
    balance_before BIGINT NOT NULL,
    balance_after BIGINT NOT NULL,
    event_id BIGINT UNSIGNED NULL,
    reason VARCHAR(200) NOT NULL,
    actor VARCHAR(288) NOT NULL,
    connection_id BIGINT UNSIGNED NOT NULL,
    recorded_at TIMESTAMP(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    FOREIGN KEY (batch_id) REFERENCES stock_batches(batch_id),
    CHECK (balance_after = balance_before + quantity_delta),
    KEY ix_movement_batch (batch_id,movement_id)
) ENGINE=InnoDB;

INSERT INTO stock_movements
    (batch_id,kind,quantity_delta,balance_before,balance_after,reason,actor,connection_id)
SELECT batch_id,'OPENING',qty_available,0,qty_available,
       'Balance when V2 was installed',USER(),CONNECTION_ID() FROM stock_batches;

CREATE TABLE stock_disposals (
    disposal_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    reference VARCHAR(50) NOT NULL UNIQUE,
    batch_id BIGINT UNSIGNED NOT NULL,
    quantity INT UNSIGNED NOT NULL,
    category ENUM('EXPIRED','DAMAGED','OTHER') NOT NULL,
    reason VARCHAR(200) NOT NULL,
    unit_cost DECIMAL(10,2) NOT NULL,
    actor VARCHAR(288) NOT NULL,
    disposed_at TIMESTAMP(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    FOREIGN KEY (batch_id) REFERENCES stock_batches(batch_id),
    CHECK (quantity > 0)
) ENGINE=InnoDB;

CREATE TABLE stock_adjustments (
    adjustment_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    reference VARCHAR(50) NOT NULL UNIQUE,
    batch_id BIGINT UNSIGNED NOT NULL,
    quantity_delta BIGINT NOT NULL,
    reason VARCHAR(200) NOT NULL,
    actor VARCHAR(288) NOT NULL,
    adjusted_at TIMESTAMP(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6),
    FOREIGN KEY (batch_id) REFERENCES stock_batches(batch_id),
    CHECK (quantity_delta <> 0)
) ENGINE=InnoDB;

CREATE TABLE product_reorder_policy (
    product_id INT UNSIGNED PRIMARY KEY,
    lead_days INT UNSIGNED NOT NULL DEFAULT 7,
    review_days INT UNSIGNED NOT NULL DEFAULT 7,
    safety_units INT UNSIGNED NOT NULL DEFAULT 0,
    FOREIGN KEY (product_id) REFERENCES products(product_id),
    CHECK (lead_days BETWEEN 1 AND 90),
    CHECK (review_days BETWEEN 1 AND 90)
) ENGINE=InnoDB;
INSERT INTO product_reorder_policy (product_id) SELECT product_id FROM products;

CREATE TABLE shop_audit_log (
    audit_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
    object_type VARCHAR(30) NOT NULL,
    object_id BIGINT UNSIGNED NOT NULL,
    action VARCHAR(30) NOT NULL,
    details JSON NOT NULL,
    actor VARCHAR(288) NOT NULL,
    recorded_at TIMESTAMP(6) NOT NULL DEFAULT CURRENT_TIMESTAMP(6)
) ENGINE=InnoDB;

DELIMITER $$
CREATE TRIGGER shop_batch_immutable BEFORE UPDATE ON stock_batches FOR EACH ROW
BEGIN
    IF NEW.unit_cost <> OLD.unit_cost OR NEW.qty_received <> OLD.qty_received
       OR NEW.product_id <> OLD.product_id OR NEW.purchase_id <> OLD.purchase_id
       OR NOT (NEW.expiry_date <=> OLD.expiry_date) OR NEW.lot_code <> OLD.lot_code THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Batch provenance and cost are immutable';
    END IF;
END$$
CREATE TRIGGER shop_batch_received AFTER INSERT ON stock_batches FOR EACH ROW
BEGIN
    INSERT INTO stock_movements
       (batch_id,kind,quantity_delta,balance_before,balance_after,reason,actor,connection_id)
    VALUES (NEW.batch_id,'RECEIVE',NEW.qty_available,0,NEW.qty_available,
            'New batch received',USER(),CONNECTION_ID());
END$$
CREATE TRIGGER shop_batch_changed AFTER UPDATE ON stock_batches FOR EACH ROW
BEGIN
    IF NEW.qty_available <> OLD.qty_available THEN
        INSERT INTO stock_movements
           (batch_id,kind,quantity_delta,balance_before,balance_after,reason,actor,connection_id)
        VALUES (NEW.batch_id,'CHANGE',CAST(NEW.qty_available AS SIGNED)-CAST(OLD.qty_available AS SIGNED),
                OLD.qty_available,NEW.qty_available,'Balance changed',USER(),CONNECTION_ID());
    END IF;
END$$
CREATE TRIGGER shop_sale_movement AFTER INSERT ON sale_lines FOR EACH ROW
BEGIN
    UPDATE stock_movements SET kind='SALE',event_id=NEW.sale_line_id,
        reason=CONCAT('Sale ',NEW.sale_id)
    WHERE batch_id=NEW.batch_id AND connection_id=CONNECTION_ID() AND kind='CHANGE'
    ORDER BY movement_id DESC LIMIT 1;
END$$
CREATE TRIGGER shop_return_movement AFTER INSERT ON sale_returns FOR EACH ROW
BEGIN
    DECLARE v_batch BIGINT UNSIGNED;
    SELECT batch_id INTO v_batch FROM sale_lines WHERE sale_line_id=NEW.sale_line_id;
    IF NEW.disposition='RESTOCK' THEN
        UPDATE stock_movements SET kind='RETURN_RESTOCK',event_id=NEW.return_id,reason=NEW.reason
        WHERE batch_id=v_batch AND connection_id=CONNECTION_ID() AND kind='CHANGE'
        ORDER BY movement_id DESC LIMIT 1;
    END IF;
    INSERT INTO shop_audit_log (object_type,object_id,action,details,actor)
    VALUES ('return',NEW.return_id,NEW.disposition,
            JSON_OBJECT('reference',NEW.return_ref,'quantity',NEW.quantity,'reason',NEW.reason),USER());
END$$
CREATE TRIGGER shop_disposal_movement AFTER INSERT ON stock_disposals FOR EACH ROW
BEGIN
    UPDATE stock_movements SET kind='DISPOSAL',event_id=NEW.disposal_id,reason=NEW.reason
    WHERE batch_id=NEW.batch_id AND connection_id=CONNECTION_ID() AND kind='CHANGE'
    ORDER BY movement_id DESC LIMIT 1;
    INSERT INTO shop_audit_log (object_type,object_id,action,details,actor)
    VALUES ('disposal',NEW.disposal_id,NEW.category,
       JSON_OBJECT('reference',NEW.reference,'quantity',NEW.quantity,'reason',NEW.reason),USER());
END$$
CREATE TRIGGER shop_adjustment_movement AFTER INSERT ON stock_adjustments FOR EACH ROW
BEGIN
    UPDATE stock_movements SET kind='ADJUSTMENT',event_id=NEW.adjustment_id,reason=NEW.reason
    WHERE batch_id=NEW.batch_id AND connection_id=CONNECTION_ID() AND kind='CHANGE'
    ORDER BY movement_id DESC LIMIT 1;
    INSERT INTO shop_audit_log (object_type,object_id,action,details,actor)
    VALUES ('adjustment',NEW.adjustment_id,'CORRECTION',
       JSON_OBJECT('reference',NEW.reference,'delta',NEW.quantity_delta,'reason',NEW.reason),USER());
END$$
CREATE TRIGGER shop_product_audit AFTER UPDATE ON products FOR EACH ROW
BEGIN
    IF NEW.sale_price <> OLD.sale_price OR NEW.reorder_level <> OLD.reorder_level THEN
        INSERT INTO shop_audit_log (object_type,object_id,action,details,actor)
        VALUES ('product',NEW.product_id,'PRICE_OR_THRESHOLD',JSON_OBJECT(
            'old_price',OLD.sale_price,'new_price',NEW.sale_price,
            'old_threshold',OLD.reorder_level,'new_threshold',NEW.reorder_level),USER());
    END IF;
END$$

CREATE PROCEDURE dispose_stock(IN p_ref VARCHAR(50),IN p_batch BIGINT UNSIGNED,
    IN p_qty INT,IN p_category VARCHAR(12),IN p_reason VARCHAR(200))
BEGIN
    DECLARE v_product INT UNSIGNED DEFAULT NULL;
    DECLARE v_lock INT UNSIGNED;
    DECLARE v_available INT UNSIGNED;
    DECLARE v_expiry DATE;
    DECLARE v_cost DECIMAL(10,2);
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    IF p_ref IS NULL OR TRIM(p_ref)='' OR p_qty IS NULL OR p_qty<=0
       OR p_category IS NULL OR BINARY p_category NOT IN ('EXPIRED','DAMAGED','OTHER')
       OR p_reason IS NULL OR TRIM(p_reason)='' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Valid reference, quantity, category and reason required';
    END IF;
    START TRANSACTION;
    SELECT product_id INTO v_product FROM stock_batches WHERE batch_id=p_batch;
    IF v_product IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Batch does not exist'; END IF;
    SELECT product_id INTO v_lock FROM products WHERE product_id=v_product FOR UPDATE;
    SELECT qty_available,expiry_date,unit_cost INTO v_available,v_expiry,v_cost
        FROM stock_batches WHERE batch_id=p_batch FOR UPDATE;
    IF p_qty>v_available THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Disposal exceeds physical stock'; END IF;
    IF p_category='EXPIRED' AND (v_expiry IS NULL OR v_expiry>=CURRENT_DATE()) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Batch has not expired';
    END IF;
    UPDATE stock_batches SET qty_available=qty_available-p_qty WHERE batch_id=p_batch;
    INSERT INTO stock_disposals(reference,batch_id,quantity,category,reason,unit_cost,actor)
        VALUES(TRIM(p_ref),p_batch,p_qty,p_category,TRIM(p_reason),v_cost,USER());
    COMMIT;
END$$

CREATE PROCEDURE adjust_stock(IN p_ref VARCHAR(50),IN p_batch BIGINT UNSIGNED,
    IN p_delta BIGINT,IN p_reason VARCHAR(200))
BEGIN
    DECLARE v_product INT UNSIGNED DEFAULT NULL;
    DECLARE v_lock INT UNSIGNED;
    DECLARE v_available BIGINT;
    DECLARE v_received BIGINT;
    DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
    IF p_ref IS NULL OR TRIM(p_ref)='' OR p_delta IS NULL OR p_delta=0
       OR p_reason IS NULL OR TRIM(p_reason)='' THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Reference, nonzero delta and reason required';
    END IF;
    START TRANSACTION;
    SELECT product_id INTO v_product FROM stock_batches WHERE batch_id=p_batch;
    IF v_product IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Batch does not exist'; END IF;
    SELECT product_id INTO v_lock FROM products WHERE product_id=v_product FOR UPDATE;
    SELECT qty_available,qty_received INTO v_available,v_received
        FROM stock_batches WHERE batch_id=p_batch FOR UPDATE;
    IF v_available+p_delta<0 OR v_available+p_delta>v_received THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Correction must remain between zero and received quantity';
    END IF;
    UPDATE stock_batches SET qty_available=v_available+p_delta WHERE batch_id=p_batch;
    INSERT INTO stock_adjustments(reference,batch_id,quantity_delta,reason,actor)
        VALUES(TRIM(p_ref),p_batch,p_delta,TRIM(p_reason),USER());
    COMMIT;
END$$

CREATE PROCEDURE change_product_price(IN p_product INT UNSIGNED,IN p_price DECIMAL(10,2))
BEGIN
    IF p_price IS NULL OR p_price<=0 THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Price must be positive';
    END IF;
    UPDATE products SET sale_price=p_price WHERE product_id=p_product;
    IF ROW_COUNT()=0 AND NOT EXISTS(SELECT 1 FROM products WHERE product_id=p_product) THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='Product does not exist';
    END IF;
END$$

DROP PROCEDURE record_return$$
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
    IF p_disposition = 'RESTOCK' THEN
        UPDATE stock_batches SET qty_available = qty_available + p_quantity
        WHERE batch_id = v_batch_id;
    END IF;
    INSERT INTO sale_returns (return_ref, sale_line_id, quantity, returned_at, disposition, reason)
    VALUES (TRIM(p_reference), p_sale_line_id, p_quantity, v_returned_at, p_disposition, TRIM(p_reason));
    COMMIT;
END$$
DELIMITER ;

CREATE VIEW v_stock_reconciliation AS
SELECT b.batch_id,b.qty_available,COALESCE(SUM(m.quantity_delta),0) AS ledger_balance,
       b.qty_available-COALESCE(SUM(m.quantity_delta),0) AS difference
FROM stock_batches b LEFT JOIN stock_movements m USING(batch_id)
GROUP BY b.batch_id,b.qty_available;

CREATE VIEW v_batch_dashboard AS
SELECT b.batch_id,b.product_id,p.product_name,b.lot_code,b.expiry_date,b.qty_available,
       CASE WHEN b.expiry_date<CURRENT_DATE() THEN 'EXPIRED'
            WHEN b.expiry_date<=CURRENT_DATE()+INTERVAL 7 DAY THEN 'EXPIRING'
            ELSE 'AVAILABLE' END AS stock_status
FROM stock_batches b JOIN products p USING(product_id);

CREATE VIEW v_reorder_suggestions AS
SELECT v.*,COALESCE(q.units_30d,0) AS units_30d,
       ROUND(COALESCE(q.units_30d,0)/30.0,2) AS daily_average,
       COALESCE(r.lead_days,7) AS lead_days,COALESCE(r.review_days,7) AS review_days,
       GREATEST(v.reorder_level,
          CEILING(COALESCE(q.units_30d,0)/30.0*(COALESCE(r.lead_days,7)+COALESCE(r.review_days,7)))
          +COALESCE(r.safety_units,0)) AS target_units,
       GREATEST(0,GREATEST(v.reorder_level,
          CEILING(COALESCE(q.units_30d,0)/30.0*(COALESCE(r.lead_days,7)+COALESCE(r.review_days,7)))
          +COALESCE(r.safety_units,0))-v.sellable_units) AS suggested_order
FROM v_stock_levels v LEFT JOIN product_reorder_policy r USING(product_id)
LEFT JOIN (
    SELECT b.product_id,SUM(l.quantity) AS units_30d FROM sale_lines l
    JOIN sales s USING(sale_id) JOIN stock_batches b USING(batch_id)
    WHERE s.sold_at>=CURRENT_DATE()-INTERVAL 29 DAY AND s.sold_at<CURRENT_DATE()+INTERVAL 1 DAY
    GROUP BY b.product_id
) q USING(product_id);

CREATE VIEW v_product_gross_profit AS
SELECT p.product_id,p.product_name,COALESCE(s.revenue,0) AS gross_revenue,
       COALESCE(r.refunds,0) AS refunds,
       COALESCE(s.revenue,0)-COALESCE(r.refunds,0) AS net_revenue,
       COALESCE(s.cost,0)-COALESCE(r.restock_cost,0) AS net_cost_of_goods,
       COALESCE(s.revenue,0)-COALESCE(r.refunds,0)-COALESCE(s.cost,0)+COALESCE(r.restock_cost,0) AS gross_profit,
       COALESCE(w.writeoff,0) AS disposal_cost,
       COALESCE(s.revenue,0)-COALESCE(r.refunds,0)-COALESCE(s.cost,0)+COALESCE(r.restock_cost,0)-COALESCE(w.writeoff,0) AS margin_after_disposals
FROM products p LEFT JOIN (
    SELECT b.product_id,SUM(l.quantity*l.unit_price) AS revenue,SUM(l.quantity*b.unit_cost) AS cost
    FROM sale_lines l JOIN stock_batches b USING(batch_id) GROUP BY b.product_id
) s USING(product_id) LEFT JOIN (
    SELECT b.product_id,SUM(r.quantity*l.unit_price) AS refunds,
       SUM(CASE WHEN r.disposition='RESTOCK' THEN r.quantity*b.unit_cost ELSE 0 END) AS restock_cost
    FROM sale_returns r JOIN sale_lines l USING(sale_line_id)
    JOIN stock_batches b USING(batch_id) GROUP BY b.product_id
) r USING(product_id) LEFT JOIN (
    SELECT b.product_id,SUM(d.quantity*d.unit_cost) AS writeoff
    FROM stock_disposals d JOIN stock_batches b USING(batch_id) GROUP BY b.product_id
) w USING(product_id);

CREATE VIEW v_receipt_lines AS
SELECT s.receipt_no,s.sold_at,l.sale_id,l.sale_line_id,p.product_name,l.quantity,l.unit_price,
       l.quantity*l.unit_price AS line_total
FROM sales s JOIN sale_lines l USING(sale_id) JOIN stock_batches b USING(batch_id)
JOIN products p USING(product_id);

CREATE ROLE IF NOT EXISTS 'shop_cashier','shop_manager','shop_admin';
GRANT SELECT ON university_super_shop.products TO 'shop_cashier';
GRANT SELECT ON university_super_shop.v_stock_levels TO 'shop_cashier';
GRANT SELECT ON university_super_shop.v_receipt_lines TO 'shop_cashier';
GRANT EXECUTE ON PROCEDURE university_super_shop.record_sale TO 'shop_cashier';
GRANT EXECUTE ON PROCEDURE university_super_shop.record_return TO 'shop_cashier';
GRANT 'shop_cashier' TO 'shop_manager';
GRANT SELECT ON university_super_shop.v_batch_dashboard TO 'shop_manager';
GRANT SELECT ON university_super_shop.v_reorder_suggestions TO 'shop_manager';
GRANT SELECT ON university_super_shop.v_product_gross_profit TO 'shop_manager';
GRANT SELECT ON university_super_shop.stock_movements TO 'shop_manager';
GRANT SELECT ON university_super_shop.v_stock_reconciliation TO 'shop_manager';
GRANT SELECT ON university_super_shop.shop_audit_log TO 'shop_manager';
GRANT EXECUTE ON PROCEDURE university_super_shop.receive_batch TO 'shop_manager';
GRANT EXECUTE ON PROCEDURE university_super_shop.dispose_stock TO 'shop_manager';
GRANT EXECUTE ON PROCEDURE university_super_shop.adjust_stock TO 'shop_manager';
GRANT EXECUTE ON PROCEDURE university_super_shop.change_product_price TO 'shop_manager';
GRANT 'shop_manager' TO 'shop_admin';
-- Provision accounts separately using real private passwords, then GRANT a role
-- and SET DEFAULT ROLE. shop_admin is an application role, not a server DBA.
INSERT INTO shop_migrations(version) VALUES('2.0');
