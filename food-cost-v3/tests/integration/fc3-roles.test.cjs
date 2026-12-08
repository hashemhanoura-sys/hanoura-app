'use strict';
/*
 * Food Cost V3 - role and isolation tests against the STAGING Supabase project.
 *
 * STATUS: written for review. Not run: it needs the staging project, the schema,
 * patch-01, patch-02 and staging-seed.sql applied, and the six Auth accounts.
 *
 * Run (Node 20+):
 *   npm i -D @supabase/supabase-js@2.45.4          # once; same version as the app
 *   export FC3_STAGING_URL=https://<staging-ref>.supabase.co
 *   export FC3_STAGING_KEY=<staging publishable/anon key>   # never a secret key
 *   export FC3_TEST_PASSWORD=<password of the six fc3* test accounts>
 *   node --test food-cost-v3/tests/integration/fc3-roles.test.cjs
 *
 * Safety: refuses production (see helpers/staging-config.cjs). Writes only test
 * data, named FC3T-<run>-..., through the secured RPCs. The one permanent record
 * is a closed period in the year 2000 on kitchen B (fixed request id, so re-runs
 * are idempotent). Nothing here executes SQL.
 *
 * Roles covered: chef, cook, user without membership, inactive kitchen, anonymous.
 * Not covered by decision: legacy "store" (not seeded in staging).
 */
const { describe, it, before, after } = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { loadApi } = require('../helpers/load-api.cjs');
const { loadConfig, KITCHEN, ACCOUNTS, emailFor } = require('../helpers/staging-config.cjs');

let createClient;
try {
  ({ createClient } = require('@supabase/supabase-js'));
} catch (e) {
  throw new Error('Install the client first: npm i -D @supabase/supabase-js@2.45.4');
}

const FC3Api = loadApi();
const RUN = Date.now().toString(36);
const P = `FC3T-${RUN}-`;
const TODAY = new Date().toISOString().slice(0, 10);
const uuid = () => randomUUID();
const COST_WORDS = /cost|price|value/i;

// Fixed ids so the permanent year-2000 period on kitchen B stays idempotent.
const PERIOD_REQUEST = 'f3c00000-0000-4000-8000-000000000001';
const PERIOD_START = '2000-01-01';
const PERIOD_END = '2000-01-31';

const S = { c: {}, api: {}, id: {}, cfg: null };

// ---------------------------------------------------------------- helpers
const mk = () => createClient(S.cfg.url, S.cfg.key, {
  auth: { persistSession: false, autoRefreshToken: false, detectSessionInUrl: false },
});

async function login(username) {
  const c = mk();
  const { error } = await c.auth.signInWithPassword({ email: emailFor(username), password: S.cfg.password });
  assert.equal(error, null, `sign-in failed for ${username}: ${error && error.message}`);
  return c;
}

async function ok(promise, label) {
  const { data, error } = await promise;
  assert.equal(error, null, `${label}: ${error && error.message}`);
  return data;
}

async function denied(promise, label) {
  const { error } = await promise;
  assert.ok(error, `${label}: expected the call to be refused, but it succeeded`);
  assert.equal(error.code, '42501', `${label}: expected 42501, got ${error.code}: ${error.message}`);
}

// For anonymous callers and internal objects: PostgREST may answer 42501 (no privilege)
// or a schema-cache "not found" code. Either way the call must NOT succeed.
const REFUSAL_CODES = ['42501', 'PGRST202', 'PGRST205', 'PGRST301'];
async function refused(promise, label) {
  const { error } = await promise;
  assert.ok(error, `${label}: expected the call to be refused, but it succeeded`);
  assert.ok(REFUSAL_CODES.includes(error.code), `${label}: unexpected error ${error.code}: ${error.message}`);
}

async function failed(promise, label, pattern) {
  const { error } = await promise;
  assert.ok(error, `${label}: expected an error`);
  if (pattern) assert.match(error.message, pattern, label);
  return error;
}

async function rows(client, table, label) {
  return ok(client.from(table).select('*').limit(50), label || table);
}

const num = (v) => Number(v);
const near = (a, b, msg) => assert.ok(Math.abs(num(a) - b) < 1e-6, `${msg}: expected ~${b}, got ${a}`);
const need = (v, what) => { assert.ok(v, `fixture missing: ${what} (an earlier test failed)`); return v; };

