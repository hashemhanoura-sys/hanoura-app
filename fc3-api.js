/*!
 * Hanoura Kitchen Pro - Food Cost V3 - API wrapper
 *
 * STATUS: written for review. Not wired into index.html.
 *
 * Design rules
 *  - It never creates a Supabase client and never signs anyone in. The caller
 *    injects an already authenticated client (staging page: its own client;
 *    later, the app's existing `sb`). The legacy login flow is untouched.
 *  - The kitchen id is NEVER taken from the caller. It comes from
 *    fc3_my_membership(), which returns the current user's own membership only.
 *  - The checks done here (role guard, argument checks) are for early, friendly
 *    errors only. Authorization is enforced by the database (RPC role checks
 *    and RLS); this file is not a security boundary.
 *  - Writes that the database makes idempotent take a request id. Pass your
 *    own `requestId` (one per user action, kept across retries) to make a retry
 *    safe; if omitted a new one is generated.
 *  - Works as a plain <script> (global FC3Api) and as a CommonJS module.
 */
(function (root, factory) {
  if (typeof module === 'object' && module && module.exports) { module.exports = factory(); }
  else { root.FC3Api = factory(); }
})(typeof globalThis !== 'undefined' ? globalThis : this, function () {
  'use strict';

  var UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
  var DATE_RE = /^\d{4}-\d{2}-\d{2}$/;

  // Tables and views the UI may read. Cook gets only the cost-free group; the
  // database enforces the same split, this list just avoids pointless calls.
  var COMMON_READ = ['fc3_items', 'fc3_item_units', 'fc3_recipes', 'fc3_recipe_lines', 'fc3_waste_requests'];
  var CHEF_READ = [
    'fc3_item_balances', 'fc3_movements', 'fc3_movement_valuations', 'fc3_cost_history',
    'fc3_valuation_history', 'fc3_recipe_prices', 'fc3_recipe_cost_snapshots',
    'fc3_opening_balances', 'fc3_purchases', 'fc3_purchase_lines', 'fc3_receipts',
    'fc3_receipt_lines', 'fc3_production_runs', 'fc3_operations', 'fc3_stock_counts',
    'fc3_periods', 'fc3_period_balances', 'fc3_purchase_line_receipts',
    'fc3_received_purchases_export', 'fc3_low_stock', 'fc3_recipe_current_cost'
  ];

  function FC3Error(code, message, cause) {
    var e = new Error(message || code);
    e.name = 'FC3Error';
    e.code = code;
    if (cause !== undefined) { e.cause = cause; }
    return e;
  }

  // Maps a PostgREST / Postgres error to a stable code the UI can translate.
  function classify(error) {
    var msg = String((error && error.message) || '');
    if (error && error.code === '42501') { return 'NOT_AUTHORIZED'; }
    if (/closed period/i.test(msg)) { return 'PERIOD_CLOSED'; }
    if (/insufficient/i.test(msg)) { return 'INSUFFICIENT_STOCK'; }
    if (/already used for a different/i.test(msg)) { return 'REQUEST_ID_CONFLICT'; }
    if (error && error.code === 'P0001') { return 'VALIDATION'; }
    return 'UNKNOWN';
  }

  function toError(error) {
    return FC3Error(classify(error), (error && error.message) || 'Request failed', error);
  }

  function makeUuid(opts) {
    if (opts && typeof opts.uuid === 'function') { return opts.uuid(); }
    var c = typeof globalThis !== 'undefined' ? globalThis.crypto : undefined;
    if (c && typeof c.randomUUID === 'function') { return c.randomUUID(); }
    if (c && typeof c.getRandomValues === 'function') {
      var b = c.getRandomValues(new Uint8Array(16));
      b[6] = (b[6] & 0x0f) | 0x40;
      b[8] = (b[8] & 0x3f) | 0x80;
      var h = Array.prototype.map.call(b, function (x) { return ('0' + x.toString(16)).slice(-2); }).join('');
      return h.slice(0, 8) + '-' + h.slice(8, 12) + '-' + h.slice(12, 16) + '-' + h.slice(16, 20) + '-' + h.slice(20);
    }
    // Request ids must be unguessable-enough and unique; never fall back to Math.random.
    throw FC3Error('NO_UUID_SOURCE', 'No secure UUID source is available');
  }

  function nn(v) { return v === undefined ? null : v; }

  function needUuid(v, name) {
    if (typeof v !== 'string' || !UUID_RE.test(v)) { throw FC3Error('VALIDATION', name + ' must be a UUID'); }
    return v;
  }

  function needDate(v, name) {
    if (v instanceof Date && !isNaN(v.getTime())) { v = v.toISOString().slice(0, 10); }
    if (typeof v !== 'string' || !DATE_RE.test(v)) { throw FC3Error('VALIDATION', name + ' must be YYYY-MM-DD'); }
    return v;
  }

  function needNum(v, name) {
    if (typeof v !== 'number' || !isFinite(v)) { throw FC3Error('VALIDATION', name + ' must be a finite number'); }
    return v;
  }

  function needText(v, name) {
    if (typeof v !== 'string' || v.trim() === '') { throw FC3Error('VALIDATION', name + ' is required'); }
    return v;
  }

  function connect(client, opts) {
    opts = opts || {};
    if (!client || typeof client.rpc !== 'function' || typeof client.from !== 'function') {
      return Promise.reject(FC3Error('VALIDATION', 'A Supabase client is required'));
    }
    var guard = opts.clientRoleGuard !== false;

    function call(name, args) {
      return Promise.resolve()
        .then(function () { return client.rpc(name, args || {}); })
        .then(
          function (res) {
            if (res && res.error) { throw toError(res.error); }
            return res ? res.data : null;
          },
          function (e) {
            if (e && e.name === 'FC3Error') { throw e; }
            throw FC3Error('NETWORK', (e && e.message) || 'Network error', e);
          }
        );
    }

    return call('fc3_my_membership', {}).then(function (rows) {
      rows = rows || [];
      if (rows.length === 0) {
        throw FC3Error('NO_MEMBERSHIP', 'No active Food Cost V3 membership for this user');
      }
      if (rows.length > 1) {
        throw FC3Error('AMBIGUOUS_MEMBERSHIP', 'More than one membership returned');
      }
      var kid = rows[0].kitchen_id;
      var role = rows[0].role;
      if (role !== 'chef' && role !== 'cook') {
        throw FC3Error('NO_MEMBERSHIP', 'Role is not supported by Food Cost V3');
      }
      needUuid(kid, 'kitchen_id');

      function requireChef() {
        if (guard && role !== 'chef') {
          throw FC3Error('WRONG_ROLE', 'This action is available to chef only');
        }
      }

      function rid(v) { return v === undefined || v === null ? makeUuid(opts) : needUuid(v, 'requestId'); }

      function chefCall(name, build) {
        return function (a) {
          a = a || {};
          return Promise.resolve().then(function () {
            requireChef();
            return call(name, build(a));
          });
        };
      }

      function commonCall(name, build) {
        return function (a) {
          a = a || {};
          return Promise.resolve().then(function () { return call(name, build(a)); });
        };
      }

      var common = {
        stockLevels: commonCall('fc3_stock_levels', function () { return { p_kitchen_id: kid }; }),
        convertToBase: commonCall('fc3_convert_to_base', function (a) {
          return {
            p_kitchen_id: kid, p_item_id: needUuid(a.itemId, 'itemId'),
            p_qty: needNum(a.qty, 'qty'), p_unit: needText(a.unit, 'unit')
          };
        }),
        submitWaste: commonCall('fc3_submit_waste', function (a) {
          return {
            p_kitchen_id: kid, p_request_id: rid(a.requestId), p_item_id: needUuid(a.itemId, 'itemId'),
            p_date: needDate(a.date, 'date'), p_qty_base: needNum(a.qty, 'qty'),
            p_reason_code: needText(a.reasonCode, 'reasonCode'), p_note: nn(a.note)
          };
        })
      };

      var chef = {
        createItem: chefCall('fc3_create_item', function (a) {
          return {
            p_kitchen_id: kid, p_name: needText(a.name, 'name'), p_base_unit: needText(a.baseUnit, 'baseUnit'),
            p_category: nn(a.category), p_density: nn(a.density),
            p_minimum: a.minimum === undefined ? 0 : needNum(a.minimum, 'minimum'),
            p_yield_pct: a.yieldPct === undefined ? 100 : needNum(a.yieldPct, 'yieldPct')
          };
        }),
        updateItem: chefCall('fc3_update_item', function (a) {
          return {
            p_kitchen_id: kid, p_item_id: needUuid(a.itemId, 'itemId'), p_name: needText(a.name, 'name'),
            p_category: nn(a.category), p_density: nn(a.density), p_minimum: needNum(a.minimum, 'minimum'),
            p_yield_pct: needNum(a.yieldPct, 'yieldPct'), p_active: a.active !== false
          };
        }),
        addItemUnit: chefCall('fc3_add_item_unit', function (a) {
          return {
            p_kitchen_id: kid, p_item_id: needUuid(a.itemId, 'itemId'), p_unit_code: needText(a.unitCode, 'unitCode'),
            p_unit_name: needText(a.unitName, 'unitName'), p_factor: needNum(a.factor, 'factor'),
            p_purchase: a.purchase !== false, p_usage: a.usage !== false, p_default_purchase: a.defaultPurchase === true
          };
        }),
        setOpeningBalance: chefCall('fc3_set_opening_balance', function (a) {
          return {
            p_kitchen_id: kid, p_request_id: rid(a.requestId), p_item_id: needUuid(a.itemId, 'itemId'),
            p_date: needDate(a.date, 'date'), p_qty: needNum(a.qty, 'qty'), p_unit_cost: needNum(a.unitCost, 'unitCost')
          };
        }),
        createPurchase: chefCall('fc3_create_purchase', function (a) {
          return {
            p_kitchen_id: kid, p_supplier: nn(a.supplier), p_invoice: nn(a.invoice), p_date: needDate(a.date, 'date'),
            p_currency: a.currency === undefined ? 'MYR' : needText(a.currency, 'currency'),
            p_exchange_rate: a.exchangeRate === undefined ? 1 : needNum(a.exchangeRate, 'exchangeRate'),
            p_notes: nn(a.notes)
          };
        }),
        addPurchaseLine: chefCall('fc3_add_purchase_line', function (a) {
          return {
            p_kitchen_id: kid, p_purchase_id: needUuid(a.purchaseId, 'purchaseId'), p_item_id: needUuid(a.itemId, 'itemId'),
            p_qty: needNum(a.qty, 'qty'), p_unit: needText(a.unit, 'unit'), p_factor: needNum(a.factor, 'factor'),
            p_unit_price: needNum(a.unitPrice, 'unitPrice'),
            p_discount: a.discount === undefined ? 0 : needNum(a.discount, 'discount'),
            p_extra_cost: a.extraCost === undefined ? 0 : needNum(a.extraCost, 'extraCost'),
            p_net_base: nn(a.netBase)
          };
        }),
        confirmPurchase: chefCall('fc3_confirm_purchase', function (a) {
          return { p_kitchen_id: kid, p_purchase_id: needUuid(a.purchaseId, 'purchaseId') };
        }),
        cancelPurchase: chefCall('fc3_cancel_purchase', function (a) {
          return { p_kitchen_id: kid, p_purchase_id: needUuid(a.purchaseId, 'purchaseId') };
        }),
        createReceipt: chefCall('fc3_create_receipt', function (a) {
          return {
            p_kitchen_id: kid, p_purchase_id: needUuid(a.purchaseId, 'purchaseId'),
            p_receipt_number: nn(a.receiptNumber), p_received_on: needDate(a.receivedOn, 'receivedOn'), p_notes: nn(a.notes)
          };
        }),
        addReceiptLine: chefCall('fc3_add_receipt_line', function (a) {
          return {
            p_kitchen_id: kid, p_receipt_id: needUuid(a.receiptId, 'receiptId'),
            p_purchase_line_id: needUuid(a.purchaseLineId, 'purchaseLineId'),
            p_received_qty_base: needNum(a.receivedQtyBase, 'receivedQtyBase')
          };
        }),
        cancelReceipt: chefCall('fc3_cancel_receipt', function (a) {
          return { p_kitchen_id: kid, p_receipt_id: needUuid(a.receiptId, 'receiptId') };
        }),
        postReceipt: chefCall('fc3_post_receipt', function (a) {
          return { p_kitchen_id: kid, p_request_id: rid(a.requestId), p_receipt_id: needUuid(a.receiptId, 'receiptId') };
        }),
        decideWaste: chefCall('fc3_decide_waste', function (a) {
          if (typeof a.approve !== 'boolean') { throw FC3Error('VALIDATION', 'approve must be true or false'); }
          return {
            p_kitchen_id: kid, p_decision_request_id: rid(a.decisionRequestId),
            p_waste_request_id: needUuid(a.wasteRequestId, 'wasteRequestId'), p_approve: a.approve, p_note: nn(a.note)
          };
        }),
        postStockCount: chefCall('fc3_post_stock_count', function (a) {
          return {
            p_kitchen_id: kid, p_request_id: rid(a.requestId), p_item_id: needUuid(a.itemId, 'itemId'),
            p_date: needDate(a.date, 'date'), p_counted_qty: needNum(a.countedQty, 'countedQty'),
            p_reason_code: nn(a.reasonCode), p_note: nn(a.note)
          };
        }),
        createRecipe: chefCall('fc3_create_recipe', function (a) {
          return {
            p_kitchen_id: kid, p_name: needText(a.name, 'name'), p_category: nn(a.category),
            p_portions: needNum(a.portions, 'portions'), p_batch_qty: nn(a.batchQty), p_batch_unit: nn(a.batchUnit),
            p_is_sub: a.isSub === true, p_output_item_id: nn(a.outputItemId)
          };
        }),
        updateRecipe: chefCall('fc3_update_recipe', function (a) {
          return {
            p_kitchen_id: kid, p_recipe_id: needUuid(a.recipeId, 'recipeId'), p_name: needText(a.name, 'name'),
            p_category: nn(a.category), p_portions: needNum(a.portions, 'portions'), p_batch_qty: nn(a.batchQty),
            p_batch_unit: nn(a.batchUnit), p_output_item_id: nn(a.outputItemId), p_active: a.active !== false
          };
        }),
        setRecipeLine: chefCall('fc3_set_recipe_line', function (a) {
          return {
            p_kitchen_id: kid, p_recipe_id: needUuid(a.recipeId, 'recipeId'), p_item_id: nn(a.itemId),
            p_sub_recipe_id: nn(a.subRecipeId), p_qty: needNum(a.qty, 'qty'), p_unit: needText(a.unit, 'unit')
          };
        }),
        removeRecipeLine: chefCall('fc3_remove_recipe_line', function (a) {
          return { p_kitchen_id: kid, p_line_id: needUuid(a.lineId, 'lineId') };
        }),
        setRecipePrice: chefCall('fc3_set_recipe_price', function (a) {
          return {
            p_kitchen_id: kid, p_recipe_id: needUuid(a.recipeId, 'recipeId'),
            p_sell_price: a.sellPrice === null || a.sellPrice === undefined ? null : needNum(a.sellPrice, 'sellPrice'),
            p_target_pct: needNum(a.targetPct, 'targetPct')
          };
        }),
        recipeCost: chefCall('fc3_recipe_cost', function (a) {
          return { p_kitchen_id: kid, p_recipe_id: needUuid(a.recipeId, 'recipeId') };
        }),
        postProduction: chefCall('fc3_post_production', function (a) {
          return {
            p_kitchen_id: kid, p_request_id: rid(a.requestId), p_recipe_id: needUuid(a.recipeId, 'recipeId'),
            p_date: needDate(a.date, 'date'), p_output_qty: needNum(a.outputQty, 'outputQty'), p_note: nn(a.note)
          };
        }),
        reverseOperation: chefCall('fc3_reverse_operation', function (a) {
          return {
            p_kitchen_id: kid, p_request_id: rid(a.requestId), p_operation_id: needUuid(a.operationId, 'operationId'),
            p_date: needDate(a.date, 'date'), p_reason: needText(a.reason, 'reason')
          };
        }),
        closePeriod: chefCall('fc3_close_period', function (a) {
          return {
            p_kitchen_id: kid, p_request_id: rid(a.requestId), p_start: needDate(a.start, 'start'),
            p_end: needDate(a.end, 'end'), p_note: nn(a.note)
          };
        })
      };

      // Generic read of one whitelisted table/view, always scoped to the user's kitchen.
      // opts: { columns, eq: {col: value}, orderBy, ascending, limit }
      function read(table, o) {
        o = o || {};
        return Promise.resolve().then(function () {
          var isCommon = COMMON_READ.indexOf(table) !== -1;
          var isChef = CHEF_READ.indexOf(table) !== -1;
          if (!isCommon && !isChef) { throw FC3Error('VALIDATION', 'Table is not readable through this API: ' + table); }
          if (isChef) { requireChef(); }
          var q = client.from(table).select(o.columns || '*').eq('kitchen_id', kid);
          var eq = o.eq || {};
          Object.keys(eq).forEach(function (k) { q = q.eq(k, eq[k]); });
          if (o.orderBy) { q = q.order(o.orderBy, { ascending: o.ascending !== false }); }
          if (o.limit) { q = q.limit(o.limit); }
          return q;
        }).then(function (res) {
          if (res && res.error) { throw toError(res.error); }
          return res ? res.data : null;
        }, function (e) {
          if (e && e.name === 'FC3Error') { throw e; }
          throw FC3Error('NETWORK', (e && e.message) || 'Network error', e);
        });
      }

      var api = { kitchenId: kid, role: role, common: common, chef: chef, read: read };
      return api;
    });
  }

  return { connect: connect, FC3Error: FC3Error, classify: classify, COMMON_READ: COMMON_READ, CHEF_READ: CHEF_READ };
});
