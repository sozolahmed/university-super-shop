-- Run once after importing university_super_shop.sql. This changes demonstration data.
USE university_super_shop;

SELECT product_name, sellable_units FROM v_stock_levels ORDER BY product_id;
SELECT product_name, lot_code, expiry_date, qty_available FROM v_expiring_batches;

-- The seven milk units come from two valid lots. The pen is part of the same receipt.
CALL record_sale('DEMO-001', JSON_ARRAY(
    JSON_OBJECT('product_id', 1, 'quantity', 7),
    JSON_OBJECT('product_id', 4, 'quantity', 1)
), @demo_sale);
SELECT s.receipt_no, l.sale_line_id, p.product_name, b.lot_code, l.quantity,
       l.unit_price, l.quantity * l.unit_price AS line_amount
FROM sales AS s JOIN sale_lines AS l USING (sale_id)
JOIN stock_batches AS b USING (batch_id) JOIN products AS p USING (product_id)
WHERE s.sale_id = @demo_sale ORDER BY l.sale_line_id;

SET @milk_line = (
    SELECT l.sale_line_id FROM sale_lines AS l JOIN stock_batches AS b USING (batch_id)
    WHERE l.sale_id = @demo_sale AND b.lot_code = 'MILK-SOON'
);
CALL record_return('DEMO-R001', @milk_line, 1, 'RESTOCK', 'Sealed undamaged item accepted');
CALL record_return('DEMO-R002', @milk_line, 1, 'DISCARD', 'Damaged packaging');

SELECT lot_code, qty_received, qty_available FROM stock_batches
WHERE product_id = 1 ORDER BY batch_id;
SELECT activity_day, gross_sales, refunds, net_activity FROM v_daily_sales;
SELECT product_name, gross_units, net_units FROM v_product_sales ORDER BY net_units DESC;
SELECT product_name, sellable_units, reorder_level FROM v_low_stock ORDER BY product_id;