// Tables/views that carry costs, prices, purchases, stock movements or periods.
// `control`: who must still see rows, proving that "empty for cook" is RLS and not "no data".
const FINANCIAL = [
  ['fc3_item_balances', 'A'], ['fc3_movements', 'A'], ['fc3_movement_valuations', 'A'],
  ['fc3_cost_history', 'A'], ['fc3_valuation_history', null], ['fc3_recipe_prices', 'A'],
  ['fc3_recipe_cost_snapshots', 'A'], ['fc3_opening_balances', 'A'], ['fc3_purchases', 'A'],
  ['fc3_purchase_lines', 'A'], ['fc3_receipts', 'A'], ['fc3_receipt_lines', 'A'],
  ['fc3_production_runs', 'A'], ['fc3_operations', 'A'], ['fc3_stock_counts', 'A'],
  ['fc3_periods', 'B'], ['fc3_period_balances', 'B'],
  ['fc3_purchase_line_receipts', 'A'], ['fc3_received_purchases_export', 'A'],
  ['fc3_low_stock', 'A'], ['fc3_recipe_current_cost', 'A'],
];
const COST_FREE = ['fc3_items', 'fc3_item_units', 'fc3_recipes', 'fc3_recipe_lines'];

// Every chef-only function with syntactically valid arguments (authorization is
// the first statement of each function, so arguments never get validated for cook).
function chefOnlyCalls(kid) {
  const i = () => S.id.flour || uuid();
  const r = () => S.id.recipe || uuid();
  return [
    ['fc3_create_item', { p_kitchen_id: kid, p_name: `${P}deny`, p_base_unit: 'g', p_category: null, p_density: null, p_minimum: 0, p_yield_pct: 100 }],
    ['fc3_update_item', { p_kitchen_id: kid, p_item_id: i(), p_name: `${P}deny`, p_category: null, p_density: null, p_minimum: 0, p_yield_pct: 100, p_active: true }],
    ['fc3_add_item_unit', { p_kitchen_id: kid, p_item_id: i(), p_unit_code: 'x', p_unit_name: 'x', p_factor: 1, p_purchase: true, p_usage: true, p_default_purchase: false }],
    ['fc3_set_opening_balance', { p_kitchen_id: kid, p_request_id: uuid(), p_item_id: i(), p_date: TODAY, p_qty: 1, p_unit_cost: 1 }],
    ['fc3_create_purchase', { p_kitchen_id: kid, p_supplier: 'x', p_invoice: 'x', p_date: TODAY, p_currency: 'MYR', p_exchange_rate: 1, p_notes: null }],
    ['fc3_add_purchase_line', { p_kitchen_id: kid, p_purchase_id: uuid(), p_item_id: i(), p_qty: 1, p_unit: 'g', p_factor: 1, p_unit_price: 1, p_discount: 0, p_extra_cost: 0, p_net_base: null }],
    ['fc3_confirm_purchase', { p_kitchen_id: kid, p_purchase_id: uuid() }],
    ['fc3_cancel_purchase', { p_kitchen_id: kid, p_purchase_id: uuid() }],
    ['fc3_create_receipt', { p_kitchen_id: kid, p_purchase_id: uuid(), p_receipt_number: 'x', p_received_on: TODAY, p_notes: null }],
    ['fc3_add_receipt_line', { p_kitchen_id: kid, p_receipt_id: uuid(), p_purchase_line_id: uuid(), p_received_qty_base: 1 }],
    ['fc3_cancel_receipt', { p_kitchen_id: kid, p_receipt_id: uuid() }],
    ['fc3_post_receipt', { p_kitchen_id: kid, p_request_id: uuid(), p_receipt_id: uuid() }],
    ['fc3_decide_waste', { p_kitchen_id: kid, p_decision_request_id: uuid(), p_waste_request_id: S.id.waste1 || uuid(), p_approve: true, p_note: null }],
    ['fc3_post_stock_count', { p_kitchen_id: kid, p_request_id: uuid(), p_item_id: i(), p_date: TODAY, p_counted_qty: 1, p_reason_code: null, p_note: null }],
    ['fc3_create_recipe', { p_kitchen_id: kid, p_name: `${P}deny`, p_category: null, p_portions: 1, p_batch_qty: null, p_batch_unit: null, p_is_sub: false, p_output_item_id: null }],
    ['fc3_update_recipe', { p_kitchen_id: kid, p_recipe_id: r(), p_name: `${P}deny`, p_category: null, p_portions: 1, p_batch_qty: null, p_batch_unit: null, p_output_item_id: null, p_active: true }],
    ['fc3_set_recipe_line', { p_kitchen_id: kid, p_recipe_id: r(), p_item_id: i(), p_sub_recipe_id: null, p_qty: 1, p_unit: 'g' }],
    ['fc3_remove_recipe_line', { p_kitchen_id: kid, p_line_id: uuid() }],
    ['fc3_set_recipe_price', { p_kitchen_id: kid, p_recipe_id: r(), p_sell_price: 1, p_target_pct: 30 }],
    ['fc3_recipe_cost', { p_kitchen_id: kid, p_recipe_id: r() }],
    ['fc3_post_production', { p_kitchen_id: kid, p_request_id: uuid(), p_recipe_id: r(), p_date: TODAY, p_output_qty: 1, p_note: null }],
    ['fc3_reverse_operation', { p_kitchen_id: kid, p_request_id: uuid(), p_operation_id: uuid(), p_date: TODAY, p_reason: 'x' }],
    ['fc3_close_period', { p_kitchen_id: kid, p_request_id: uuid(), p_start: TODAY, p_end: TODAY, p_note: null }],
  ];
}

