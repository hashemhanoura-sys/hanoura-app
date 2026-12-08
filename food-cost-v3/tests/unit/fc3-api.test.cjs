'use strict';
// Unit tests for ui/fc3-api.js with a mock client. No network, no database.
const { describe, it } = require('node:test');
const assert = require('node:assert/strict');
const { randomUUID } = require('node:crypto');
const { loadApi } = require('../helpers/load-api.cjs');

const FC3Api = loadApi();
const KID = '00000000-0000-4000-8000-0000000000a1';
const ITEM = '11111111-1111-4111-8111-111111111111';
const uuid = () => randomUUID();

// Mock client. `rpcResults[name]` is returned as {data,error}; every call is logged.
function mockClient({ membership, rpcResults = {}, fromResult = { data: [], error: null }, rpcThrows } = {}) {
  const rpcCalls = [];
  const fromCalls = [];
  const results = { fc3_my_membership: { data: membership, error: null }, ...rpcResults };
  return {
    rpcCalls,
    fromCalls,
    rpc: async (name, args) => {
      // Plain copy: objects built inside the VM context have a different prototype.
      rpcCalls.push({ name, args: JSON.parse(JSON.stringify(args)) });
      if (rpcThrows) throw new Error(rpcThrows);
      return results[name] || { data: null, error: null };
    },
    from: (table) => {
      const q = { table, ops: [] };
      const b = {
        select(c) { q.ops.push(['select', c]); return b; },
        eq(k, v) { q.ops.push(['eq', k, v]); return b; },
        order(c, o) { q.ops.push(['order', c, o]); return b; },
        limit(n) { q.ops.push(['limit', n]); return b; },
        then(res, rej) { fromCalls.push(q); return Promise.resolve(fromResult).then(res, rej); },
      };
      return b;
    },
  };
}

const chefMembership = [{ kitchen_id: KID, role: 'chef' }];
const cookMembership = [{ kitchen_id: KID, role: 'cook' }];
const connect = (client, opts) => FC3Api.connect(client, { uuid, ...opts });

describe('connect / membership', () => {
  it('rejects when no client is given', async () => {
    await assert.rejects(FC3Api.connect(null), { code: 'VALIDATION' });
  });

  it('rejects a user with no active membership', async () => {
    await assert.rejects(connect(mockClient({ membership: [] })), { code: 'NO_MEMBERSHIP' });
    await assert.rejects(connect(mockClient({ membership: null })), { code: 'NO_MEMBERSHIP' });
  });

  it('rejects ambiguous membership instead of guessing a kitchen', async () => {
    const m = [...chefMembership, { kitchen_id: '00000000-0000-4000-8000-0000000000b1', role: 'chef' }];
    await assert.rejects(connect(mockClient({ membership: m })), { code: 'AMBIGUOUS_MEMBERSHIP' });
  });

  it('rejects a role that V3 does not support (defensive; the database never returns one)', async () => {
    const m = [{ kitchen_id: KID, role: 'store' }];
    await assert.rejects(connect(mockClient({ membership: m })), { code: 'NO_MEMBERSHIP' });
  });

  it('takes kitchen id and role from fc3_my_membership only', async () => {
    const c = mockClient({ membership: chefMembership });
    const api = await connect(c);
    assert.equal(api.kitchenId, KID);
    assert.equal(api.role, 'chef');
    assert.deepEqual(c.rpcCalls[0], { name: 'fc3_my_membership', args: {} });
  });

  it('never passes any identifier to fc3_my_membership', async () => {
    const c = mockClient({ membership: cookMembership });
    await connect(c);
    assert.deepEqual(c.rpcCalls[0].args, {});
  });
});

describe('role guard (client side, for friendly errors only)', () => {
  it('cook cannot call any chef method and no request is sent', async () => {
    const c = mockClient({ membership: cookMembership });
    const api = await connect(c);
    const names = Object.keys(api.chef);
    assert.ok(names.length >= 20);
    for (const n of names) {
      await assert.rejects(api.chef[n]({}), { code: 'WRONG_ROLE' }, n);
    }
    assert.equal(c.rpcCalls.length, 1, 'only the membership call may have been made');
  });

  it('cook is blocked from reading financial tables, allowed on cost-free ones', async () => {
    const c = mockClient({ membership: cookMembership });
    const api = await connect(c);
    for (const t of FC3Api.CHEF_READ) {
      await assert.rejects(api.read(t), { code: 'WRONG_ROLE' }, t);
    }
    await api.read('fc3_items');
    assert.equal(c.fromCalls.length, 1);
  });

  it('refuses tables outside the whitelist (for example internal counters)', async () => {
    const api = await connect(mockClient({ membership: chefMembership }));
    await assert.rejects(api.read('fc3_code_counters'), { code: 'VALIDATION' });
    await assert.rejects(api.read('members'), { code: 'VALIDATION' });
  });

  it('the guard can be turned off so database-level denial can be tested', async () => {
    const c = mockClient({ membership: cookMembership });
    const api = await connect(c, { clientRoleGuard: false });
    await api.chef.postProduction({ recipeId: ITEM, date: '2026-01-01', outputQty: 1 });
    assert.equal(c.rpcCalls.at(-1).name, 'fc3_post_production');
  });
});

