/**
 * DAY 9: DML (INSERT & UPDATE) ENGINE SIMULATOR & VERIFICATION LAB
 * Executable Node.js Script (Zero External Dependencies)
 *
 * Demonstrates & Verifies:
 * 1. Explicit/Bulk INSERT & LAST_INSERT_ID() (First ID of Multi-Row Batch)
 * 2. Conflict Modes: INSERT IGNORE vs ON DUPLICATE KEY UPDATE (AS new_row) vs REPLACE INTO
 * 3. MySQL Left-to-Right UPDATE SET Evaluation vs ANSI SQL Simultaneous Evaluation
 * 4. Conditional CASE UPDATE, Multi-Table UPDATE...JOIN & UNIQUE Sequence ORDER BY DESC Shift
 * 5. Transactional SAVEPOINT / ROLLBACK & SQL_SAFE_UPDATES Guard
 * 6. Automated Self-Test Assertions
 */

const assert = require('assert');

console.log("==========================================================");
console.log("DAY 9: DML (INSERT & UPDATE) ENGINE SIMULATOR & TEST SUITE");
console.log("==========================================================\n");

class DMLTableSimulator {
  constructor(uniqueKey, defaults = {}) {
    this.uniqueKey = uniqueKey;
    this.defaults = defaults;
    this.autoIncrement = 1;
    this.lastInsertId = 0;
    this.rows = [];
    this.safeUpdates = false;
    this.inTx = false;
    this.txSnapshots = [];
    this.savepoints = new Map();
  }

  _cloneState() {
    return {
      autoIncrement: this.autoIncrement,
      lastInsertId: this.lastInsertId,
      rows: this.rows.map(r => ({ ...r }))
    };
  }

  _restoreState(snap) {
    this.autoIncrement = snap.autoIncrement;
    this.lastInsertId = snap.lastInsertId;
    this.rows = snap.rows.map(r => ({ ...r }));
  }

  startTransaction() {
    this.inTx = true;
    this.txSnapshots.push(this._cloneState());
    this.savepoints.clear();
    return 'START TRANSACTION;';
  }

  savepoint(name) {
    if (!this.inTx) throw new Error('No active transaction for SAVEPOINT');
    this.savepoints.set(name, this._cloneState());
    return `SAVEPOINT ${name};`;
  }

  rollbackTo(name) {
    const snap = this.savepoints.get(name);
    if (!snap) throw new Error(`SAVEPOINT '${name}' does not exist`);
    this._restoreState(snap);
    return `ROLLBACK TO SAVEPOINT ${name};`;
  }

  rollback() {
    if (!this.inTx) return 'ROLLBACK; (Nothing to roll back)';
    const initial = this.txSnapshots.pop();
    this._restoreState(initial);
    this.inTx = false;
    this.savepoints.clear();
    return 'ROLLBACK; (All uncommitted INSERT/UPDATE changes undone)';
  }

  commit() {
    this.inTx = false;
    this.txSnapshots = [];
    this.savepoints.clear();
    return 'COMMIT; (Changes persisted)';
  }

  // --- INSERT / IGNORE / UPSERT / REPLACE ---
  insertBatch(records, { mode = 'STRICT', onDuplicateUpdate = null } = {}) {
    let affectedRows = 0;
    let firstInsertedId = null;
    const warnings = [];

    for (const raw of records) {
      const incoming = { ...this.defaults, ...raw };
      const existingIdx = this.rows.findIndex(
        r => r[this.uniqueKey] === incoming[this.uniqueKey]
      );

      if (existingIdx === -1) {
        const assignedId = this.autoIncrement++;
        const inserted = { id: assignedId, ...incoming };
        this.rows.push(inserted);
        if (firstInsertedId === null) firstInsertedId = assignedId;
        affectedRows += 1;
        continue;
      }

      const existing = this.rows[existingIdx];
      if (mode === 'STRICT') {
        throw new Error(`ERROR 1062 (23000): Duplicate entry '${incoming[this.uniqueKey]}' for key '${this.uniqueKey}'`);
      }

      if (mode === 'IGNORE') {
        warnings.push(`Warning 1062: Duplicate entry '${incoming[this.uniqueKey]}' skipped by INSERT IGNORE`);
        continue;
      }

      if (mode === 'UPSERT') {
        const updated = onDuplicateUpdate({ ...existing }, incoming);
        const changed = JSON.stringify(existing) !== JSON.stringify(updated);
        this.rows[existingIdx] = updated;
        // MySQL counts 2 affected rows when an existing row changes, 0 if identical
        affectedRows += changed ? 2 : 0;
        continue;
      }

      if (mode === 'REPLACE') {
        // REPLACE performs DELETE + INSERT: new AUTO_INCREMENT ID + defaults reset for omitted fields!
        this.rows.splice(existingIdx, 1);
        const newId = this.autoIncrement++;
        const replaced = { id: newId, ...this.defaults, ...raw };
        this.rows.push(replaced);
        if (firstInsertedId === null) firstInsertedId = newId;
        affectedRows += 2; // 1 deleted + 1 inserted
      }
    }

    if (firstInsertedId !== null) this.lastInsertId = firstInsertedId;
    return { affectedRows, lastInsertId: this.lastInsertId, warnings };
  }

