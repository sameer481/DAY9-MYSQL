-- =====================================================================
-- DAY 9: DML - INSERT & UPDATE MASTER SCRIPT (THEORY + QUERIES)
-- Target Engine: MySQL 8.x (InnoDB, utf8mb4, Strict Mode)
-- Topics: Single/Multi-Row INSERT, LAST_INSERT_ID, INSERT...SELECT,
--         INSERT IGNORE, ON DUPLICATE KEY UPDATE (AS new_row), REPLACE,
--         Left-to-Right SET Evaluation, CASE UPDATE, UPDATE...JOIN,
--         ERROR 1093 Fix, ORDER BY Shift, Transactions & Safe Updates
-- =====================================================================

SET SESSION sql_mode = 'STRICT_TRANS_TABLES,NO_ZERO_IN_DATE,NO_ZERO_DATE,ERROR_FOR_DIVISION_BY_ZERO,NO_ENGINE_SUBSTITUTION';
SET @prev_safe_updates = @@SQL_SAFE_UPDATES;
SET SQL_SAFE_UPDATES = 0;

DROP DATABASE IF EXISTS dml_insert_update_lab;
CREATE DATABASE dml_insert_update_lab
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_0900_ai_ci;

USE dml_insert_update_lab;

-- =====================================================================
-- 0. SCHEMA SETUP
-- =====================================================================

CREATE TABLE customers (
  customer_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  email VARCHAR(120) NOT NULL UNIQUE,
  full_name VARCHAR(80) NOT NULL,
  tier ENUM('STANDARD', 'SILVER', 'GOLD', 'VIP') NOT NULL DEFAULT 'STANDARD',
  loyalty_points INT UNSIGNED NOT NULL DEFAULT 0,
  updated_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3) ON UPDATE CURRENT_TIMESTAMP(3)
) ENGINE=InnoDB;

CREATE TABLE products (
  product_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  sku VARCHAR(20) NOT NULL UNIQUE,
  product_name VARCHAR(100) NOT NULL,
  category ENUM('ELECTRONICS', 'FURNITURE', 'ACCESSORIES') NOT NULL,
  unit_price DECIMAL(10, 2) NOT NULL CHECK (unit_price >= 0),
  stock_qty INT UNSIGNED NOT NULL DEFAULT 0
) ENGINE=InnoDB;

CREATE TABLE orders (
  order_id BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  customer_id BIGINT UNSIGNED NOT NULL,
  product_id BIGINT UNSIGNED NOT NULL,
  quantity SMALLINT UNSIGNED NOT NULL CHECK (quantity > 0),
  discount_pct DECIMAL(5, 2) NOT NULL DEFAULT 0.00,
  total_amount DECIMAL(12, 2) NOT NULL,
  order_status ENUM('PENDING', 'PAID', 'SHIPPED', 'ARCHIVED') NOT NULL DEFAULT 'PENDING',
  created_at DATETIME(3) NOT NULL DEFAULT CURRENT_TIMESTAMP(3),
  CONSTRAINT fk_ord_customer FOREIGN KEY (customer_id) REFERENCES customers(customer_id) ON DELETE RESTRICT,
  CONSTRAINT fk_ord_product  FOREIGN KEY (product_id)  REFERENCES products(product_id)  ON DELETE RESTRICT
) ENGINE=InnoDB;

CREATE TABLE daily_sales_summary (
  summary_date DATE NOT NULL,
  sku VARCHAR(20) NOT NULL,
  units_sold INT UNSIGNED NOT NULL,
  revenue DECIMAL(14, 2) NOT NULL,
  PRIMARY KEY (summary_date, sku)
) ENGINE=InnoDB;

-- =====================================================================
-- 1. INSERT PATTERNS (EXPLICIT COLUMNS, BULK INSERT, DEFAULT, SELECT)
-- =====================================================================

-- 1A. Single-row INSERT with explicit column list + LAST_INSERT_ID()
INSERT INTO customers (email, full_name, tier, loyalty_points)
VALUES ('sameer@shop.io', 'Sameer Mohammed', 'GOLD', 250);

SELECT LAST_INSERT_ID() AS first_customer_id;

-- 1B. Multi-row Bulk INSERT + explicit DEFAULT keyword
INSERT INTO customers (email, full_name, tier, loyalty_points) VALUES
  ('alice@shop.io', 'Alice Chen',  'VIP',   1200),
  ('rahul@shop.io', 'Rahul Verma', DEFAULT,  50),
  ('meera@shop.io', 'Meera Nair',  'SILVER', 400);

