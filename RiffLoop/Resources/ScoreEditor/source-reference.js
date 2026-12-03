'use strict';

class GuitarSourceReference {
  // Match written bars in order. Only accept a source when every optimal alignment
  // places this GP bar there. Rests inserted during GP export have no attack.
  static matchGPBars(gp, draft) {
    if(!draft?.bars?.length || draft.bars.length>512 || gp.bars.length>512 ||
       gp.capo!==draft.capo || JSON.stringify(gp.tuning)!==JSON.stringify(draft.tuning))return [];
    this.indexLegacyBars(draft.bars);
    const signature=bar=>{
      const notes=bar.beats.map(b=>b.notes.map(n=>n.string+':'+(n.effects?.isDead?'X':n.fret)).sort().join(','));
      const attacks=notes.filter(Boolean);
      return {attacks,pitches:attacks.join('|'),rhythm:bar.beats.map((b,i)=>
        [notes[i],b.duration,b.dots,b.tupletNumerator,b.tupletDenominator].join('/')).join('|')};
    };
    const a=gp.bars.map(signature),b=draft.bars.map(signature),rows=a.length,cols=b.length;
    const table=()=>Array.from({length:rows+1},()=>new Uint16Array(cols+1));
    const before=table(),after=table(),weight=table();
    for(let i=0;i<rows;i++)for(let j=0;j<cols;j++){
      if(a[i].pitches && a[i].pitches===b[j].pitches)weight[i][j]=a[i].rhythm===b[j].rhythm?4:3;
      before[i+1][j+1]=Math.max(before[i][j+1],before[i+1][j],before[i][j]+weight[i][j]);
    }
    for(let i=rows-1;i>=0;i--)for(let j=cols-1;j>=0;j--)
      after[i][j]=Math.max(after[i+1][j],after[i][j+1],after[i+1][j+1]+weight[i][j]);
    const best=before[rows][cols],matches=Array(rows).fill(null);
    for(let i=0;i<rows;i++){
      let only=null;
      for(let j=0;j<=cols;j++){
        if(before[i][j]+after[i+1][j]===best){only=null;break;}
        if(j<cols && weight[i][j] && before[i][j]+weight[i][j]+after[i+1][j+1]===best){
          if(only!==null){only=null;break;}
          only=j;
        }
      }
      matches[i]=only;
    }
    // One changed chord/fret can be located between two certain neighbours.
    // Never interpolate across inserted, empty or ambiguous repeated bars.
    for(let i=1;i<rows-1;i++){
      if(matches[i]!==null || matches[i-1]===null || matches[i+1]!==matches[i-1]+2)continue;
      const j=matches[i-1]+1,x=a[i].attacks,y=b[j].attacks;
      if(x.length>=4 && x.length===y.length && x.filter((v,k)=>v!==y[k]).length===1)matches[i]=j;
    }
    return matches.map(j=>j===null?null:draft.bars[j].source??null);
  }

  static frameKey(source) {
    const r = source?.region;
    return r ? JSON.stringify([source.name,source.digest,source.page,r.id,r.x,r.y,r.width,r.height,source.referenceTop]) : null;
  }

  // Keep the old bar's ordinal attached to it through copies, edits and undo.
  static indexLegacyBars(bars) {
    const groups = new Map();
    for (const {source} of bars) {
      if (!source?.region) continue;
      const key = this.frameKey(source);
      if (!groups.has(key)) groups.set(key, []);
      groups.get(key).push(source);
    }
    for (const group of groups.values()) {
      if (group.some(s => s.measureLine || s.legacyBarIndex != null)) continue;
      group.forEach((s, i) => { s.legacyBarIndex = i; s.legacyBarCount = group.length; });
    }
  }

  constructor(request, display) {
    this.request = request;
    this.display = display;
    this.open = false;
    this.token = 0;
    this.key = undefined;
  }

  setOpen(open, source) {
    this.open = open;
    this.key = undefined;
    if (open) this.follow(source);
    else {
      this.frame = null;
      this.source = null;
      this.request('cancelSource', {token: ++this.token});
      this.display({open: false});
    }
  }

  follow(source) {
    if (!this.open) return;
    const key = GuitarSourceReference.frameKey(source);
    this.source = source;
    if (key === this.key) {
      if (this.frame) this.showMeasure();
      return;
    }
    this.key = key;
    this.frame = null;
    const token = ++this.token;
    if (!key) {
      this.request('cancelSource', {token});
      this.display({open: true, label: '此小节没有对应原图'});
      return;
    }
    this.display({open: true, label: '正在读取第 ' + (source.page + 1) + ' 页原图…'});
    this.request('source', {token, source});
  }

  receive(result) {
    if (!this.open || result.token !== this.token) return;
    this.frame = result;
    this.showMeasure();
    if (!result.image) this.key = undefined; // Allow another attempt on the next edit.
  }

  showMeasure() {
    const {measureLine, legacyBarIndex, legacyBarCount} = this.source;
    const f = this.frame;
    const line = measureLine ? [measureLine.x1,measureLine.y1,measureLine.x2,measureLine.y2] :
      f.legacyLines?.length === legacyBarCount ? f.legacyLines?.[legacyBarIndex] : null;
    this.display({...f, open: true, line});
  }
}
if (typeof module !== 'undefined' && module.exports) module.exports = GuitarSourceReference;
