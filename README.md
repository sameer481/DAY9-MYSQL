# Day 9: DML — `INSERT` & `UPDATE` Master Guide (Theory, Internals & Queries)

A comprehensive guide to **MySQL 8.x Data Manipulation Language (DML)** focused on **`INSERT`** and **`UPDATE`** — covering row insertion patterns, bulk inserts, conflict handling (`INSERT IGNORE`, `ON DUPLICATE KEY UPDATE` with MySQL 8.0+ row aliases, `REPLACE INTO` pitfalls), transactional rollback guarantees, MySQL's left-to-right `SET` evaluation, `UPDATE ... JOIN`, `CASE` updates, batching, and locking safety.

---

## 📑 Table of Contents
1. [What is DML & How InnoDB Handles Writes](#1-what-is-dml--how-innodb-handles-writes)
   - [DML vs DDL Transaction Semantics](#dml-vs-ddl-transaction-semantics)
   - [InnoDB Row Locking & Indexing Impact](#innodb-row-locking--indexing-impact)
2. [Deep Dive: The `INSERT` Statement](#2-deep-dive-the-insert-statement)
   - [Explicit Column Lists vs Positional `INSERT`](#explicit-column-lists-vs-positional-insert)
   - [Multi-Row Bulk `INSERT` & `LAST_INSERT_ID()`](#multi-row-bulk-insert--last_insert_id)
   - [`DEFAULT`, `NULL`, and `AUTO_INCREMENT` Behavior](#default-null-and-auto_increment-behavior)
   - [`INSERT INTO ... SELECT` (Pipeline Copies)](#insert-into--select-pipeline-copies)
3. [Handling Duplicate Keys & Upserts](#3-handling-duplicate-keys--upserts)
   - [`INSERT IGNORE` (Skip Errors as Warnings)](#insert-ignore-skip-errors-as-warnings)
   - [`ON DUPLICATE KEY UPDATE` & MySQL 8.0 Row Aliases (`AS new_row`)](#on-duplicate-key-update--mysql-80-row-aliases-as-new_row)
   - [`REPLACE INTO` (And Why It Can Be Dangerous!)](#replace-into-and-why-it-can-be-dangerous)
4. [Deep Dive: The `UPDATE` Statement](#4-deep-dive-the-update-statement)
   - [Standard `UPDATE` & The Left-to-Right `SET` Gotcha](#standard-update--the-left-to-right-set-gotcha)
   - [Conditional Bulk Updates with `CASE`](#conditional-bulk-updates-with-case)
   - [Multi-Table Updates (`UPDATE ... JOIN`) & Avoiding `ERROR 1093`](#multi-table-updates-update--join--avoiding-error-1093)
   - [Ordered & Batched Updates (`ORDER BY` + `LIMIT`)](#ordered--batched-updates-order-by--limit)
5. [Safety Guardrails: `SQL_SAFE_UPDATES`, Pre-Checks & Transactions](#5-safety-guardrails-sql_safe_updates-pre-checks--transactions)
6. [Best Practices Checklist](#6-best-practices-checklist)
7. [Common Interview Questions](#7-common-interview-questions)

---

## 1. What is DML & How InnoDB Handles Writes

**DML (Data Manipulation Language)** modifies table rows (`INSERT`, `UPDATE`, `DELETE`) without changing the schema structure itself.

### DML vs DDL Transaction Semantics

| Aspect | DML (`INSERT`, `UPDATE`, `DELETE`) | DDL (`CREATE`, `ALTER`, `TRUNCATE`, `DROP`) |
| :--- | :--- | :--- |
| **Target** | Row data inside tables | Table metadata, columns & indexes |
| **Implicit `COMMIT`?** | ❌ No (unless `autocommit = 1` outside a transaction) | ✅ **Yes** (commits open transaction before running) |
| **Supports `ROLLBACK`?** | ✅ **Yes** (inside `START TRANSACTION ...`) | ❌ No |
| **Undo / Redo Logging** | Writes row-level Undo Log (for MVCC & rollback) + Redo Log | Data Dictionary atomic update |

### InnoDB Row Locking & Indexing Impact

- When `UPDATE` filters on an **indexed column** (`WHERE emp_id = 42` or `WHERE email = '...'`), InnoDB locks **only the matching index records** (plus gap locks under `REPEATABLE READ`).
- When `UPDATE` filters on an **unindexed column**, InnoDB performs a full table scan and locks **every scanned row**, blocking concurrent traffic! Always verify `WHERE` predicates use an index on busy tables.

---

## 2. Deep Dive: The `INSERT` Statement

### Explicit Column Lists vs Positional `INSERT`

```sql
-- ✅ PRODUCTION BEST PRACTICE: Always list explicit columns
INSERT INTO customers (email, full_name, tier, loyalty_points)
VALUES ('sameer@shop.io', 'Sameer Mohammed', 'GOLD', 250);

-- ⚠️ FRAGILE ANTI-PATTERN: Positional INSERT without column list
-- Breaks immediately if anyone runs ALTER TABLE ... ADD COLUMN!
INSERT INTO customers VALUES (NULL, 'alice@shop.io', 'Alice Chen', 'VIP', 900, DEFAULT);
```

### Multi-Row Bulk `INSERT` & `LAST_INSERT_ID()`

Instead of sending 500 individual `INSERT` round-trips, batch rows into one statement:
```sql
INSERT INTO products (sku, product_name, category, unit_price, stock_qty) VALUES
  ('LAP-101', 'ProBook 14',   'ELECTRONICS', 82999.00, 15),
  ('KEY-202', 'MechKey Pro',  'ELECTRONICS',  6499.00, 40),
  ('CHA-404', 'ErgoChair X',  'FURNITURE',   18999.00, 12);
```
- **Why it is faster**: 1 SQL parse, 1 network round-trip, 1 `AUTO_INCREMENT` mutex acquisition, and 1 Redo Log flush per commit.
- **`LAST_INSERT_ID()` Rule**: After a multi-row `INSERT`, `LAST_INSERT_ID()` returns the **`AUTO_INCREMENT` ID of the FIRST inserted row** in that batch (not the last!).

### `DEFAULT`, `NULL`, and `AUTO_INCREMENT` Behavior

- **Omitted column**: Receives its `DEFAULT` value (or throws `ERROR 1364: Field doesn't have a default value` under Strict Mode if `NOT NULL` has no default).
- **Explicit `DEFAULT` keyword**: `VALUES ('x@y.com', 'User', DEFAULT, 0)` injects the column's schema default explicitly.
- **`AUTO_INCREMENT` with `NULL` or `0`**: Unless `NO_AUTO_VALUE_ON_ZERO` SQL mode is active, inserting `NULL` or `0` into an `AUTO_INCREMENT` column automatically assigns the next sequence ID.

### `INSERT INTO ... SELECT` (Pipeline Copies)

Populate reporting, archive, or staging tables directly inside the database engine:
```sql
INSERT INTO daily_sales_summary (summary_date, sku, units_sold, revenue)
SELECT
  CURDATE(),
  p.sku,
  SUM(o.quantity),
  SUM(o.quantity * o.unit_price)
FROM orders o
JOIN products p ON o.product_id = p.product_id
WHERE o.order_status = 'PAID'
GROUP BY p.sku;
```

---

## 3. Handling Duplicate Keys & Upserts

When an `INSERT` collides with an existing `PRIMARY KEY` or `UNIQUE` index, MySQL normally fails with **`ERROR 1062 (23000): Duplicate entry`**. MySQL offers three conflict-handling strategies:

### 1. `INSERT IGNORE` (Skip Errors as Warnings)

```sql
INSERT IGNORE INTO customers (email, full_name, tier) VALUES
  ('sameer@shop.io', 'Duplicate Email', 'STANDARD'), -- Skipped with warning
  ('bob@shop.io',    'Bob Nair',        'SILVER');   -- Inserted cleanly
```
- Converts duplicate-key and constraint errors into warnings (`SHOW WARNINGS;`) and keeps processing subsequent rows.
- **Caution**: `INSERT IGNORE` also silently downgrades data truncation, invalid enum values, and missing FK errors to warnings—prefer `ON DUPLICATE KEY UPDATE` when you specifically want upsert semantics!

### 2. `ON DUPLICATE KEY UPDATE` & MySQL 8.0 Row Aliases (`AS new_row`)

This is the **recommended MySQL Upsert pattern** ("insert if new; otherwise update"):

> [!IMPORTANT]
> **MySQL 8.0.20+ Deprecation Warning:**
> Older tutorials write `qty = qty + VALUES(qty)` inside `ON DUPLICATE KEY UPDATE`.
> As of **MySQL 8.0.20**, using `VALUES(col_name)` in the `UPDATE` clause is **deprecated**!
> In **MySQL 8.0.19+**, assign a **row alias (`AS new_row`)** to the incoming `VALUES` rows instead:

```sql
INSERT INTO products (sku, product_name, category, unit_price, stock_qty)
VALUES
  ('LAP-101', 'ProBook 14',   'ELECTRONICS', 84999.00, 5),
  ('MON-303', 'UltraWide 34', 'ELECTRONICS', 34999.00, 10)
AS new_prod
ON DUPLICATE KEY UPDATE
  unit_price = new_prod.unit_price,
  stock_qty  = products.stock_qty + new_prod.stock_qty;
```

**How `ROW_COUNT()` / Affected Rows Reports Upserts in MySQL:**
- `1` row affected: New row was **inserted**.
- `2` rows affected: Existing row conflicted and was **updated** (1 for match + 1 for update).
- `0` rows affected: Existing row conflicted, and the new values equaled the existing values (no change needed).

*(Note: Even when `ON DUPLICATE KEY UPDATE` updates an existing row, InnoDB may advance the `AUTO_INCREMENT` counter by 1, creating harmless gaps in IDs.)*

### 3. `REPLACE INTO` (And Why It Can Be Dangerous!)

| Behavior | `ON DUPLICATE KEY UPDATE` | `REPLACE INTO` |
| :--- | :--- | :--- |
| **Underlying Action** | `INSERT`, or in-place `UPDATE` on conflict | **`DELETE` old row, then `INSERT` new row** |
| **Unspecified Columns** | Preserved from existing row | **Reset to `DEFAULT` (or fail if `NOT NULL`)!** |
| **`AUTO_INCREMENT` ID** | Original ID preserved | **Assigns a brand-new `AUTO_INCREMENT` ID!** |
| **Child Foreign Keys** | Safe (no delete occurs) | **Triggers `ON DELETE CASCADE` & wipes child rows!** |

> [!CAUTION]
> Never use `REPLACE INTO` on tables referenced by Foreign Keys or with `AUTO_INCREMENT` IDs referenced externally—it deletes the parent row first, silently cascading deletes or breaking references!

---

## 4. Deep Dive: The `UPDATE` Statement

### Standard `UPDATE` & The Left-to-Right `SET` Gotcha

```sql
UPDATE customers
SET
  loyalty_points = loyalty_points + 100,
  tier = 'VIP'
WHERE customer_id = 1;
```

> [!WARNING]
> **Critical MySQL-Specific Evaluation Rule:**
> Unlike standard ANSI SQL / PostgreSQL (where all `SET` right-hand expressions read the *original* row values before assignment), **MySQL evaluates `SET` assignments sequentially from left to right!**
> ```sql
> -- Suppose initially: a = 10, b = 0
> UPDATE eval_demo SET a = a + 5, b = a WHERE id = 1;
> -- In PostgreSQL/ANSI SQL: a = 15, b = 10
> -- In MySQL:               a = 15, b = 15  (because `a` was already updated!)
> ```

### Conditional Bulk Updates with `CASE`

Update thousands of rows with different business rules in **one atomic round-trip**:
```sql
UPDATE products
SET unit_price = CASE category
  WHEN 'ELECTRONICS' THEN ROUND(unit_price * 0.90, 2) -- 10% discount
  WHEN 'FURNITURE'   THEN ROUND(unit_price * 0.95, 2) -- 5% discount
  ELSE unit_price
END
WHERE product_id > 0;
```

### Multi-Table Updates (`UPDATE ... JOIN`) & Avoiding `ERROR 1093`

MySQL supports joining directly inside `UPDATE`:
```sql
UPDATE orders o
JOIN customers c ON o.customer_id = c.customer_id
SET
  o.discount_pct = 15.00,
  o.total_amount = ROUND(o.total_amount * 0.85, 2)
WHERE c.tier = 'VIP'
  AND o.order_status = 'PENDING';
```

**The Famous MySQL `ERROR 1093` Subquery Restriction:**
MySQL forbids querying the same table you are modifying directly inside a `WHERE` subquery:
```sql
-- ❌ ERROR 1093: You can't specify target table 'products' for update in FROM clause
UPDATE products
SET unit_price = unit_price * 1.05
WHERE unit_price < (SELECT AVG(unit_price) FROM products);

-- ✅ FIX: Wrap the subquery in a derived table (or use UPDATE ... JOIN)
UPDATE products p
JOIN (SELECT AVG(unit_price) AS avg_price FROM products) stats
  ON p.unit_price < stats.avg_price
SET p.unit_price = ROUND(p.unit_price * 1.05, 2)
WHERE p.product_id > 0;
```

### Ordered & Batched Updates (`ORDER BY` + `LIMIT`)

1. **Chunking Large Updates**:
   Updating 5 million rows in a single `UPDATE` causes massive undo logs, long row locks, and replication lag. Batch in chunks:
   ```sql
   UPDATE orders
   SET order_status = 'ARCHIVED'
   WHERE order_status = 'DELIVERED'
     AND created_at < '2025-01-01'
   ORDER BY order_id ASC
   LIMIT 1000;
   ```
2. **Preventing `UNIQUE` Key Collisions During Sequence Shifts**:
   When shifting a `UNIQUE` `step_order` column up by 1 (`1, 2, 3` $\rightarrow$ `2, 3, 4`), updating ascending hits a duplicate error when `1` becomes `2` while `2` still exists! Adding `ORDER BY step_order DESC` shifts `3 -> 4`, then `2 -> 3`, then `1 -> 2` without collision!

---

## 5. Safety Guardrails: `SQL_SAFE_UPDATES`, Pre-Checks & Transactions

1. **Always Preview `WHERE` Before `UPDATE`**:
   Run `SELECT * FROM tbl WHERE ...;` first to confirm the exact row count and target keys.
2. **Wrap Ad-Hoc Production Updates in a Transaction**:
   ```sql
   START TRANSACTION;
     UPDATE customers SET loyalty_points = loyalty_points + 500 WHERE tier = 'GOLD';
     SELECT ROW_COUNT(); -- Inspect how many rows changed!
     -- Verify results with SELECT, then run COMMIT; (or ROLLBACK; if wrong!)
   COMMIT;
   ```
3. **Enable `SQL_SAFE_UPDATES = 1` in Interactive Sessions**:
   ```sql
   SET SQL_SAFE_UPDATES = 1;
   -- Blocks accidental `UPDATE customers SET tier = 'VIP';` without a key WHERE or LIMIT!
   ```

---

## 6. Best Practices Checklist

1. **Always specify column names** in `INSERT INTO tbl (col1, col2) ...`.
2. **Batch multi-row inserts** (`VALUES (...), (...), (...)`) instead of per-row loops.
3. **Use `INSERT ... AS new_row ON DUPLICATE KEY UPDATE`** (MySQL 8.0.19+) instead of deprecated `VALUES(col)` or destructive `REPLACE INTO`.
4. **Never run `UPDATE` without a `WHERE` clause** unless intentionally updating every row (and keep `SQL_SAFE_UPDATES = 1` in interactive GUIs).
5. **Remember MySQL evaluates `SET a = ..., b = ...` left-to-right**—order column assignments carefully when one column references another!
6. **Batch massive `UPDATE`s with `LIMIT`** inside short transactions to avoid lock contention.

---

## 7. Common Interview Questions

1. **What is the difference between `INSERT IGNORE`, `ON DUPLICATE KEY UPDATE`, and `REPLACE INTO`?**
   - `INSERT IGNORE` skips conflicting rows (converting errors into warnings).
   - `ON DUPLICATE KEY UPDATE` updates only specified columns of the colliding row in place while keeping its `AUTO_INCREMENT` ID and preserving other columns/FKs.
   - `REPLACE INTO` performs `DELETE` + `INSERT`, generating a new `AUTO_INCREMENT` ID, resetting omitted columns to `DEFAULT`, and firing `ON DELETE CASCADE` on child tables.
2. **Why is `VALUES(col)` deprecated in MySQL 8.0.20+ `ON DUPLICATE KEY UPDATE`, and what replaces it?**
   It was ambiguous alongside the `VALUES` statement; MySQL 8.0.19+ replaces it with row/column aliases (`INSERT INTO t VALUES (...) AS new_row ON DUPLICATE KEY UPDATE col = new_row.col`).
3. **What does `LAST_INSERT_ID()` return after a 3-row `INSERT`?**
   The `AUTO_INCREMENT` ID generated for the **first** row of that batch.
4. **How do you fix `ERROR 1093: You can't specify target table for update in FROM clause` in MySQL?**
   Join against a derived subquery (`UPDATE t JOIN (SELECT ...) s ON ...`) instead of referencing `t` directly in a `WHERE` subquery.
5. **How can you safely increment every value in a `UNIQUE` integer column by 1?**
   Run `UPDATE tbl SET seq = seq + 1 ORDER BY seq DESC;` so higher values vacate slots before lower values increment into them.

---

*Author: Sameer Mohammed | 30 Days of Database Mastery*