// Functions callable by chef and cook of the kitchen.
function commonCalls(kid) {
  return [
    ['fc3_stock_levels', { p_kitchen_id: kid }],
    ['fc3_convert_to_base', { p_kitchen_id: kid, p_item_id: S.id.flour || uuid(), p_qty: 1, p_unit: 'kg' }],
    ['fc3_submit_waste', { p_kitchen_id: kid, p_request_id: uuid(), p_item_id: S.id.flour || uuid(), p_date: TODAY, p_qty_base: 1, p_reason_code: 'other', p_note: null }],
  ];
}

// ---------------------------------------------------------------- setup
before(async () => {
  S.cfg = loadConfig(); // throws with a clear message if misconfigured or pointed at production
  S.c.anon = mk();
  for (const [key, username] of Object.entries(ACCOUNTS)) S.c[key] = await login(username);
  S.api.chefA = await FC3Api.connect(S.c.chefA, { uuid });
  S.api.cookA = await FC3Api.connect(S.c.cookA, { uuid });
  S.api.chefB = await FC3Api.connect(S.c.chefB, { uuid });
  S.api.cookB = await FC3Api.connect(S.c.cookB, { uuid });
});

after(async () => {
  for (const c of Object.values(S.c)) { try { await c.auth.signOut(); } catch { /* ignore */ } }
});

// ---------------------------------------------------------------- 1. membership
describe('fc3_my_membership', () => {
  const expectRows = (key, expected) => async () => {
    const data = await ok(S.c[key].rpc('fc3_my_membership'), key);
    assert.deepEqual(data, expected);
  };
  it('chef A sees only (A, chef)', expectRows('chefA', [{ kitchen_id: KITCHEN.A, role: 'chef' }]));
  it('cook A sees only (A, cook)', expectRows('cookA', [{ kitchen_id: KITCHEN.A, role: 'cook' }]));
  it('chef B sees only (B, chef)', expectRows('chefB', [{ kitchen_id: KITCHEN.B, role: 'chef' }]));
  it('cook B sees only (B, cook)', expectRows('cookB', [{ kitchen_id: KITCHEN.B, role: 'cook' }]));
  it('chef of the inactive kitchen gets nothing', expectRows('chefC', []));
  it('a user with no members row gets nothing', expectRows('nomember', []));
  it('anonymous cannot call it', async () => { await refused(S.c.anon.rpc('fc3_my_membership'), 'anon'); });

  it('cannot be pointed at another user: it accepts no parameters', async () => {
    const { data: other } = await S.c.chefB.auth.getUser();
    const { data, error } = await S.c.cookA.rpc('fc3_my_membership', { user_id: other.user.id });
    assert.ok(error, 'a call with a user id must be rejected');
    assert.ok(!data || data.length === 0);
  });

  it('fc3_role answers for the caller only', async () => {
    assert.equal(await ok(S.c.cookA.rpc('fc3_role', { p_kitchen_id: KITCHEN.A }), 'cook A in A'), 'cook');
    assert.equal(await ok(S.c.cookA.rpc('fc3_role', { p_kitchen_id: KITCHEN.B }), 'cook A in B'), null);
    assert.equal(await ok(S.c.chefC.rpc('fc3_role', { p_kitchen_id: KITCHEN.C }), 'chef in inactive kitchen'), null);
    assert.equal(await ok(S.c.nomember.rpc('fc3_role', { p_kitchen_id: KITCHEN.A }), 'no membership'), null);
  });
});

