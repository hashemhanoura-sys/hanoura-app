
const E = require('./costing-engine.js');
const { n } = E;

let pass = 0;
let fail = 0;

function t(name, fn) {
  try {
    fn();
    console.log('PASS', name);
    pass++;
  } catch (e) {
    console.log('FAIL', name, '-', e.message);
    fail++;
  }
}

const eq = (a, b) => {
  if (String(a) !== String(b)) {
    throw new Error(`expected ${b} got ${a}`);
  }
};

const thr = (fn, message) => {
  try {
    fn();
  } catch (e) {
    if (message && !e.message.includes(message)) {
      throw new Error('wrong error: ' + e.message);
    }
    return;
  }
  throw new Error('did not throw');
};

// 1. Decimal precision
t('decimal 0.1 + 0.2 = 0.3', () => {
  eq(n('0.1').add('0.2').toString(), '0.3');
});

t('decimal 1/3 * 3', () => {
  eq(n(1).div(3).mul(3).toFixed(9), '1.000000000');
});

t('rounding only at display', () => {
  const x = n(10).div(3);
  eq(x.mul(3).toFixed(2), '10.00');
  eq(x.toFixed(2), '3.33');
});

// 2. Purchase and unit cost
t('10kg chicken RM120 = RM12/kg', () => {
  eq(E.unitCost(120, 10).toFixed(2), '12.00');
});

t('net purchase excludes tax in V1', () => {
  eq(E.netPurchase(100, 10, 5).toFixed(2), '95.00');
});

t('discount cannot exceed price', () => {
  thr(() => E.netPurchase(100, 101, 0), 'discount');
});

t('negative purchase values blocked', () => {
  thr(() => E.netPurchase(-10), 'negative');
  thr(() => E.netPurchase(100, -5), 'negative');
});

t('zero purchase quantity blocked', () => {
  thr(() => E.unitCost(100, 0), 'positive');
});

// 3. Unit conversions
t('kg to g', () => {
  eq(E.toBase(10, 'kg', 'g').toString(), '10000');
});

t('liter to ml', () => {
  eq(E.toBase(2, 'l', 'ml').toString(), '2000');
});

t('weight to volume requires density', () => {
  thr(() => E.toBase(1, 'kg', 'ml'), 'density');
});

t('weight to volume with density', () => {
  eq(E.toBase(1, 'kg', 'ml', '1.2').toFixed(3), '833.333');
});

t('carton requires item conversion factor', () => {
  thr(() => E.toBase(1, 'carton', 'pc'), 'conversion factor');
});

t('carton of 12 pieces', () => {
  eq(E.toBase(2, 'carton', 'pc', undefined, 12).toString(), '24');
});

t('carton conversion to grams', () => {
  eq(E.toBase(2, 'carton', 'g', undefined, 5000).toString(), '10000');
});

t('invalid kg to piece conversion blocked', () => {
  thr(() => E.toBase(1, 'kg', 'pc'), 'invalid');
});

// 4. Yield and waste
t('yield 7kg from 10kg = 70%', () => {
  eq(E.yieldPct(7, 10).toFixed(2), '70.00');
});

t('edible cost RM30 / 70% = RM42.86', () => {
  eq(E.edibleCost(30, 70).toFixed(2), '42.86');
});

t('yield over 100% blocked', () => {
  thr(() => E.yieldPct(11, 10), 'exceeds');
});

t('zero yield blocked', () => {
  thr(() => E.edibleCost(10, 0), 'positive');
});

t('cooking yield 3.5kg from 5kg = 70%', () => {
  eq(E.cookingYield('3.5', 5).toFixed(2), '70.00');
});

t('cooked weight over raw weight blocked', () => {
  thr(() => E.cookingYield(6, 5), 'exceeds');
});

// 5. Food cost and profit
t('food cost 5 / 20 = 25%', () => {
  eq(E.foodCostPct(5, 20).toFixed(2), '25.00');
});

t('suggested price cost 5 target 25% = RM20', () => {
  eq(E.suggestedPrice(5, 25).toFixed(2), '20.00');
});

t('suggested price cost 8 target 28% = RM28.57', () => {
  eq(E.suggestedPrice(8, 28).toFixed(2), '28.57');
});