describe('request building', () => {
  it('chef calls send the membership kitchen, never one supplied by the caller', async () => {
    const c = mockClient({ membership: chefMembership });
    const api = await connect(c);
    await api.chef.createItem({ name: 'Flour', baseUnit: 'g', kitchenId: 'ffffffff-ffff-4fff-8fff-ffffffffffff', p_kitchen_id: 'x' });
    const call = c.rpcCalls.at(-1);
    assert.equal(call.name, 'fc3_create_item');
    assert.equal(call.args.p_kitchen_id, KID);
    assert.deepEqual(call.args, {
      p_kitchen_id: KID, p_name: 'Flour', p_base_unit: 'g', p_category: null,
      p_density: null, p_minimum: 0, p_yield_pct: 100,
    });
  });

  it('uses the database argument names for every chef method', async () => {
    const c = mockClient({ membership: chefMembership });
    const api = await connect(c);
    const d = '2026-01-15';
    const calls = [
      ['fc3_create_item', () => api.chef.createItem({ name: 'a', baseUnit: 'g' }), ['p_kitchen_id', 'p_name', 'p_base_unit', 'p_category', 'p_density', 'p_minimum', 'p_yield_pct']],
      ['fc3_update_item', () => api.chef.updateItem({ itemId: ITEM, name: 'a', minimum: 0, yieldPct: 100 }), ['p_kitchen_id', 'p_item_id', 'p_name', 'p_category', 'p_density', 'p_minimum', 'p_yield_pct', 'p_active']],
      ['fc3_add_item_unit', () => api.chef.addItemUnit({ itemId: ITEM, unitCode: 'kg', unitName: 'Kg', factor: 1000 }), ['p_kitchen_id', 'p_item_id', 'p_unit_code', 'p_unit_name', 'p_factor', 'p_purchase', 'p_usage', 'p_default_purchase']],
      ['fc3_set_opening_balance', () => api.chef.setOpeningBalance({ itemId: ITEM, date: d, qty: 1, unitCost: 1 }), ['p_kitchen_id', 'p_request_id', 'p_item_id', 'p_date', 'p_qty', 'p_unit_cost']],
      ['fc3_create_purchase', () => api.chef.createPurchase({ date: d }), ['p_kitchen_id', 'p_supplier', 'p_invoice', 'p_date', 'p_currency', 'p_exchange_rate', 'p_notes']],
      ['fc3_add_purchase_line', () => api.chef.addPurchaseLine({ purchaseId: ITEM, itemId: ITEM, qty: 1, unit: 'g', factor: 1, unitPrice: 1 }), ['p_kitchen_id', 'p_purchase_id', 'p_item_id', 'p_qty', 'p_unit', 'p_factor', 'p_unit_price', 'p_discount', 'p_extra_cost', 'p_net_base']],
      ['fc3_confirm_purchase', () => api.chef.confirmPurchase({ purchaseId: ITEM }), ['p_kitchen_id', 'p_purchase_id']],
      ['fc3_cancel_purchase', () => api.chef.cancelPurchase({ purchaseId: ITEM }), ['p_kitchen_id', 'p_purchase_id']],
      ['fc3_create_receipt', () => api.chef.createReceipt({ purchaseId: ITEM, receivedOn: d }), ['p_kitchen_id', 'p_purchase_id', 'p_receipt_number', 'p_received_on', 'p_notes']],
      ['fc3_add_receipt_line', () => api.chef.addReceiptLine({ receiptId: ITEM, purchaseLineId: ITEM, receivedQtyBase: 1 }), ['p_kitchen_id', 'p_receipt_id', 'p_purchase_line_id', 'p_received_qty_base']],
      ['fc3_cancel_receipt', () => api.chef.cancelReceipt({ receiptId: ITEM }), ['p_kitchen_id', 'p_receipt_id']],
      ['fc3_post_receipt', () => api.chef.postReceipt({ receiptId: ITEM }), ['p_kitchen_id', 'p_request_id', 'p_receipt_id']],
      ['fc3_decide_waste', () => api.chef.decideWaste({ wasteRequestId: ITEM, approve: true }), ['p_kitchen_id', 'p_decision_request_id', 'p_waste_request_id', 'p_approve', 'p_note']],
      ['fc3_post_stock_count', () => api.chef.postStockCount({ itemId: ITEM, date: d, countedQty: 1 }), ['p_kitchen_id', 'p_request_id', 'p_item_id', 'p_date', 'p_counted_qty', 'p_reason_code', 'p_note']],
      ['fc3_create_recipe', () => api.chef.createRecipe({ name: 'r', portions: 1 }), ['p_kitchen_id', 'p_name', 'p_category', 'p_portions', 'p_batch_qty', 'p_batch_unit', 'p_is_sub', 'p_output_item_id']],
      ['fc3_update_recipe', () => api.chef.updateRecipe({ recipeId: ITEM, name: 'r', portions: 1 }), ['p_kitchen_id', 'p_recipe_id', 'p_name', 'p_category', 'p_portions', 'p_batch_qty', 'p_batch_unit', 'p_output_item_id', 'p_active']],
      ['fc3_set_recipe_line', () => api.chef.setRecipeLine({ recipeId: ITEM, itemId: ITEM, qty: 1, unit: 'g' }), ['p_kitchen_id', 'p_recipe_id', 'p_item_id', 'p_sub_recipe_id', 'p_qty', 'p_unit']],
      ['fc3_remove_recipe_line', () => api.chef.removeRecipeLine({ lineId: ITEM }), ['p_kitchen_id', 'p_line_id']],
      ['fc3_set_recipe_price', () => api.chef.setRecipePrice({ recipeId: ITEM, sellPrice: 10, targetPct: 30 }), ['p_kitchen_id', 'p_recipe_id', 'p_sell_price', 'p_target_pct']],
      ['fc3_recipe_cost', () => api.chef.recipeCost({ recipeId: ITEM }), ['p_kitchen_id', 'p_recipe_id']],
      ['fc3_post_production', () => api.chef.postProduction({ recipeId: ITEM, date: d, outputQty: 1 }), ['p_kitchen_id', 'p_request_id', 'p_recipe_id', 'p_date', 'p_output_qty', 'p_note']],
      ['fc3_reverse_operation', () => api.chef.reverseOperation({ operationId: ITEM, date: d, reason: 'x' }), ['p_kitchen_id', 'p_request_id', 'p_operation_id', 'p_date', 'p_reason']],
      ['fc3_close_period', () => api.chef.closePeriod({ start: d, end: d }), ['p_kitchen_id', 'p_request_id', 'p_start', 'p_end', 'p_note']],
    ];
    assert.equal(calls.length, Object.keys(api.chef).length, 'every chef method is covered');
    for (const [name, run, keys] of calls) {
      await run();
      const last = c.rpcCalls.at(-1);
      assert.equal(last.name, name);
      assert.deepEqual(Object.keys(last.args).sort(), [...keys].sort(), name);
      assert.equal(last.args.p_kitchen_id, KID, name);
    }
  });

  it('cook common methods call the cost-free functions', async () => {
    const c = mockClient({ membership: cookMembership });
    const api = await connect(c);
    await api.common.stockLevels();
    assert.deepEqual(c.rpcCalls.at(-1), { name: 'fc3_stock_levels', args: { p_kitchen_id: KID } });
    await api.common.convertToBase({ itemId: ITEM, qty: 1, unit: 'kg' });
    assert.deepEqual(c.rpcCalls.at(-1), { name: 'fc3_convert_to_base', args: { p_kitchen_id: KID, p_item_id: ITEM, p_qty: 1, p_unit: 'kg' } });
    await api.common.submitWaste({ itemId: ITEM, date: '2026-01-15', qty: 5, reasonCode: 'spill' });
    const w = c.rpcCalls.at(-1);
    assert.equal(w.name, 'fc3_submit_waste');
    assert.deepEqual(Object.keys(w.args).sort(), ['p_date', 'p_item_id', 'p_kitchen_id', 'p_note', 'p_qty_base', 'p_reason_code', 'p_request_id']);
  });

  it('keeps a caller-supplied request id and generates one otherwise', async () => {
    const c = mockClient({ membership: chefMembership });
    const api = await connect(c);
    const mine = uuid();
    await api.common.submitWaste({ requestId: mine, itemId: ITEM, date: '2026-01-15', qty: 1, reasonCode: 'other' });
    assert.equal(c.rpcCalls.at(-1).args.p_request_id, mine);
    await api.common.submitWaste({ itemId: ITEM, date: '2026-01-15', qty: 1, reasonCode: 'other' });
    const generated = c.rpcCalls.at(-1).args.p_request_id;
    assert.match(generated, /^[0-9a-f-]{36}$/);
    assert.notEqual(generated, mine);
  });

  it('rejects malformed input before any request is sent', async () => {
    const c = mockClient({ membership: chefMembership });
    const api = await connect(c);
    const before = c.rpcCalls.length;
    await assert.rejects(api.common.submitWaste({ requestId: 'not-a-uuid', itemId: ITEM, date: '2026-01-15', qty: 1, reasonCode: 'x' }), { code: 'VALIDATION' });
    await assert.rejects(api.common.submitWaste({ itemId: ITEM, date: '15/01/2026', qty: 1, reasonCode: 'x' }), { code: 'VALIDATION' });
    await assert.rejects(api.common.submitWaste({ itemId: ITEM, date: '2026-01-15', qty: NaN, reasonCode: 'x' }), { code: 'VALIDATION' });
    await assert.rejects(api.common.submitWaste({ itemId: 'x', date: '2026-01-15', qty: 1, reasonCode: 'x' }), { code: 'VALIDATION' });
    await assert.rejects(api.chef.decideWaste({ wasteRequestId: ITEM, approve: 'yes' }), { code: 'VALIDATION' });
    assert.equal(c.rpcCalls.length, before);
  });

  it('reads are always scoped to the membership kitchen', async () => {
    const c = mockClient({ membership: chefMembership, fromResult: { data: [{ id: 1 }], error: null } });
    const api = await connect(c);
    const rows = await api.read('fc3_items', { eq: { is_active: true }, orderBy: 'name', limit: 5 });
    assert.deepEqual(rows, [{ id: 1 }]);
    const q = c.fromCalls[0];
    assert.equal(q.table, 'fc3_items');
    assert.deepEqual(q.ops.filter((o) => o[0] === 'eq'), [['eq', 'kitchen_id', KID], ['eq', 'is_active', true]]);
  });
});