// ---------------------------------------------------------------- 2. chef builds fixtures
describe('chef A: full cycle (also exercises the wrapper against the real schema)', () => {
  const A = () => S.api.chefA;

  it('creates items and units', async () => {
    S.id.flour = await A().chef.createItem({ name: `${P}flour`, baseUnit: 'g', category: 'dry' });
    S.id.salt = await A().chef.createItem({ name: `${P}salt`, baseUnit: 'g', category: 'dry' });
    S.id.dough = await A().chef.createItem({ name: `${P}dough`, baseUnit: 'g' });
    S.id.count = await A().chef.createItem({ name: `${P}count`, baseUnit: 'g', minimum: 1000 });
    await A().chef.addItemUnit({ itemId: S.id.salt, unitCode: 'kg', unitName: 'Kilogram', factor: 1000 });
    for (const k of ['flour', 'salt', 'dough', 'count']) need(S.id[k], k);
  });

  it('sets opening balances (idempotent on the same request id)', async () => {
    const req = uuid();
    const op1 = await A().chef.setOpeningBalance({ requestId: req, itemId: S.id.flour, date: TODAY, qty: 1000, unitCost: 0.01 });
    const op2 = await A().chef.setOpeningBalance({ requestId: req, itemId: S.id.flour, date: TODAY, qty: 1000, unitCost: 0.01 });
    assert.equal(op1, op2);
    await A().chef.setOpeningBalance({ itemId: S.id.count, date: TODAY, qty: 100, unitCost: 0.01 });
    const [bal] = await A().read('fc3_item_balances', { eq: { item_id: S.id.flour } });
    near(bal.on_hand, 1000, 'flour on hand');
    near(bal.average_cost, 0.01, 'flour average cost');
  });

  it('purchases and receives (partial-receipt flow, server-derived cost)', async () => {
    S.id.purchase = await A().chef.createPurchase({ supplier: `${P}supplier`, invoice: `${P}inv`, date: TODAY });
    S.id.purchaseLine = await A().chef.addPurchaseLine({ purchaseId: S.id.purchase, itemId: S.id.salt, qty: 2, unit: 'kg', factor: 1000, unitPrice: 8 });
    await A().chef.confirmPurchase({ purchaseId: S.id.purchase });
    S.id.receipt = await A().chef.createReceipt({ purchaseId: S.id.purchase, receiptNumber: `${P}rcpt`, receivedOn: TODAY });
    await A().chef.addReceiptLine({ receiptId: S.id.receipt, purchaseLineId: S.id.purchaseLine, receivedQtyBase: 2000 });
    const req = uuid();
    const op1 = await A().chef.postReceipt({ requestId: req, receiptId: S.id.receipt });
    const op2 = await A().chef.postReceipt({ requestId: req, receiptId: S.id.receipt });
    assert.equal(op1, op2, 'posting twice with the same request id must not duplicate');
    const [bal] = await A().read('fc3_item_balances', { eq: { item_id: S.id.salt } });
    near(bal.on_hand, 2000, 'salt on hand');
    near(bal.inventory_value, 16, 'salt value');
    near(bal.average_cost, 0.008, 'salt average cost');
  });

  it('creates a recipe with a price and cost snapshot', async () => {
    S.id.recipe = await A().chef.createRecipe({ name: `${P}dough-recipe`, portions: 1, batchQty: 500, batchUnit: 'g', outputItemId: S.id.dough });
    await A().chef.setRecipeLine({ recipeId: S.id.recipe, itemId: S.id.flour, qty: 500, unit: 'g' });
    await A().chef.setRecipePrice({ recipeId: S.id.recipe, sellPrice: 10, targetPct: 30 });
    const cost = await A().chef.recipeCost({ recipeId: S.id.recipe });
    near(cost.total, 5, 'recipe cost (500 g x 0.01)');
  });

  it('posts production (chef only) and values the output', async () => {
    S.id.productionOp = await A().chef.postProduction({ recipeId: S.id.recipe, date: TODAY, outputQty: 500 });
    const [flour] = await A().read('fc3_item_balances', { eq: { item_id: S.id.flour } });
    const [dough] = await A().read('fc3_item_balances', { eq: { item_id: S.id.dough } });
    near(flour.on_hand, 500, 'flour after production');
    near(dough.on_hand, 500, 'dough after production');
    near(dough.inventory_value, 5, 'dough value');
    const runs = await A().read('fc3_production_runs', { eq: { recipe_id: S.id.recipe } });
    assert.equal(runs.length, 1);
    near(runs[0].consumed_value, 5, 'consumed value');
  });

  it('records a stock count with a reason (feeds low-stock and stock-count tables)', async () => {
    await A().chef.postStockCount({ itemId: S.id.count, date: TODAY, countedQty: 90, reasonCode: 'loss' });
    const low = await A().read('fc3_low_stock', { eq: { item_id: S.id.count } });
    assert.equal(low.length, 1);
  });
});