t('zero selling price blocked', () => {
  thr(() => E.foodCostPct(5, 0), 'positive');
});

t('gross profit RM28.57 - RM8 = RM20.57', () => {
  eq(E.grossProfit('28.57', 8).toFixed(2), '20.57');
});

// 6. Weighted average cost
t('WAC 10kg RM100 + 10kg RM140 = RM12/kg', () => {
  eq(E.wac(10, 100, 10, 140).toFixed(2), '12.00');
});

t('WAC 10kg RM100 + 5kg RM80 = RM12/kg', () => {
  eq(E.wac(10, 100, 5, 80).toFixed(2), '12.00');
});

t('WAC zero total quantity blocked', () => {
  thr(() => E.wac(0, 0, 0, 0), 'no quantity');
});

// 7. Recipes
t('basic recipe cost', () => {
  const recipes = {
    chicken: {
      yield: 1,
      lines: [{ item: 'chicken', qty: 0.2 }]
    }
  };

  const items = {
    chicken: { cost: 15 }
  };

  eq(E.recipeCost('chicken', recipes, items).toFixed(2), '3.00');
});

t('sub-recipe cost includes yield', () => {
  const recipes = {
    sauce: {
      yield: 3,
      lines: [
        { item: 'tomato', qty: 1 },
        { item: 'garlic', qty: 0.5 }
      ]
    },
    dish: {
      yield: 1,
      lines: [
        { sub: 'sauce', qty: 1 }
      ]
    }
  };

  const items = {
    tomato: { cost: 10 },
    garlic: { cost: 20 }
  };

  eq(E.recipeCost('sauce', recipes, items).toFixed(2), '20.00');
  eq(E.recipeCost('dish', recipes, items).toFixed(2), '6.67');
});

t('recipe scaling to requested output', () => {
  const recipes = {
    sauce: {
      yield: 3,
      lines: [
        { item: 'tomato', qty: 1 },
        { item: 'garlic', qty: 0.5 }
      ]
    }
  };

  const result = E.explode('sauce', 6, recipes);

  eq(result.tomato.toFixed(2), '2.00');
  eq(result.garlic.toFixed(2), '1.00');
});

t('nested sub-recipes expand correctly', () => {
  const recipes = {
    sauce: {
      yield: 2,
      lines: [{ item: 'tomato', qty: 4 }]
    },
    meal: {
      yield: 1,
      lines: [{ sub: 'sauce', qty: 1 }]
    }
  };

  const result = E.explode('meal', 1, recipes);
  eq(result.tomato.toFixed(2), '2.00');
});

t('missing recipe blocked', () => {
  thr(() => E.recipeCost('missing', {}, {}), 'recipe');
});

t('missing ingredient blocked', () => {
  const recipes = {
    dish: {
      yield: 1,
      lines: [{ item: 'missing', qty: 1 }]
    }
  };

  thr(() => E.recipeCost('dish', recipes, {}), 'ingredient');
});

t('negative recipe quantity blocked', () => {
  const recipes = {
    dish: {
      yield: 1,
      lines: [{ item: 'chicken', qty: -1 }]
    }
  };

  thr(() => E.recipeCost('dish', recipes, {
    chicken: { cost: 10 }
  }), 'negative');
});

t('recipe cycle detected', () => {
  const recipes = {
    a: { yield: 1, lines: [{ sub: 'b', qty: 1 }] },
    b: { yield: 1, lines: [{ sub: 'a', qty: 1 }] }
  };

  thr(() => E.recipeCost('a', recipes, {}), 'cycle');
});

// 8. Historical snapshot behavior at engine level
t('old recipe cost snapshot remains unchanged', () => {
  const items = { a: { cost: n(10) } };

  const recipes = {
    dish: {
      yield: 1,
      lines: [{ item: 'a', qty: 1 }]
    }
  };

  const snapshot = E.recipeCost('dish', recipes, items).toFixed(2);

  items.a.cost = n(12);

  eq(E.recipeCost('dish', recipes, items).toFixed(2), '12.00');
  eq(snapshot, '10.00');
});

// 9. Summary
console.log('\n' + pass + ' passed, ' + fail + ' failed');

if (fail > 0) {
  process.exit(1);
}