describe('error translation', () => {
  const failing = (error) => mockClient({ membership: chefMembership, rpcResults: { fc3_recipe_cost: { data: null, error } } });
  const run = async (error) => { const api = await connect(failing(error)); return api.chef.recipeCost({ recipeId: ITEM }); };

  it('maps authorization failures', async () => {
    await assert.rejects(run({ code: '42501', message: 'Not authorized for this kitchen' }), { code: 'NOT_AUTHORIZED' });
  });
  it('maps closed periods', async () => {
    await assert.rejects(run({ code: 'P0001', message: 'Date 2000-01-10 falls inside a closed period' }), { code: 'PERIOD_CLOSED' });
  });
  it('maps stock shortage', async () => {
    await assert.rejects(run({ code: 'P0001', message: 'Insufficient stock for item x' }), { code: 'INSUFFICIENT_STOCK' });
  });
  it('maps request id reuse', async () => {
    await assert.rejects(run({ code: 'P0001', message: 'request_id was already used for a different operation' }), { code: 'REQUEST_ID_CONFLICT' });
  });
  it('maps other database exceptions to VALIDATION and unknown ones to UNKNOWN', async () => {
    await assert.rejects(run({ code: 'P0001', message: 'Recipe not found' }), { code: 'VALIDATION' });
    await assert.rejects(run({ code: 'XX000', message: 'boom' }), { code: 'UNKNOWN' });
  });
  it('maps thrown network failures', async () => {
    const api = await connect(mockClient({ membership: chefMembership }));
    const c2 = mockClient({ membership: chefMembership });
    const api2 = await connect(c2);
    c2.rpc = async () => { throw new Error('fetch failed'); };
    await assert.rejects(api2.chef.recipeCost({ recipeId: ITEM }), { code: 'NETWORK' });
    assert.ok(api);
  });
  it('keeps the original error as cause', async () => {
    const original = { code: '42501', message: 'denied' };
    await assert.rejects(run(original), (e) => e.cause === original);
  });
});

describe('request id source', () => {
  it('fails closed instead of using a weak random source', async () => {
    const c = mockClient({ membership: chefMembership });
    // No uuid option and no crypto in the clean VM context: must refuse.
    const api = await FC3Api.connect(c);
    await assert.rejects(api.common.submitWaste({ itemId: ITEM, date: '2026-01-15', qty: 1, reasonCode: 'other' }), { code: 'NO_UUID_SOURCE' });
  });
});