// ---------------------------------------------------------------- 3. waste workflow
describe('waste: cook submits, chef decides', () => {
  const K = () => S.api.cookA;
  const A = () => S.api.chefA;

  it('cook submits a request; the same request id is idempotent; a changed payload is refused', async () => {
    need(S.id.flour, 'flour');
    S.id.wasteReq1 = uuid();
    S.id.waste1 = await K().common.submitWaste({ requestId: S.id.wasteReq1, itemId: S.id.flour, date: TODAY, qty: 50, reasonCode: 'spoilage', note: 'test' });
    const again = await K().common.submitWaste({ requestId: S.id.wasteReq1, itemId: S.id.flour, date: TODAY, qty: 50, reasonCode: 'spoilage', note: 'test' });
    assert.equal(again, S.id.waste1);
    await assert.rejects(
      K().common.submitWaste({ requestId: S.id.wasteReq1, itemId: S.id.flour, date: TODAY, qty: 51, reasonCode: 'spoilage', note: 'test' }),
      { code: 'REQUEST_ID_CONFLICT' });
  });

  it('chef submits a second request of their own', async () => {
    S.id.waste2 = await A().common.submitWaste({ itemId: S.id.flour, date: TODAY, qty: 10, reasonCode: 'spill' });
    assert.ok(S.id.waste2);
  });

  it('cook sees only own requests, chef sees both', async () => {
    const cookRows = await ok(S.c.cookA.from('fc3_waste_requests').select('id'), 'cook list');
    const ids = cookRows.map((r) => r.id);
    assert.ok(ids.includes(S.id.waste1), 'cook must see own request');
    assert.ok(!ids.includes(S.id.waste2), "cook must not see the chef's request");
    const chefIds = (await ok(S.c.chefA.from('fc3_waste_requests').select('id'), 'chef list')).map((r) => r.id);
    assert.ok(chefIds.includes(S.id.waste1) && chefIds.includes(S.id.waste2));
  });

  it('cook cannot decide, even on their own request', async () => {
    await denied(S.c.cookA.rpc('fc3_decide_waste', { p_kitchen_id: KITCHEN.A, p_decision_request_id: uuid(), p_waste_request_id: S.id.waste1, p_approve: true, p_note: null }), 'cook decide');
  });

  it("cook B cannot see kitchen A's requests or use A's items", async () => {
    assert.deepEqual(await rows(S.c.cookB, 'fc3_waste_requests'), []);
    await denied(S.c.cookB.rpc('fc3_submit_waste', { p_kitchen_id: KITCHEN.A, p_request_id: uuid(), p_item_id: S.id.flour, p_date: TODAY, p_qty_base: 1, p_reason_code: 'other', p_note: null }), 'cook B into kitchen A');
    const e = await failed(S.c.cookB.rpc('fc3_submit_waste', { p_kitchen_id: KITCHEN.B, p_request_id: uuid(), p_item_id: S.id.flour, p_date: TODAY, p_qty_base: 1, p_reason_code: 'other', p_note: null }), "A's item in kitchen B", /not found/i);
    assert.notEqual(e.code, '42501');
  });

  it('chef approves (idempotent) and stock is reduced; chef rejects the other', async () => {
    const dreq = uuid();
    const r1 = await A().chef.decideWaste({ decisionRequestId: dreq, wasteRequestId: S.id.waste1, approve: true, note: 'ok' });
    const r2 = await A().chef.decideWaste({ decisionRequestId: dreq, wasteRequestId: S.id.waste1, approve: true, note: 'ok' });
    assert.equal(r1, S.id.waste1);
    assert.equal(r2, S.id.waste1);
    await A().chef.decideWaste({ wasteRequestId: S.id.waste2, approve: false, note: 'no' });
    const [w1] = await A().read('fc3_waste_requests', { eq: { id: S.id.waste1 } });
    const [w2] = await A().read('fc3_waste_requests', { eq: { id: S.id.waste2 } });
    assert.equal(w1.status, 'approved');
    assert.equal(w2.status, 'rejected');
    const [flour] = await A().read('fc3_item_balances', { eq: { item_id: S.id.flour } });
    near(flour.on_hand, 450, 'flour after approved waste (1000 - 500 - 50)');
  });
});

