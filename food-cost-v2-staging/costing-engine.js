
// Hanoura Kitchen Pro — Food Cost Engine v2.4
// Exact decimal arithmetic using BigInt.
// Internal precision: 12 decimal places.
// No floating-point calculations for financial values.

const SC = 12n;
const S = 10n ** SC;

function roundDiv(a, b) {
  if (b === 0n) throw new Error('division by zero');

  const q = a / b;
  const r = a % b;

  if (r === 0n) return q;

  const absR = r < 0n ? -r : r;
  const absB = b < 0n ? -b : b;

  if (absR * 2n >= absB) {
    return (a < 0n) !== (b < 0n) ? q - 1n : q + 1n;
  }

  return q;
}

class N {
  constructor(v) {
    this.v = v;
  }

  static of(x) {
    if (x instanceof N) return x;

    if (typeof x === 'bigint') {
      return new N(x * S);
    }

    if (x === undefined || x === null || x === '') {
      throw new Error('invalid number: ' + x);
    }

    const s = String(x).trim();
    const match = /^([+-]?)(\d+)(?:\.(\d+))?$/.exec(s);

    if (!match) throw new Error('invalid number: ' + x);

    const negative = match[1] === '-';
    const integer = match[2];
    const fraction = match[3] || '';

    const raw = BigInt(integer + fraction);
    const divisor = 10n ** BigInt(fraction.length);

    let value = roundDiv(raw * S, divisor);

    if (negative) value = -value;

    return new N(value);
  }

  add(o) {
    return new N(this.v + N.of(o).v);
  }

  sub(o) {
    return new N(this.v - N.of(o).v);
  }

  mul(o) {
    return new N(roundDiv(this.v * N.of(o).v, S));
  }

  div(o) {
    const value = N.of(o).v;

    if (value === 0n) throw new Error('division by zero');

    return new N(roundDiv(this.v * S, value));
  }

  cmp(o) {
    const d = this.v - N.of(o).v;
    return d < 0n ? -1 : d > 0n ? 1 : 0;
  }

  lt(o) { return this.cmp(o) < 0; }
  lte(o) { return this.cmp(o) <= 0; }
  gt(o) { return this.cmp(o) > 0; }
  gte(o) { return this.cmp(o) >= 0; }
  eq(o) { return this.cmp(o) === 0; }

  toFixed(d = 2) {
    if (!Number.isInteger(d) || d < 0 || d > 12) {
      throw new Error('decimal places must be between 0 and 12');
    }

    const p = 10n ** (SC - BigInt(d));
    let q = roundDiv(this.v, p);

    const negative = q < 0n;
    if (negative) q = -q;

    const scale = 10n ** BigInt(d);
    const integer = q / scale;
    const fraction = (q % scale).toString().padStart(d, '0');

    return (negative ? '-' : '') +
      integer.toString() +
      (d ? '.' + fraction : '');
  }

  toString() {
    return this.toFixed(12).replace(/0+$/, '').replace(/\.$/, '');
  }
}

const n = N.of;

function positive(value, name) {
  if (value === undefined || value === null || value === '') {
    throw new Error(name + ' is required');
  }

  const x = n(value);

  if (!x.gt(0)) {
    throw new Error(name + ' must be positive');
  }

  return x;
}

function nonNegative(value, name) {
  const x = n(value);

  if (x.lt(0)) {
    throw new Error(name + ' cannot be negative');
  }

  return x;
}

// --------------------------------------------------
// Units
// Base units: g, ml, pc
// Package conversion factor = base units per package.
// Density = grams per ml.
// --------------------------------------------------

const MASS = {
  mg: '0.001',
  g: '1',
  kg: '1000'
};

const VOL = {
  ml: '1',
  l: '1000'
};

const COUNT = ['piece', 'pc', 'pack', 'carton', 'bottle', 'box'];

function toBase(qty, unit, baseKind, density, conversionFactor) {
  const q = nonNegative(qty, 'quantity');
  unit = String(unit).toLowerCase();
  baseKind = String(baseKind).toLowerCase();

  if (unit in MASS) {
    if (baseKind === 'g') {
      return q.mul(MASS[unit]);
    }

    if (baseKind === 'ml') {
      const d = positive(density, 'density');
      return q.mul(MASS[unit]).div(d);
    }
  }

  if (unit in VOL) {
    if (baseKind === 'ml') {
      return q.mul(VOL[unit]);
    }

    if (baseKind === 'g') {
      const d = positive(density, 'density');
      return q.mul(VOL[unit]).mul(d);
    }
  }

  if (COUNT.includes(unit) && baseKind === 'pc') {
    if (unit === 'piece' || unit === 'pc') {
      return q;
    }

    return q.mul(positive(conversionFactor, 'conversion factor'));
  }

  if (
    ['pack', 'carton', 'bottle', 'box'].includes(unit) &&
    ['g', 'ml', 'pc'].includes(baseKind)
  ) {
    return q.mul(positive(conversionFactor, 'conversion factor'));
  }

  throw new Error(`invalid conversion ${unit} -> ${baseKind}`);
}

// --------------------------------------------------
// Purchasing and costing
// Tax is intentionally excluded from V1.
// --------------------------------------------------

function netPurchase(price, discount = 0, extra = 0) {
  const p = nonNegative(price, 'price');
  const d = nonNegative(discount, 'discount');
  const e = nonNegative(extra, 'extra cost');

  if (d.gt(p)) throw new Error('discount exceeds price');

  return p.sub(d).add(e);
}