-- Note: After multi-row INSERT, LAST_INSERT_ID() returns the FIRST ID of that batch!
SELECT LAST_INSERT_ID() AS first_id_of_batch;

-- 1C. Bulk INSERT into products
INSERT INTO products (sku, product_name, category, unit_price, stock_qty) VALUES
  ('LAP-101', 'ProBook 14 Developer', 'ELECTRONICS', 82999.00, 15),
  ('KEY-202', 'MechKey Wireless',     'ELECTRONICS',  6499.00, 40),
  ('CHA-404', 'ErgoChair Mesh Pro',   'FURNITURE',   18999.00, 12),
  ('HUB-505', 'USB-C 8-in-1 Hub',     'ACCESSORIES',  2499.00, 65);

-- 1D. INSERT initial orders
INSERT INTO orders (customer_id, product_id, quantity, total_amount, order_status) VALUES
  (1, 1, 1, 82999.00, 'PAID'),
  (2, 2, 2, 12998.00, 'PENDING'),
  (2, 3, 1, 18999.00, 'PAID'),
  (4, 4, 3,  7497.00, 'PAID');

-- 1E. INSERT INTO ... SELECT (Aggregate & load summary rows directly inside MySQL)
INSERT INTO daily_sales_summary (summary_date, sku, units_sold, revenue)
SELECT
  CURDATE(),
  p.sku,
  SUM(o.quantity) AS units_sold,
  SUM(o.total_amount) AS revenue
FROM orders o
JOIN products p ON o.product_id = p.product_id
WHERE o.order_status = 'PAID'
GROUP BY p.sku;

SELECT * FROM daily_sales_summary;

-- =====================================================================
-- 2. DUPLICATE KEY & CONFLICT HANDLING (IGNORE vs UPSERT vs REPLACE)
-- =====================================================================

-- 2A. INSERT IGNORE: skips duplicate email ('sameer@shop.io'), inserts 'kiran@shop.io'
INSERT IGNORE INTO customers (email, full_name, tier, loyalty_points) VALUES
  ('sameer@shop.io', 'Duplicate Attempt', 'STANDARD', 0),
  ('kiran@shop.io',  'Kiran Patel',       'STANDARD', 100);

SHOW WARNINGS;

-- 2B. ON DUPLICATE KEY UPDATE using MySQL 8.0.19+ Row Alias (`AS new_prod`)
-- Avoids deprecated `VALUES(col)` syntax!
-- 'LAP-101' conflicts -> updates price & adds stock; 'MON-303' is new -> inserted!
INSERT INTO products (sku, product_name, category, unit_price, stock_qty)
VALUES
  ('LAP-101', 'ProBook 14 Developer', 'ELECTRONICS', 84999.00, 5),
  ('MON-303', 'UltraWide 34 IPS',     'ELECTRONICS', 34999.00, 10)
AS new_prod
ON DUPLICATE KEY UPDATE
  unit_price = new_prod.unit_price,
  stock_qty  = products.stock_qty + new_prod.stock_qty;

SELECT ROW_COUNT() AS upsert_affected_rows; -- 2 (updated LAP-101) + 1 (inserted MON-303) = 3
SELECT product_id, sku, unit_price, stock_qty FROM products ORDER BY product_id;

-- 2C. REPLACE INTO Gotcha Demonstration (DELETE + INSERT mutates ID & resets omitted DEFAULTs!)
CREATE TABLE feature_configs (
  config_id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  config_key VARCHAR(40) NOT NULL UNIQUE,
  config_val VARCHAR(40) NOT NULL,
  note VARCHAR(80) NOT NULL DEFAULT 'default-note'
) ENGINE=InnoDB;

INSERT INTO feature_configs (config_key, config_val, note)
VALUES ('max_upload_mb', '25', 'Custom production limit');

SELECT * FROM feature_configs; -- Notice config_id = 1, note = 'Custom production limit'

-- REPLACE INTO deletes row 1 and inserts a BRAND NEW row (id = 2) with note reset to DEFAULT!
REPLACE INTO feature_configs (config_key, config_val)
VALUES ('max_upload_mb', '50');

SELECT * FROM feature_configs; -- Notice config_id became 2 and custom note was wiped!

-- =====================================================================
-- 3. UPDATE PATTERNS & MYSQL EVALUATION GOTCHAS
-- =====================================================================