// ---------------------------------------------------------------- 3b. period close (chef B, permanent but idempotent)
describe('period close on kitchen B (fixed request id, year 2000)', () => {
  it('cook B cannot close a period', async () => {
    await denied(S.c.cookB.rpc('fc3_close_period', { p_kitchen_id: KITCHEN.B, p_request_id: uuid(), p_start: '2000-02-01', p_end: '2000-02-28', p_note: null }), 'cook B close');
  });

  it('chef B closes a period; repeating the same request returns the same period', async () => {
    S.id.bItem = await S.api.chefB.chef.createItem({ name: `${P}b-item`, baseUnit: 'g' });
    const id1 = await S.api.chefB.chef.closePeriod({ requestId: PERIOD_REQUEST, start: PERIOD_START, end: PERIOD_END, note: 'FC3 test period' });
    const id2 = await S.api.chefB.chef.closePeriod({ requestId: PERIOD_REQUEST, start: PERIOD_START, end: PERIOD_END, note: 'FC3 test period' });
    assert.equal(id1, id2);
    const periods = await S.api.chefB.read('fc3_periods');
    assert.ok(periods.some((p) => p.id === id1));
    const balances = await S.api.chefB.read('fc3_period_balances');
    assert.ok(balances.length > 0);
  });

  it('cook B cannot read periods or period balances', async () => {
    assert.deepEqual(await rows(S.c.cookB, 'fc3_periods'), []);
    assert.deepEqual(await rows(S.c.cookB, 'fc3_period_balances'), []);
  });

  it('an overlapping period is refused', async () => {
    const e = await failed(S.c.chefB.rpc('fc3_close_period', { p_kitchen_id: KITCHEN.B, p_request_id: uuid(), p_start: '2000-01-15', p_end: '2000-02-15', p_note: null }), 'overlap', /overlap/i);
    assert.notEqual(e.code, '42501');
  });

  it('a movement dated inside the closed period is refused', async () => {
    const e = await failed(S.c.chefB.rpc('fc3_set_opening_balance', { p_kitchen_id: KITCHEN.B, p_request_id: uuid(), p_item_id: S.id.bItem, p_date: '2000-01-10', p_qty: 1, p_unit_cost: 1 }), 'closed period', /closed period/i);
    assert.notEqual(e.code, '42501');
  });

  it('a waste request dated inside the closed period is refused', async () => {
    await failed(S.c.cookB.rpc('fc3_submit_waste', { p_kitchen_id: KITCHEN.B, p_request_id: uuid(), p_item_id: S.id.bItem, p_date: '2000-01-10', p_qty_base: 1, p_reason_code: 'other', p_note: null }), 'waste in closed period', /closed period/i);
  });
});