function unitCost(net, qty) {
  return nonNegative(net, 'net cost').div(
    positive(qty, 'quantity')
  );
}

function yieldPct(edible, purchased) {
  const e = nonNegative(edible, 'edible quantity');
  const p = positive(purchased, 'purchased quantity');

  if (e.gt(p)) {
    throw new Error('edible quantity exceeds purchased quantity');
  }

  return e.div(p).mul(100);
}

function edibleCost(cost, yPct) {
  const y = positive(yPct, 'yield');

  if (y.gt(100)) throw new Error('yield out of range');

  return nonNegative(cost, 'cost').div(y.div(100));
}

function cookingYield(cooked, raw) {
  const c = nonNegative(cooked, 'cooked quantity');
  const r = positive(raw, 'raw quantity');

  if (c.gt(r)) {
    throw new Error('cooked quantity exceeds raw quantity');
  }

  return c.div(r).mul(100);
}

function cookedUnitCost(batchCost, cookedWeight) {
  return nonNegative(batchCost, 'batch cost').div(
    positive(cookedWeight, 'cooked weight')
  );
}

function foodCostPct(cost, price) {
  return nonNegative(cost, 'cost').div(
    positive(price, 'selling price')
  ).mul(100);
}

function suggestedPrice(cost, target) {
  const t = positive(target, 'target food cost');

  if (t.gt(100)) throw new Error('target must not exceed 100');

  return nonNegative(cost, 'cost').div(t.div(100));
}

function grossProfit(price, cost) {
  return n(price).sub(cost);
}

// Weighted Average Cost
function wac(prevQty, prevVal, newQty, newVal) {
  const pq = nonNegative(prevQty, 'previous quantity');
  const pv = nonNegative(prevVal, 'previous value');
  const nq = nonNegative(newQty, 'new quantity');
  const nv = nonNegative(newVal, 'new value');

  const totalQty = pq.add(nq);

  if (!totalQty.gt(0)) throw new Error('no quantity');

  return pv.add(nv).div(totalQty);
}

// --------------------------------------------------
// Recipe validation
// Recipe format:
// { id: { lines: [{item,qty}|{sub,qty}], yield, portions } }
// Items format:
// { id: { cost } }
// --------------------------------------------------

function getRecipe(id, recipes) {
  const r = recipes && recipes[id];

  if (!r || !Array.isArray(r.lines)) {
    throw new Error('recipe not found or invalid: ' + id);
  }

  positive(r.yield, 'recipe yield');

  return r;
}

function getItemCost(id, items) {
  const item = items && items[id];

  if (!item || item.cost === undefined) {
    throw new Error('ingredient not found: ' + id);
  }

  return nonNegative(item.cost, 'ingredient cost');
}

function validateLine(line) {
  if (!line || typeof line !== 'object') {
    throw new Error('invalid recipe line');
  }

  if (!!line.item === !!line.sub) {
    throw new Error('recipe line must contain exactly one item or sub-recipe');
  }

  if (line.qty === undefined || line.qty === null || line.qty === '') {
    throw new Error('recipe line quantity is required');
  }

  const qty = n(line.qty);

  if (qty.lt(0)) {
    throw new Error('negative recipe line quantity');
  }

  if (!qty.gt(0)) {
    throw new Error('recipe line quantity must be positive');
  }

  return qty;
}

// Calculate total cost of one complete recipe batch.
function recipeCost(id, recipes, items, path = new Set()) {
  if (path.has(id)) {
    throw new Error('sub-recipe cycle detected: ' + id);
  }

  const recipe = getRecipe(id, recipes);
  const nextPath = new Set(path);
  nextPath.add(id);

  let total = n(0);

  for (const line of recipe.lines) {
    const qty = validateLine(line);

    if (line.sub) {
      const sub = getRecipe(line.sub, recipes);
      const subCost = recipeCost(line.sub, recipes, items, nextPath);

      total = total.add(
        subCost.div(sub.yield).mul(qty)
      );
    } else {
      total = total.add(
        qty.mul(getItemCost(line.item, items))
      );
    }
  }

  return total;
}

// Expand requested recipe output quantity into raw ingredient quantities.
// qty means requested finished output, not number of recipe batches.
function explode(id, qty, recipes, acc = {}, path = new Set()) {
  const requested = nonNegative(qty, 'requested recipe quantity');

  if (path.has(id)) {
    throw new Error('sub-recipe cycle detected: ' + id);
  }

  const recipe = getRecipe(id, recipes);
  const nextPath = new Set(path);
  nextPath.add(id);

  const batchMultiplier = requested.div(recipe.yield);

  for (const line of recipe.lines) {
    const lineQty = validateLine(line).mul(batchMultiplier);

    if (line.sub) {
      explode(line.sub, lineQty, recipes, acc, nextPath);
    } else {
      acc[line.item] = (acc[line.item] || n(0)).add(lineQty);
    }
  }

  return acc;
}

module.exports = {
  N,
  n,
  toBase,
  netPurchase,
  unitCost,
  yieldPct,
  edibleCost,
  cookingYield,
  cookedUnitCost,
  foodCostPct,
  suggestedPrice,
  grossProfit,
  wac,
  recipeCost,
  explode
};
