// Hanoura Food Cost engine: exact decimal arithmetic (BigInt, scale 1e12), no floating point.
const SC=12n,S=10n**SC;
class N{
  constructor(v){this.v=v}
  static of(x){if(x instanceof N)return x;let s=String(x).trim(),neg=s[0]=='-';if(neg||s[0]=='+')s=s.slice(1);
    if(!/^\d+(\.\d+)?$/.test(s))throw new Error('invalid number: '+x);const[i,f='']=s.split('.');
    const v=BigInt(i)*S+BigInt((f+'0'.repeat(12)).slice(0,12));return new N(neg?-v:v)}
  add(o){return new N(this.v+N.of(o).v)} sub(o){return new N(this.v-N.of(o).v)}
  mul(o){return new N(rd(this.v*N.of(o).v,S))}
  div(o){o=N.of(o);if(o.v==0n)throw new Error('division by zero');return new N(rd(this.v*S,o.v))}
  cmp(o){const d=this.v-N.of(o).v;return d<0n?-1:d>0n?1:0}
  lt(o){return this.cmp(o)<0} gt(o){return this.cmp(o)>0}
  toFixed(d=2){const p=10n**(SC-BigInt(d));let q=rd(this.v,p);const neg=q<0n;if(neg)q=-q;const sc=10n**BigInt(d);
    const i=q/sc,f=(q%sc).toString().padStart(d,'0');return (neg?'-':'')+i+(d?'.'+f:'')}
  toString(){return this.toFixed(12).replace(/0+$/,'').replace(/\.$/,'')}
}
function rd(a,b){const q=a/b,r=a%b;if(r==0n)return q;const twice=(r<0n?-r:r)*2n,ab=b<0n?-b:b;
  if(twice>=ab)return (a<0n)!=(b<0n)?q-1n:q+1n;return q}
const n=N.of;
const MASS={mg:'0.001',g:'1',kg:'1000'},VOL={ml:'1',l:'1000'},COUNT=['piece','pc'];
// convert to base unit (g, ml or pc). weight<->volume needs density (g per ml).
function toBase(qty,unit,baseKind,density){const q=n(qty);
  if(unit in MASS){if(baseKind=='g')return q.mul(MASS[unit]);if(baseKind=='ml'){if(!density)throw new Error('density required');return q.mul(MASS[unit]).div(density)}}
  if(unit in VOL){if(baseKind=='ml')return q.mul(VOL[unit]);if(baseKind=='g'){if(!density)throw new Error('density required');return q.mul(VOL[unit]).mul(density)}}
  if(COUNT.includes(unit)&&baseKind=='pc')return q;
  throw new Error(`invalid conversion ${unit} -> ${baseKind}`)}
// V1 decision: sales tax is never part of item cost.
const netPurchase=(price,disc=0,extra=0)=>{const net=n(price).sub(disc).add(extra);if(net.lt(0))throw new Error('net cost cannot be negative');return net};
const unitCost=(net,qty)=>{if(!n(qty).gt(0))throw new Error('quantity must be positive');return n(net).div(qty)};
const yieldPct=(edible,purchased)=>n(edible).div(purchased).mul(100);
const edibleCost=(cost,yPct)=>{if(!n(yPct).gt(0)||n(yPct).gt(100))throw new Error('yield out of range');return n(cost).div(n(yPct).div(100))};
const cookingYield=(cooked,raw)=>n(cooked).div(raw).mul(100);
const cookedUnitCost=(batchCost,cookedWeight)=>n(batchCost).div(cookedWeight);
const foodCostPct=(cost,price)=>n(cost).div(price).mul(100);
const suggestedPrice=(cost,target)=>n(cost).div(n(target).div(100));
const grossProfit=(price,cost)=>n(price).sub(cost);
const wac=(prevQty,prevVal,newQty,newVal)=>{const q=n(prevQty).add(newQty);if(!q.gt(0))throw new Error('no quantity');return n(prevVal).add(newVal).div(q)};
// recipes: {id:{lines:[{item,qty}|{sub,qty}],yield:qty-of-sub-output,portions}} ; items:{id:{cost}}
function recipeCost(id,R,items,path=[]){if(path.includes(id))throw new Error('sub-recipe cycle');if(path.length>25)throw new Error('sub-recipe nesting too deep');let c=n(0);const p=path.concat(id);
  for(const l of R[id].lines){c=l.sub?c.add(recipeCost(l.sub,R,items,p).div(R[l.sub].yield).mul(l.qty)):c.add(n(l.qty).mul(items[l.item].cost))}return c}
function explode(id,qty,R,acc={},path=[]){if(path.includes(id))throw new Error('sub-recipe cycle');const scale=n(qty),p=path.concat(id);
  for(const l of R[id].lines){const q=n(l.qty).mul(scale);if(l.sub)explode(l.sub,q.div(R[l.sub].yield),R,acc,p);else acc[l.item]=(acc[l.item]?acc[l.item]:n(0)).add(q)}return acc}
// item-specific unit factor (e.g. carton = 12 bottles = 6000 ml): qty * factor_to_base
const toBaseItem=(qty,factor)=>{if(!n(factor).gt(0))throw new Error('factor must be positive');return n(qty).mul(factor)};
// round to 10 decimals, matching the SQL numeric(24,10) storage rule
N.prototype.r10=function(){return new N(rd(this.v,100n)*100n)};
// Oracle for fc3_replay_item. Order: date, rank (opening 0, inflow 1, outflow 2, stock_count 3), id.
// Inflows use their recorded value; outflows use the running average; the outflow that empties the stock absorbs the remainder.
function replayWac(movs){const rank=m=>m.type=='opening'?0:m.type=='stock_count'?3:n(m.qty).gt(0)?1:2;
  const L=[...movs].sort((a,b)=>a.date<b.date?-1:a.date>b.date?1:rank(a)-rank(b)||a.id-b.id);
  let q=n(0),v=n(0),out=[];
  for(const m of L){const mq=n(m.qty);let ap;
    if(mq.gt(0)){ap=n(m.value);q=q.add(mq);v=v.add(ap)}
    else{if(q.add(mq).lt(0))throw new Error('insufficient stock on '+m.date);
      ap=q.add(mq).cmp(0)==0?n(0).sub(v):n(0).sub(n(0).sub(mq).mul(v).div(q).r10());q=q.add(mq);v=v.add(ap)}
    out.push({id:m.id,qty:q,value:v,avg:q.cmp(0)==0?n(0):v.div(q).r10(),applied:ap})}
  return out}
module.exports={N,n,toBase,toBaseItem,replayWac,netPurchase,unitCost,yieldPct,edibleCost,cookingYield,cookedUnitCost,foodCostPct,suggestedPrice,grossProfit,wac,recipeCost,explode};