// ---------------------------------------------------------------- 4. cook A: what cook can and cannot see/do
describe('cook A: isolation of prices, costs, purchases, waste and production', () => {
  it('reads nothing from any financial table or view, while the owner sees data', async () => {
    for (const [table, control] of FINANCIAL) {
      const cookRows = await ok(S.c.cookA.from(table).select('*').limit(20), `cook ${table}`);
      assert.deepEqual(cookRows, [], `cook A must read nothing from ${table}`);
      if (control) {
        const owner = control === 'A' ? S.c.chefA : S.c.chefB;
        const seen = await ok(owner.from(table).select('*').limit(1), `chef ${table}`);
        assert.ok(seen.length > 0, `control: ${table} should have rows visible to chef ${control}, otherwise the empty result proves nothing`);
      }
    }
  });

  it('reads the cost-free tables, and no returned column looks like a cost or price', async () => {
    for (const table of COST_FREE) {
      const data = await ok(S.c.cookA.from(table).select('*').limit(50), `cook ${table}`);
      assert.ok(data.length > 0, `${table}: cook should see the kitchen's rows`);
      for (const row of data) {
        for (const col of Object.keys(row)) {
          assert.ok(!COST_WORDS.test(col), `${table}.${col} looks like a cost/price column exposed to cook`);
        }
      }
    }
  });

  it('cook can read the fixture recipe and its lines, but not its price or cost', async () => {
    const recipe = await ok(S.c.cookA.from('fc3_recipes').select('*').eq('id', S.id.recipe), 'recipe');
    assert.equal(recipe.length, 1);
    assert.deepEqual(await rows(S.c.cookA, 'fc3_recipe_prices'), []);
    assert.deepEqual(await rows(S.c.cookA, 'fc3_recipe_cost_snapshots'), []);
    await denied(S.c.cookA.rpc('fc3_recipe_cost', { p_kitchen_id: KITCHEN.A, p_recipe_id: S.id.recipe }), 'recipe cost');
  });

  it('fc3_stock_levels returns quantities only, matching what chef sees', async () => {
    const levels = await ok(S.c.cookA.rpc('fc3_stock_levels', { p_kitchen_id: KITCHEN.A }), 'stock levels');
    assert.ok(levels.length >= 4);
    const allowed = ['base_unit', 'category', 'is_active', 'is_low', 'item_code', 'item_id', 'minimum_stock', 'name', 'on_hand'];
    for (const l of levels) assert.deepEqual(Object.keys(l).sort(), allowed);
    const flour = levels.find((l) => l.item_id === S.id.flour);
    near(flour.on_hand, 450, 'flour on hand seen by cook');
    const count = levels.find((l) => l.item_id === S.id.count);
    assert.equal(count.is_low, true);
  });

  it('fc3_convert_to_base works for cook and returns a bare quantity', async () => {
    const q = await ok(S.c.cookA.rpc('fc3_convert_to_base', { p_kitchen_id: KITCHEN.A, p_item_id: S.id.flour, p_qty: 1, p_unit: 'kg' }), 'convert');
    near(q, 1000, '1 kg in grams');
  });

  it('is refused by the database on every chef-only function (wrapper guard bypassed)', async () => {
    for (const [name, args] of chefOnlyCalls(KITCHEN.A)) {
      await denied(S.c.cookA.rpc(name, args), `cook A -> ${name}`);
    }
  });

  it('is refused on production, purchasing, pricing and period closing specifically', async () => {
    const must = ['fc3_post_production', 'fc3_create_purchase', 'fc3_post_receipt', 'fc3_set_recipe_price', 'fc3_set_opening_balance', 'fc3_close_period', 'fc3_reverse_operation'];
    const calls = chefOnlyCalls(KITCHEN.A).filter(([n]) => must.includes(n));
    assert.equal(calls.length, must.length);
    for (const [name, args] of calls) await denied(S.c.cookA.rpc(name, args), name);
  });

  it('cannot write tables directly', async () => {
    await denied(S.c.cookA.from('fc3_items').insert({ kitchen_id: KITCHEN.A, item_code: 'X', name: `${P}direct`, base_unit: 'g' }), 'insert item');
    await denied(S.c.cookA.from('fc3_recipe_prices').update({ sell_price: 1 }).eq('recipe_id', S.id.recipe), 'update price');
  });
});

// ---------------------------------------------------------------- 5. chef: authority and limits
describe('chef A: authority, direct-write ban, internal functions', () => {
  it('reads the financial tables of own kitchen', async () => {
    for (const [table, control] of FINANCIAL) {
      if (control !== 'A') continue;
      const seen = await ok(S.c.chefA.from(table).select('*').limit(1), table);
      assert.ok(seen.length > 0, table);
    }
  });

  it('cannot write tables directly (all writes go through the RPCs)', async () => {
    await denied(S.c.chefA.from('fc3_items').insert({ kitchen_id: KITCHEN.A, item_code: 'X', name: `${P}direct`, base_unit: 'g' }), 'insert item');
    await denied(S.c.chefA.from('fc3_item_balances').update({ on_hand: 999999 }).eq('item_id', S.id.flour), 'update balance');
    await denied(S.c.chefA.from('fc3_movements').delete().eq('item_id', S.id.flour), 'delete movement');
  });

  it('cannot call or read internal objects', async () => {
    await refused(S.c.chefA.from('fc3_code_counters').select('*'), 'code counters');
    for (const [name, args] of [
      ['fc3_replay_item', { p_kitchen_id: KITCHEN.A, p_item_id: S.id.flour }],
      ['fc3_next_code', { p_kitchen_id: KITCHEN.A, p_kind: 'item', p_prefix: 'ITM' }],
    ]) {
      const { error } = await S.c.chefA.rpc(name, args);
      assert.ok(error, `${name} must not be callable by clients`);
      assert.ok(['42501', 'PGRST202'].includes(error.code), `${name}: unexpected error ${error.code}: ${error.message}`);
    }
  });
});

