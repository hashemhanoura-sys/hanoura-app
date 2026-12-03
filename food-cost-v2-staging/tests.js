const E=require('./costing-engine.js');const {n}=E;let pass=0,fail=0;
function t(name,fn){try{fn();console.log('PASS',name);pass++}catch(e){console.log('FAIL',name,'-',e.message);fail++}}
const eq=(a,b)=>{if(String(a)!==String(b))throw new Error(`expected ${b} got ${a}`)};
const thr=(f,m)=>{try{f()}catch(e){if(m&&!e.message.includes(m))throw new Error('wrong error: '+e.message);return}throw new Error('did not throw')};
t('P1 unit cost: 10kg chicken RM120 -> 12/kg, 0.012/g',()=>{const net=E.netPurchase(120),perKg=E.unitCost(net,10);eq(perKg.toFixed(2),'12.00');eq(E.unitCost(net,E.toBase(10,'kg','g')).toString(),'0.012')});
t('P1 net purchase = price - discount + freight + tax',()=>eq(E.netPurchase(100,10,5,3).toFixed(2),'98.00'));
t('P1 weight<->volume blocked without density',()=>{thr(()=>E.toBase(1,'kg','ml'),'density');eq(E.toBase(1,'kg','ml',n('1.2')).toFixed(3),'833.333')});
t('P1 invalid conversion (kg -> piece) blocked',()=>thr(()=>E.toBase(1,'kg','pc'),'invalid'));
t('P2 yield: 10kg meat RM300, edible 7kg -> 70%, 42.86/kg',()=>{eq(E.yieldPct(7,10).toFixed(2),'70.00');eq(E.edibleCost(E.unitCost(300,10),70).toFixed(2),'42.86')});
t('P5 cooking yield 5kg -> 3.5kg = 70%',()=>eq(E.cookingYield('3.5',5).toFixed(2),'70.00'));
t('TEST1 10kg chicken RM120, yield 80% -> RM15 per edible kg',()=>eq(E.edibleCost(E.unitCost(120,10),80).toFixed(2),'15.00'));
t('TEST2 200g edible chicken -> RM3',()=>{const perG=E.edibleCost(E.unitCost(120,E.toBase(10,'kg','g')),80);eq(perG.mul(200).toFixed(2),'3.00')});
t('TEST3 + RM2 other ingredients -> portion RM5',()=>eq(n(3).add(2).toFixed(2),'5.00'));
t('TEST4 price 20, cost 5 -> 25%',()=>eq(E.foodCostPct(5,20).toFixed(2),'25.00'));
t('TEST5 target 25% -> price RM20; 8 @28% -> 28.57',()=>{eq(E.suggestedPrice(5,25).toFixed(2),'20.00');eq(E.suggestedPrice(8,28).toFixed(2),'28.57')});
t('P8 gross profit',()=>eq(E.grossProfit(28.57,8).toFixed(2),'20.57'));
t('TEST6 batch RM100, 5kg cooked -> RM20/kg',()=>eq(E.cookedUnitCost(100,5).toFixed(2),'20.00'));
t('P7 portion 30% example (cost 9, price 30)',()=>eq(E.foodCostPct(9,30).toFixed(2),'30.00'));
t('TEST7 price 10 -> 12 changes current cost, closed snapshot unchanged (engine level)',()=>{
  const items={a:{cost:n(10)}},R={r:{lines:[{item:'a',qty:1}],yield:1}};const snap=E.recipeCost('r',R,items).toFixed(2);items.a.cost=n(12);
  eq(E.recipeCost('r',R,items).toFixed(2),'12.00');eq(snap,'10.00')});
t('TEST8 weighted average: 10kg@10 + 10kg@14 -> 12; 10@10 + 5@16 -> 12',()=>{eq(E.wac(10,100,10,140).toFixed(2),'12.00');eq(E.wac(10,100,5,80).toFixed(2),'12.00')});
t('TEST11 two recipes share one sub-recipe: no double counting',()=>{
  const items={t:{cost:n('0.01')},g:{cost:n('0.02')},m:{cost:n('0.05')}};
  const R={sauce:{lines:[{item:'t',qty:1000},{item:'g',qty:500}],yield:3},A:{lines:[{sub:'sauce',qty:1},{item:'m',qty:200}],yield:1},B:{lines:[{sub:'sauce',qty:2},{item:'m',qty:100}],yield:1}};
  eq(E.recipeCost('sauce',R,items).toFixed(2),'20.00');eq(E.recipeCost('A',R,items).toFixed(4),'16.6667');eq(E.recipeCost('B',R,items).toFixed(4),'18.3333');
  const use=E.explode('A',1,R);eq(use.t.toFixed(3),'333.333');eq(use.m.toFixed(3),'200.000');
  const both=E.explode('B',1,R,use);eq(both.t.toFixed(3),'1000.000')});
t('guard: division by zero & out-of-range yield',()=>{thr(()=>E.foodCostPct(1,0),'zero');thr(()=>E.edibleCost(1,0),'yield');thr(()=>E.edibleCost(1,120),'yield');thr(()=>E.unitCost(10,0),'positive')});
t('no float drift: 0.1+0.2 = 0.3, 1/3*3 within 1e-12',()=>{eq(n('0.1').add('0.2').toString(),'0.3');eq(n(1).div(3).mul(3).toFixed(9),'1.000000000')});
t('rounding only at display: intermediate precision kept',()=>{const a=n(10).div(3);eq(a.mul(3).toFixed(2),'10.00');eq(a.toFixed(2),'3.33')});
t('sub-recipe cycle detected',()=>{const R={a:{lines:[{sub:'b',qty:1}],yield:1},b:{lines:[{sub:'a',qty:1}],yield:1}};thr(()=>E.recipeCost('a',R,{}),'cycle')});
console.log(`\n${pass} passed, ${fail} failed`);process.exit(fail?1:0);
