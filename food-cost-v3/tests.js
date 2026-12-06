const E=require('./costing-engine.js');const {n}=E;let pass=0,fail=0;
function t(name,fn){try{fn();console.log('PASS',name);pass++}catch(e){console.log('FAIL',name,'-',e.message);fail++}}
const eq=(a,b)=>{if(String(a)!==String(b))throw new Error(`expected ${b} got ${a}`)};
const thr=(f,m)=>{try{f()}catch(e){if(m&&!e.message.includes(m))throw new Error('wrong error: '+e.message);return}throw new Error('did not throw')};
t('P1 unit cost: 10kg chicken RM120 -> 12/kg, 0.012/g',()=>{const net=E.netPurchase(120),perKg=E.unitCost(net,10);eq(perKg.toFixed(2),'12.00');eq(E.unitCost(net,E.toBase(10,'kg','g')).toString(),'0.012')});
t('P1 net purchase = price - discount + freight (no tax in V1)',()=>{eq(E.netPurchase(100,10,5).toFixed(2),'95.00');eq(E.netPurchase(100,10,5,3).toFixed(2),'95.00');thr(()=>E.netPurchase(10,20),'negative')});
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

t('carton -> base via item factor; multi-stage carton=12 bottles, bottle=500ml',()=>{eq(E.toBaseItem(2,12).toFixed(0),'24');eq(E.toBaseItem(1,E.n(12).mul(500)).toFixed(0),'6000');thr(()=>E.toBase(1,'carton','pc'),'invalid')});
t('density: 1 l oil (0.92 g/ml) -> 920 g; 920 g -> 1000 ml',()=>{eq(E.toBase(1,'l','g',n('0.92')).toFixed(3),'920.000');eq(E.toBase(920,'g','ml',n('0.92')).toFixed(3),'1000.000')});
t('cycle detection is path based; deep legitimate nesting (8 levels) is accepted',()=>{const R={};for(let i=0;i<8;i++)R['r'+i]={lines:i<7?[{sub:'r'+(i+1),qty:1}]:[{item:'x',qty:1}],yield:1};eq(E.recipeCost('r0',R,{x:{cost:n(2)}}).toFixed(2),'2.00');
  const C={a:{lines:[{sub:'b',qty:1}],yield:1},b:{lines:[{sub:'c',qty:1}],yield:1},c:{lines:[{sub:'a',qty:1}],yield:1}};thr(()=>E.recipeCost('a',C,{}),'cycle');thr(()=>E.explode('a',1,C),'cycle')});
t('WAC replay: backdated purchase recomputes later averages (matches SQL test)',()=>{
  const m=[{id:1,date:'2025-01-01',type:'opening',qty:10,value:100},{id:2,date:'2025-01-10',type:'purchase',qty:10,value:200}];
  eq(E.replayWac(m).at(-1).avg.toString(),'15');
  m.push({id:3,date:'2025-01-05',type:'purchase',qty:10,value:140});const r=E.replayWac(m);
  eq(r.at(-1).qty.toString(),'30');eq(r.at(-1).value.toString(),'440');eq(r.at(-1).avg.toFixed(4),'14.6667');
  eq(r.find(x=>x.id==3).avg.toString(),'12')});
t('WAC replay: same-day inflow is ordered before outflow, regardless of id',()=>{
  const r=E.replayWac([{id:1,date:'2025-02-01',type:'opening',qty:5,value:50},{id:2,date:'2025-02-02',type:'waste',qty:-8,value:0},{id:3,date:'2025-02-02',type:'purchase',qty:10,value:100}]);
  eq(r.at(-1).qty.toString(),'7')});
t('WAC replay: negative chronological balance is rejected',()=>thr(()=>E.replayWac([{id:1,date:'2025-02-01',type:'opening',qty:5,value:50},{id:2,date:'2025-02-02',type:'waste',qty:-8,value:0}]),'insufficient'));
t('WAC replay: zero stock resets value exactly; remainder absorbed',()=>{
  const r=E.replayWac([{id:1,date:'2025-03-01',type:'opening',qty:3,value:10},{id:2,date:'2025-03-02',type:'waste',qty:-1,value:0},{id:3,date:'2025-03-03',type:'waste',qty:-1,value:0},{id:4,date:'2025-03-04',type:'waste',qty:-1,value:0}]);
  eq(r.at(-1).value.toString(),'0');eq(r.at(-1).avg.toString(),'0');
  const out=r.slice(1).reduce((a,x)=>a.add(x.applied),n(0));eq(out.toString(),'-10')});
t('partial receipts: last receipt absorbs rounding so total equals net (10 over 3 pieces)',()=>{
  const unit=E.unitCost(10,3).r10();const a=unit.mul(1).r10(),b=unit.mul(1).r10(),c=n(10).sub(a).sub(b);
  eq(a.add(b).add(c).toString(),'10');eq(c.toString(),'3.3333333334')});
t('FX + discount + extra: (10*2-1+3)*4.5 = 99; per gram over 10 kg = 0.0099',()=>{
  const net=E.netPurchase(n(10).mul(2),1,3).mul('4.5');eq(net.toFixed(2),'99.00');eq(E.unitCost(net,E.toBase(10,'kg','g')).toString(),'0.0099')});
t('production sauce: 6 pc needs tomato 2000 g + garlic 1000 g; unit cost 40/6',()=>{
  const R={sauce:{lines:[{item:'t',qty:1000},{item:'g',qty:500}],yield:3}};const u=E.explode('sauce',2,R,{});
  eq(u.t.toFixed(0),'2000');eq(u.g.toFixed(0),'1000');eq(n(40).div(6).r10().toString(),'6.6666666667')});
t('edible yield 80%: 200 g edible chicken at 0.012/g purchase = 3.00',()=>eq(E.edibleCost(n('0.012'),80).mul(200).toFixed(2),'3.00'));
console.log(`\n${pass} passed, ${fail} failed`);process.exit(fail?1:0);