// ---------------------------------------------------------------- 6. cross-kitchen
describe('kitchen isolation (A <-> B)', () => {
  it("chef B reads none of kitchen A's rows", async () => {
    for (const t of [...COST_FREE, ...FINANCIAL.map(([n]) => n).filter((n) => !['fc3_periods', 'fc3_period_balances'].includes(n)), 'fc3_waste_requests']) {
      const data = await ok(S.c.chefB.from(t).select('*').eq('kitchen_id', KITCHEN.A).limit(5), `chef B ${t}`);
      assert.deepEqual(data, [], `chef B must not see kitchen A rows in ${t}`);
    }
  });

  it("cook B reads none of kitchen A's rows", async () => {
    for (const t of [...COST_FREE, 'fc3_waste_requests']) {
      const data = await ok(S.c.cookB.from(t).select('*').eq('kitchen_id', KITCHEN.A).limit(5), `cook B ${t}`);
      assert.deepEqual(data, [], t);
    }
  });

  it('chef B and cook B are refused every function when naming kitchen A', async () => {
    for (const [name, args] of [...chefOnlyCalls(KITCHEN.A), ...commonCalls(KITCHEN.A)]) {
      await denied(S.c.chefB.rpc(name, args), `chef B -> ${name} (kitchen A)`);
      await denied(S.c.cookB.rpc(name, args), `cook B -> ${name} (kitchen A)`);
    }
  });

  it('chef A cannot act on kitchen B either', async () => {
    for (const [name, args] of [...chefOnlyCalls(KITCHEN.B), ...commonCalls(KITCHEN.B)]) {
      await denied(S.c.chefA.rpc(name, args), `chef A -> ${name} (kitchen B)`);
    }
  });

  it('chef B cannot attach kitchen A rows by id inside kitchen B', async () => {
    const e = await failed(S.c.chefB.rpc('fc3_set_opening_balance', { p_kitchen_id: KITCHEN.B, p_request_id: uuid(), p_item_id: S.id.flour, p_date: TODAY, p_qty: 1, p_unit_cost: 1 }), "A's item in B", /not belong|not found/i);
    assert.notEqual(e.code, '42501');
  });
});

// ---------------------------------------------------------------- 8. no membership, inactive kitchen, anonymous
describe('user without membership', () => {
  it('reads nothing', async () => {
    for (const t of [...COST_FREE, ...FINANCIAL.map(([n]) => n), 'fc3_waste_requests']) {
      assert.deepEqual(await rows(S.c.nomember, t), [], t);
    }
  });
  it('is refused every function, for every synthetic kitchen', async () => {
    for (const kid of Object.values(KITCHEN)) {
      for (const [name, args] of [...chefOnlyCalls(kid), ...commonCalls(kid)]) {
        await denied(S.c.nomember.rpc(name, args), `nomember -> ${name}`);
      }
    }
  });
  it('the wrapper refuses to connect', async () => {
    await assert.rejects(FC3Api.connect(S.c.nomember, { uuid }), { code: 'NO_MEMBERSHIP' });
  });
});

describe('chef of the inactive kitchen (C)', () => {
  it('reads nothing', async () => {
    for (const t of [...COST_FREE, ...FINANCIAL.map(([n]) => n), 'fc3_waste_requests']) {
      assert.deepEqual(await rows(S.c.chefC, t), [], t);
    }
  });
  it('is refused every function, even as chef of that kitchen', async () => {
    for (const [name, args] of [...chefOnlyCalls(KITCHEN.C), ...commonCalls(KITCHEN.C)]) {
      await denied(S.c.chefC.rpc(name, args), `chef C -> ${name}`);
    }
  });
  it('the wrapper refuses to connect', async () => {
    await assert.rejects(FC3Api.connect(S.c.chefC, { uuid }), { code: 'NO_MEMBERSHIP' });
  });
});

describe('anonymous client', () => {
  it('cannot read any V3 table or view', async () => {
    for (const t of [...COST_FREE, ...FINANCIAL.map(([n]) => n), 'fc3_waste_requests', 'fc3_code_counters']) {
      await refused(S.c.anon.from(t).select('*').limit(1), `anon ${t}`);
    }
  });
  it('cannot call any V3 function', async () => {
    for (const [name, args] of [...chefOnlyCalls(KITCHEN.A), ...commonCalls(KITCHEN.A)]) {
      await refused(S.c.anon.rpc(name, args), `anon -> ${name}`);
    }
  });
});