-- 3A. Left-to-Right SET Evaluation Proof (MySQL-specific vs ANSI SQL)
CREATE TABLE eval_demo (
  id INT PRIMARY KEY,
  a INT NOT NULL,
  b INT NOT NULL
) ENGINE=InnoDB;

INSERT INTO eval_demo (id, a, b) VALUES (1, 10, 0);

-- Left-to-right: `a` becomes 20 FIRST, then `b = a` assigns 20 (not 10!)
UPDATE eval_demo
SET a = a + 10,
    b = a
WHERE id = 1;

SELECT id, a AS expected_20, b AS mysql_left_to_right_20 FROM eval_demo;

-- 3B. Conditional Bulk UPDATE using CASE ... WHEN ... THEN ... END
UPDATE products
SET unit_price = CASE category
  WHEN 'ELECTRONICS' THEN ROUND(unit_price * 0.95, 2) -- 5% festive discount
  WHEN 'FURNITURE'   THEN ROUND(unit_price * 0.90, 2) -- 10% clearance discount
  ELSE unit_price
END;

SELECT sku, category, unit_price FROM products ORDER BY category, sku;

-- 3C. Multi-Table UPDATE (... JOIN)
-- Apply a 15% VIP discount on PENDING orders belonging to VIP customers
UPDATE orders o
JOIN customers c ON o.customer_id = c.customer_id
SET
  o.discount_pct = 15.00,
  o.total_amount = ROUND(o.total_amount * 0.85, 2)
WHERE c.tier = 'VIP'
  AND o.order_status = 'PENDING';

SELECT order_id, customer_id, discount_pct, total_amount, order_status FROM orders;

-- 3D. Fixing ERROR 1093 (Same-Table Subquery Update) with Derived Table JOIN
-- Raise prices by 5% for products priced below the catalog average
UPDATE products p
JOIN (SELECT AVG(unit_price) AS avg_price FROM products) stats
  ON p.unit_price < stats.avg_price
SET p.unit_price = ROUND(p.unit_price * 1.05, 2);

-- 3E. Updating a UNIQUE Sequence Column Safely with ORDER BY ... DESC
CREATE TABLE step_sequence (
  step_id INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  step_order INT UNSIGNED NOT NULL UNIQUE,
  step_title VARCHAR(60) NOT NULL
) ENGINE=InnoDB;

INSERT INTO step_sequence (step_order, step_title) VALUES
  (1, 'Validate Cart'),
  (2, 'Charge Payment'),
  (3, 'Emit Receipt');

-- Without ORDER BY DESC, shifting 1->2 collides with existing 2!
UPDATE step_sequence
SET step_order = step_order + 1
ORDER BY step_order DESC;

SELECT * FROM step_sequence ORDER BY step_order;

-- 3F. Chunked / Batched UPDATE using ORDER BY + LIMIT (minimizes lock duration)
UPDATE orders
SET order_status = 'ARCHIVED'
WHERE order_status = 'PAID'
ORDER BY order_id ASC
LIMIT 1;

-- =====================================================================
-- 4. TRANSACTION SAFETY: SAVEPOINT, ROLLBACK & SQL_SAFE_UPDATES
-- =====================================================================

-- Demonstrate that DML INSERT/UPDATE supports ROLLBACK (unlike Day 8 DDL!)
START TRANSACTION;
  INSERT INTO customers (email, full_name, tier, loyalty_points)
  VALUES ('tx_test@shop.io', 'Transaction Test', 'STANDARD', 10);

  SAVEPOINT after_insert;

  -- Simulate accidental huge update
  UPDATE customers
  SET loyalty_points = 999999, tier = 'VIP'
  WHERE email = 'tx_test@shop.io';

  -- Undo ONLY the accidental update; keep the INSERT
  ROLLBACK TO SAVEPOINT after_insert;
COMMIT;

SELECT customer_id, email, tier, loyalty_points
FROM customers
WHERE email = 'tx_test@shop.io'; -- Preserves 'STANDARD' and 10 points!

-- Safe Updates Demo (Blocks unkeyed UPDATE / DELETE without WHERE key or LIMIT)
SET SQL_SAFE_UPDATES = 1;

-- Safe keyed UPDATE succeeds:
UPDATE customers
SET loyalty_points = loyalty_points + 25
WHERE customer_id = 1;

-- Unkeyed UPDATE (would fail under SQL_SAFE_UPDATES = 1 with ERROR 1175):
-- UPDATE customers SET loyalty_points = 0;

-- Restore original SQL_SAFE_UPDATES setting
SET SQL_SAFE_UPDATES = @prev_safe_updates;
