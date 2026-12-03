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
const MASS={mg:'0.001',g:'1',kg:'1000'},VOL={ml:'1',l:'1000'},COUNT=['piece','pc','pack','carton','bottle','box'];
// convert to base unit (g, ml or pc). weight<->volume needs density (g per ml).
function toBase(qty,unit,baseKind,density){const q=n(qty);
  if(unit in MASS){if(baseKind=='g')return q.mul(MASS[unit]);if(baseKind=='ml'){if(!density)throw new Error('density required');return q.mul(MASS[unit]).div(density)}}
  if(unit in VOL){if(baseKind=='ml')return q.mul(VOL[unit]);if(baseKind=='g'){if(!density)throw new Error('density required');return q.mul(VOL[unit]).mul(density)}}
  if(COUNT.includes(unit)&&baseKind=='pc')return q;
  throw new Error(`invalid conversion ${unit} -> ${baseKind}`)}
const netPurchase=(price,disc=0,extra=0,tax=0)=>n(price).sub(disc).add(extra).add(tax);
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
function recipeCost(id,R,items,depth=0){if(depth>5)throw new Error('sub-recipe cycle');let c=n(0);
  for(const l of R[id].lines){c=l.sub?c.add(recipeCost(l.sub,R,items,depth+1).div(R[l.sub].yield).mul(l.qty)):c.add(n(l.qty).mul(items[l.item].cost))}return c}
function explode(id,qty,R,acc={},depth=0,perBatch=1){if(depth>5)throw new Error('sub-recipe cycle');const scale=n(qty);
  for(const l of R[id].lines){const q=n(l.qty).mul(scale);if(l.sub)explode(l.sub,q.div(R[l.sub].yield),R,acc,depth+1);else acc[l.item]=(acc[l.item]?acc[l.item]:n(0)).add(q)}return acc}
module.exports={N,n,toBase,netPurchase,unitCost,yieldPct,edibleCost,cookingYield,cookedUnitCost,foodCostPct,suggestedPrice,grossProfit,wac,recipeCost,explode};