  // --- UPDATE WITH SQL_SAFE_UPDATES & LEFT-TO-RIGHT EVALUATION ---
  updateRows(predicate, updater, { usesKey = false, limit = null, sortCompare = null } = {}) {
    if (this.safeUpdates && !usesKey && limit === null) {
      throw new Error('ERROR 1175: You are using safe update mode and tried to update without a WHERE key or LIMIT');
    }

    let targets = this.rows.filter(predicate);
    if (sortCompare) targets = [...targets].sort(sortCompare);
    if (limit !== null) targets = targets.slice(0, limit);

    let updatedCount = 0;
    for (const row of targets) {
      updater(row); // Mutating row sequential fields mirrors MySQL left-to-right SET evaluation
      updatedCount++;
    }
    return updatedCount;
  }
}

// -----------------------------------------------------------------
// 1. MULTI-ROW BULK INSERT & LAST_INSERT_ID()
// -----------------------------------------------------------------
console.log("--- 1. Multi-Row INSERT & LAST_INSERT_ID() ---");
const products = new DMLTableSimulator('sku', { stock: 0, note: 'default-note' });
const batchRes = products.insertBatch([
  { sku: 'LAP-101', category: 'ELECTRONICS', price: 82999, stock: 15, note: 'Flagship laptop' },
  { sku: 'KEY-202', category: 'ELECTRONICS', price: 6499,  stock: 40, note: 'Tactile keyboard' },
  { sku: 'CHA-404', category: 'FURNITURE',   price: 18999, stock: 12, note: 'Mesh chair' }
]);
console.log("Bulk insert result (3 rows):", batchRes);
console.log("LAST_INSERT_ID() returned FIRST ID of batch:", batchRes.lastInsertId);

// -----------------------------------------------------------------
// 2. CONFLICT MODES: IGNORE vs ON DUPLICATE KEY UPDATE vs REPLACE
// -----------------------------------------------------------------
console.log("\n--- 2. Duplicate Handling Comparison ---");
const ignoreRes = products.insertBatch(
  [
    { sku: 'LAP-101', category: 'ELECTRONICS', price: 1, stock: 1 },
    { sku: 'HUB-505', category: 'ACCESSORIES', price: 2499, stock: 65 }
  ],
  { mode: 'IGNORE' }
);
console.log("INSERT IGNORE result:", ignoreRes);

// MySQL 8.0 Row-Alias Upsert: updates LAP-101 in place (keeps id=1 & note!), inserts MON-303
const upsertRes = products.insertBatch(
  [
    { sku: 'LAP-101', category: 'ELECTRONICS', price: 84999, stock: 5 },
    { sku: 'MON-303', category: 'ELECTRONICS', price: 34999, stock: 10 }
  ],
  {
    mode: 'UPSERT',
    onDuplicateUpdate: (existing, newRow) => ({
      ...existing,
      price: newRow.price,
      stock: existing.stock + newRow.stock
    })
  }
);
console.log("ON DUPLICATE KEY UPDATE result (LAP-101=2 + MON-303=1 = 3):", upsertRes);
console.log("LAP-101 after Upsert (ID=1 & note preserved):", products.rows.find(r => r.sku === 'LAP-101'));

// REPLACE INTO: DELETE + INSERT (changes ID & resets omitted 'note' back to default!)
const replaceRes = products.insertBatch(
  [{ sku: 'HUB-505', category: 'ACCESSORIES', price: 2699, stock: 70 }],
  { mode: 'REPLACE' }
);
console.log("REPLACE INTO result:", replaceRes);
console.log("HUB-505 after REPLACE (ID mutated, note reset):", products.rows.find(r => r.sku === 'HUB-505'));

// -----------------------------------------------------------------
// 3. LEFT-TO-RIGHT UPDATE SET EVALUATION (MYSQL VS ANSI SQL)
// -----------------------------------------------------------------
console.log("\n--- 3. MySQL Left-to-Right SET Evaluation ---");
function evalSetMysql(row) {
  row.a = row.a + 10; // Evaluated FIRST
  row.b = row.a;      // Reads UPDATED `a`!
  return row;
}
function evalSetAnsi(row) {
  const nextA = row.a + 10;
  const nextB = row.a; // Reads ORIGINAL `a`!
  return { ...row, a: nextA, b: nextB };
}
console.log("Initial { a: 10, b: 0 } -> MySQL:", evalSetMysql({ a: 10, b: 0 }), "| ANSI/PG:", evalSetAnsi({ a: 10, b: 0 }));

// -----------------------------------------------------------------
// 4. CONDITIONAL CASE UPDATE, UNIQUE SHIFT & TRANSACTION SAVEPOINT
// -----------------------------------------------------------------
console.log("\n--- 4. Conditional CASE Update & Transaction SAVEPOINT ---");
const caseCount = products.updateRows(
  () => true,
  (row) => {
    if (row.category === 'ELECTRONICS') row.price = Math.round(row.price * 0.95);
    else if (row.category === 'FURNITURE') row.price = Math.round(row.price * 0.90);
  }
);
console.log(`Conditional CASE updated ${caseCount} rows.`);

// Transaction + SAVEPOINT rollback test
console.log(products.startTransaction());
products.insertBatch([{ sku: 'TMP-999', category: 'ACCESSORIES', price: 499, stock: 1 }]);
console.log(products.savepoint('after_tmp_insert'));
products.updateRows(r => r.sku === 'TMP-999', r => { r.price = 999999; }, { usesKey: true });
console.log(products.rollbackTo('after_tmp_insert'));
console.log(products.commit());
console.log("TMP-999 price after SAVEPOINT rollback:", products.rows.find(r => r.sku === 'TMP-999').price);

// UNIQUE sequence shift using ORDER BY step_order DESC to prevent transient duplicate key collision
const steps = new DMLTableSimulator('step_order');
steps.insertBatch([{ step_order: 1 }, { step_order: 2 }, { step_order: 3 }]);
const seenOrders = new Set([1, 2, 3]);
steps.updateRows(
  () => true,
  (row) => {
    seenOrders.delete(row.step_order);
    row.step_order += 1;
    if (seenOrders.has(row.step_order)) {
      throw new Error(`ERROR 1062: Transient collision on step_order=${row.step_order}`);
    }
    seenOrders.add(row.step_order);
  },
  { sortCompare: (a, b) => b.step_order - a.step_order }
);
console.log("UNIQUE step_order after ORDER BY DESC shift:", steps.rows.map(r => r.step_order));

// SQL_SAFE_UPDATES check
products.safeUpdates = true;
let safeUpdateBlocked = false;
try {
  products.updateRows(() => true, r => { r.stock = 0; }, { usesKey: false });
} catch (err) {
  safeUpdateBlocked = true;
  console.log("SQL_SAFE_UPDATES blocked unkeyed UPDATE:", err.message);
}

// -----------------------------------------------------------------
// 5. AUTOMATED VERIFICATION ASSERTIONS
// -----------------------------------------------------------------
assert.strictEqual(batchRes.lastInsertId, 1);
assert.strictEqual(ignoreRes.affectedRows, 1);
assert.strictEqual(upsertRes.affectedRows, 3);
const lap = products.rows.find(r => r.sku === 'LAP-101');
assert.strictEqual(lap.id, 1);
assert.strictEqual(lap.stock, 20);
assert.strictEqual(lap.note, 'Flagship laptop');
const hub = products.rows.find(r => r.sku === 'HUB-505');
assert.strictEqual(hub.note, 'default-note');
assert.ok(hub.id > 4);
assert.deepStrictEqual(evalSetMysql({ a: 10, b: 0 }), { a: 20, b: 20 });
assert.deepStrictEqual(evalSetAnsi({ a: 10, b: 0 }), { a: 20, b: 10 });
assert.strictEqual(products.rows.find(r => r.sku === 'TMP-999').price, 499);
assert.deepStrictEqual(steps.rows.map(r => r.step_order), [2, 3, 4]);
assert.strictEqual(safeUpdateBlocked, true);

console.log("\n==========================================================");
console.log("✅ All Day 9 MySQL DML (INSERT & UPDATE) Tests Passed!");
console.log("==========================================================");
