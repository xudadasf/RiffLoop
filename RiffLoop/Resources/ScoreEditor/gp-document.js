'use strict';
// Edit a single six-string voice in an existing GP7/8 archive. Other voices keep
// their original XML references. GP often shares a Beat or Note across measures.
const GuitarGP=(()=>{
  const child=(el,tag)=>Array.from(el?.children||[]).find(n=>n.tagName===tag);
  const ids=el=>el?.textContent.trim().split(/\s+/).filter(Boolean)||[];
  function setText(el,tag,value){
    let n=child(el,tag);
    if(!value){n?.remove();return;}
    if(!n){n=el.ownerDocument.createElement(tag);el.append(n);}
    n.textContent=value;
  }
  function xmlTables(text){
    const doc=new DOMParser().parseFromString(text,'application/xml'),root=doc.documentElement;
    if(root.tagName!=='GPIF'||doc.doctype)throw Error('GP 谱面结构无法读取。');
    const master=[...child(root,'MasterBars').children];
    const tables={};
    for(const type of ['Bar','Voice','Beat','Note','Rhythm','Track']){
      const parent=child(root,type==='Bar'?'Bars':type+'s'),items=new Map(),copies=new Map();let next=0;
      for(const n of parent.children){
        const id=n.getAttribute('id'),number=Number(id);
        if(!id)throw Error('GP 对象编号无效。');
        if(items.has(id))throw Error('GP 对象编号重复。');
        items.set(id,n);if(Number.isSafeInteger(number))next=Math.max(next,number+1);
      }
      tables[type]={get:id=>items.get(String(id)),add:(node,original)=>{
        if(!Number.isSafeInteger(next))throw Error('GP 对象编号超出范围。');
        const copy=doc.importNode(node,true),id=String(next++);copy.setAttribute('id',id);parent.append(copy);items.set(id,copy);
        if(original)copies.set(id,original.getAttribute('id'));
        return copy;
      },copies,items};
    }
    function barAt(i,slot){return tables.Bar.get(ids(child(master[i],'Bars'))[slot]);}
    function voiceAt(i,slot,v){return tables.Voice.get(ids(child(barAt(i,slot),'Voices'))[v]);}
    // After all copies have been resolved, an exclusively replaced record can
    // keep its original ID. Shared records and unrelated extensions stay intact.
    function reuseOriginalIds(){
      function reuse(type,parents,tag,attribute){
        const {copies,items}=tables[type];if(!copies.size)return;
        const fields=[],used=new Set();
        for(const parent of parents){
          const field=child(parent,tag);if(!field)continue;
          const values=attribute?[field.getAttribute(attribute)]:ids(field);
          fields.push([field,values]);for(const id of values)used.add(id);
        }
        const remap=new Map();
        for(const [copiedId,originalId] of copies){
          if(!used.has(copiedId)||used.has(originalId))continue;
          const copy=items.get(copiedId);
          copy.setAttribute('id',originalId);items.get(originalId).replaceWith(copy);
          items.delete(copiedId);items.set(originalId,copy);used.add(originalId);remap.set(copiedId,originalId);
        }
        if(!remap.size)return;
        for(const [field,values] of fields){
          if(!values.some(id=>remap.has(id)))continue;
          if(attribute)field.setAttribute(attribute,remap.get(values[0]));
          else field.textContent=values.map(id=>remap.get(id)??id).join(' ');
        }
      }
      reuse('Bar',master,'Bars');
      reuse('Voice',tables.Bar.items.values(),'Voices');
      reuse('Beat',tables.Voice.items.values(),'Beats');
      reuse('Note',tables.Beat.items.values(),'Notes');
      reuse('Rhythm',tables.Beat.items.values(),'Rhythm','ref');
    }
    return {doc,root,master,...tables,barAt,voiceAt,reuseOriginalIds};
  }
  function noteByString(t,beat){
    return new Map(ids(child(beat,'Notes')).map(id=>{
      const n=t.Note.get(id),p=n.querySelector('Property[name="String"] > String');return [Number(p?.textContent),n];
    }));
  }
  const key=n=>n.tagName+'|'+(n.getAttribute('name')??(n.tagName==='XProperty'?n.getAttribute('id'):'')??'');
  function merge(dest,old,next,skip=[]){
    // Apply only differences between canonical representations. Retain foreign
    // properties, original spellings, XML extensions and untouched children.
    if(old.isEqualNode(next))return;
    for(const a of new Set([...old.getAttributeNames(),...next.getAttributeNames()])){
      if(a==='id'||old.getAttribute(a)===next.getAttribute(a))continue;
      if(next.hasAttribute(a))dest.setAttribute(a,next.getAttribute(a));else dest.removeAttribute(a);
    }
    if(!old.children.length&&!next.children.length){if(old.textContent!==next.textContent)dest.textContent=next.textContent;return;}
    const children=n=>new Map([...n.children].filter(x=>!skip.includes(x.tagName)).map(x=>[key(x),x]));
    const a=children(old),b=children(next),original=children(dest);
    for(const k of new Set([...a.keys(),...b.keys()])){
      const x=a.get(k),y=b.get(k),z=original.get(k);
      if(x&&y&&x.isEqualNode(y))continue;
      if(!y)z?.remove();
      else if(!z)dest.append(dest.ownerDocument.importNode(y,true));
      else if(!x)z.replaceWith(dest.ownerDocument.importNode(y,true));
      else merge(z,x,y);
    }
  }
  function draftFrom(score,track,staff,voice,schema){
    function effects(item,scope){
      const result={};
      for(const spec of schema.filter(s=>s.scope===scope&&s.id!=='sustainPedal')){
        let v=item[spec.id];
        if(v==null)continue;
        if(spec.kind==='toggle')v=Number(v);
        if(spec.id==='trillValue'&&v>=0)v=item.trillFret;
        // GP serializes the derived touch node. Leave it implicit so a later
        // fret edit also changes the pitch. Keep an independently chosen node.
        if(spec.id==='harmonicValue'&&item.harmonicType===1&&v===item.fret)continue;
        if(v===(spec.default??0)||spec.id==='trillSpeed'&&!item.isTrill)continue;
        result[spec.id]=v;
      }return result;
    }
    const points=ps=>(ps||[]).map(({offset,value})=>({offset,value}));
    const bars=staff.bars.map((bar,i)=>{
      const mb=bar.masterBar,v=bar.voices[voice];
      const beats=(v?.beats||[]).map((b,j)=>{
        const d={...GuitarEdit.beat(b.duration),origin:[i,j],dots:b.dots,tupletNumerator:b.hasTuplet?b.tupletNumerator:1,
          tupletDenominator:b.hasTuplet?b.tupletDenominator:1,effects:effects(b,'beat'),whammy:points(b.whammyBarPoints),
          tremolo:b.tremoloSpeed??0,text:b.text||'',notes:b.notes.map(n=>({...GuitarEdit.note(7-n.string,n.fret),effects:effects(n,'note'),bend:points(n.bendPoints)}))};
        const p=bar.sustainPedals.find(p=>p.pedalType!==1&&Math.abs(p.ratioPosition*mb.calculateDuration()-b.displayStart)<1);
        if(p)d.effects.sustainPedal=p.pedalType===0?1:2;
        return d;
      });
      return {...GuitarEdit.bar(),origin:i,numerator:mb.timeSignatureNumerator,denominator:mb.timeSignatureDenominator,
        section:mb.section?.text||'',repeatStart:mb.isRepeatStart,repeatCount:mb.repeatCount,alternateEndings:mb.alternateEndings,
        tempo:mb.tempoAutomations[0]?.value,beats:beats.length?beats:[GuitarEdit.beat(1)]};
    });
    return {version:3,title:score.title||'电吉他',tempo:score.tempo,numerator:bars[0].numerator,denominator:bars[0].denominator,
      tuning:[...staff.stringTuning.tunings].reverse(),capo:staff.capo,program:track.playbackInfo.program,bars};
  }
  function open(bytes,schema){
    const xml=GuitarArchive.xml(bytes),sourceTables=xmlTables(xml);
    const score=alphaTab.importer.ScoreLoader.loadScoreFromBytes(GuitarArchive.forEditor(bytes),new alphaTab.Settings());
    const options=[];let slot=0;
    for(const track of score.tracks)for(const staff of track.staves){
      if(!staff.isPercussion&&staff.stringTuning.tunings.length===6){
        const count=Math.max(...staff.bars.map(b=>b.voices.length));
        for(let v=0;v<count;v++)if(v===0||staff.bars.some(b=>b.voices[v]?.beats.some(x=>!x.isEmpty)))
          options.push({track,staff,voice:v,slot,label:(track.name||'吉他')+' · 声部 '+(v+1)+(track.staves.length>1?' · 谱表 '+(staff.index+1):'')});
      }slot++;
    }
    if(!options.length)throw Error('这份谱没有可编辑的六弦吉他声部。');
    return {bytes,xml,schema,score,options,sourceTables};
  }
  function select(file,option){
    const {track,staff,voice,slot}=option,draft=draftFrom(file.score,track,staff,voice,file.schema),src=file.sourceTables??xmlTables(file.xml);
    GuitarDraftCore.validate(draft,file.schema,false);
    for(const [i,bar] of draft.bars.entries()){
      const refs=ids(child(src.voiceAt(i,slot,voice),'Beats'));
      if(refs.length&&refs.length!==bar.beats.length)throw Error('此声部含暂不能安全定位的节拍。');
    }
    file.sourceTables=null;
    return {file,option,draft};
  }
  const same=(a,b)=>JSON.stringify(a)===JSON.stringify(b);
  function structural(d){return {...d,bars:d.bars.map(b=>({...b,beats:[]}))};}
  function check(session,d){
    const kept=d.bars.filter(b=>b.origin!=null);
    const original=kept.map(b=>session.draft.bars[b.origin]);
    if(!d.bars.length||kept.some((b,i)=>!original[i]||(i&&b.origin<=kept[i-1].origin))||
       !same(structural({...session.draft,bars:original}),structural({...d,bars:kept})))
      throw Error('整谱编辑须保留原有小节的顺序及全局设置。');
  }
  function canonical(d,schema,staff){
    const score=GuitarDraftCore.makeScore(alphaTab,d,schema,false,true,staff);
    const bytes=new alphaTab.exporter.Gp7Exporter().export(score,new alphaTab.Settings());
    const tables=xmlTables(GuitarArchive.xml(bytes));
    tables.score=score;
    tables.positions=d.bars.map((bar,i)=>{
      const refs=ids(child(tables.voiceAt(i,0,0),'Beats'));let pos=0;
      return bar.beats.map(b=>GuitarDraftCore.portableBeats(b).map(()=>tables.Beat.get(refs[pos++])));
    });return tables;
  }
  function save(session,d){
    check(session,d);
    const {file,option,draft:base}=session,{slot,voice}=option;
    if(same(base,d))return file.bytes;
    for(const [i,bar] of d.bars.entries()){
      if(bar.beats.some(b=>b.notes.some(n=>n.fret==null&&!n.effects.isDead)))
        throw Error('第 '+(i+1)+' 小节仍有品位待填写，不能保存到 GP。');
    }
    GuitarDraftCore.validateLinks(d.bars.flatMap(b=>b.beats));
    const src=xmlTables(file.xml),old=canonical(base,file.schema,option.staff),fresh=canonical(d,file.schema,option.staff);
    // Keep src.master in original order until all beat and paste references resolve.
    const masters=[],positions=[],rhythmCache=new Map(),changed=[];
    for(const [i,bar] of d.bars.entries()){
      if(bar.origin!=null){
        positions[bar.origin]=i;
        masters.push(src.master[bar.origin]);
        continue;
      }
      const master=src.doc.createElement('MasterBar');
      const neighbor=src.master[Math.max(0,positions.length-1)];
      const key=child(neighbor,'Key');
      if(key)master.append(key.cloneNode(true));
      setText(master,'Time',bar.numerator+'/'+bar.denominator);
      const refs=ids(child(neighbor,'Bars')).map((id,index)=>{
        const blank=src.Bar.add(src.doc.createElement('Bar'));
        setText(blank,'Clef',child(src.Bar.get(id),'Clef')?.textContent||'G2');
        const voices=ids(child(src.Bar.get(id),'Voices')).map(()=>'-1');
        // GP readers need a real rest for each voice before the edited one.
        const count=index===slot?voice:1;
        for(let v=0;v<count;v++){
          const rest=src.Beat.add(src.doc.createElement('Beat'));
          const duration=src.Rhythm.add(src.doc.createElement('Rhythm'));
          setText(duration,'NoteValue','Whole');
          const ref=src.doc.createElement('Rhythm');
          ref.setAttribute('ref',duration.getAttribute('id'));rest.append(ref);
          const silent=src.Voice.add(src.doc.createElement('Voice'));
          setText(silent,'Beats',rest.getAttribute('id'));
          voices[v]=silent.getAttribute('id');
        }
        setText(blank,'Voices',voices.join(' '));
        return blank.getAttribute('id');
      });
      setText(master,'Bars',refs.join(' '));
      masters.push(master);
    }
    if(masters.length!==src.master.length||masters.some((m,i)=>m!==src.master[i])){
      for(const n of src.root.querySelectorAll('Automation > Bar')){
        const index=Number(n.textContent);
        // Keep initial playback settings at the start, but move pedal events with their notes.
        const initial=index===0&&Number(child(n.parentNode,'Position')?.textContent||0)===0&&
          child(n.parentNode,'Type')?.textContent!=='SustainPedal';
        if(initial||!src.master[index])continue;
        if(positions[index]==null)n.parentNode.remove();
        else n.textContent=String(positions[index]);
      }
      child(src.root,'MasterBars').replaceChildren(...masters);
    }
    function fingerprint(t,b){
      const clean=n=>{const x=n.cloneNode(true);x.removeAttribute('id');return x;};
      const node=clean(b);
      child(node,'Rhythm').replaceWith(clean(t.Rhythm.get(child(b,'Rhythm').getAttribute('ref'))));
      const notes=child(node,'Notes');
      if(notes)notes.replaceChildren(...ids(notes).map(id=>clean(t.Note.get(id))));
      return new XMLSerializer().serializeToString(node);
    }
    function equalAt(b,i,j){
      if(!b.origin)return false;
      const [bi,bj]=b.origin;
      if(!same(b,base.bars[bi]?.beats[bj]))return false;
      const left=old.positions[bi][bj],right=fresh.positions[i][j];
      return left.length===right.length&&left.every((beat,k)=>fingerprint(old,beat)===fingerprint(fresh,right[k]));
    }
    const rhythm=(t,b)=>t.Rhythm.get(child(b,'Rhythm')?.getAttribute('ref'));
    const rhythmId=(b,original)=>{
      const ref=child(b,'Rhythm').getAttribute('ref');
      if(!rhythmCache.has(ref))rhythmCache.set(ref,src.Rhythm.add(fresh.Rhythm.get(ref),original).getAttribute('id'));
      return rhythmCache.get(ref);
    };
    for(const [i,bar] of d.bars.entries()){
      const unchanged=bar.beats.map((b,j)=>equalAt(b,i,j));
      if(same(bar,base.bars[bar.origin])&&unchanged.every(Boolean))continue;
      const total=b=>b.beats.reduce((s,x)=>s+GuitarDraftCore.ticks(x),0);
      const length=total(bar),expected=bar.numerator*3840/bar.denominator;
      if(Math.abs(length-expected)>.01&&(bar.origin==null||Math.abs(length-total(base.bars[bar.origin]))>.01))throw Error('第 '+(i+1)+' 小节时值未齐，补齐后再保存。');
      const origBar=src.Bar.get(ids(child(masters[i],'Bars'))[slot]),originalVoice=src.voiceAt(bar.origin,slot,voice);
      const vb=bar.origin==null?origBar:src.Bar.add(origBar,origBar),vv=src.Voice.add(originalVoice||src.doc.createElement('Voice'),originalVoice),beatRefs=[];
      for(const [j,b] of bar.beats.entries()){
        const origin=b.origin,prior=origin&&base.bars[origin[0]]?.beats[origin[1]];
        const original=origin&&src.Beat.get(ids(child(src.voiceAt(origin[0],slot,voice),'Beats'))[origin[1]]);
        if(prior&&original&&unchanged[j]){beatRefs.push(original.getAttribute('id'));continue;}
        for(const [k,desired] of fresh.positions[i][j].entries()){
          const older=origin&&old.positions[origin[0]][origin[1]][0];
          const sourceBeat=src.Beat.add(original||desired,original);
          if(original&&older)merge(sourceBeat,older,desired,['Notes','Rhythm']);
          if(!original||!older||!rhythm(old,older).isEqualNode(rhythm(fresh,desired)))
            child(sourceBeat,'Rhythm').setAttribute('ref',rhythmId(desired,original&&rhythm(src,original)));
          const priorNotes=original?noteByString(src,original):new Map(),baseline=older?noteByString(old,older):new Map();
          const notes=[];
          for(const [str,wanted] of noteByString(fresh,desired)){
            const was=baseline.get(str),source=priorNotes.get(str);
            if(was&&source){
              const n=src.Note.add(source,source);merge(n,was,wanted);notes.push(n.getAttribute('id'));
            }else notes.push(src.Note.add(wanted).getAttribute('id'));
          }
          setText(sourceBeat,'Notes',notes.join(' '));beatRefs.push(sourceBeat.getAttribute('id'));
        }
      }
      setText(vv,'Beats',beatRefs.join(' '));
      const vrefs=ids(child(vb,'Voices'));while(vrefs.length<=voice)vrefs.push('-1');vrefs[voice]=vv.getAttribute('id');setText(vb,'Voices',vrefs.join(' '));
      changed.push([i,vb.getAttribute('id')]);
    }
    // Repoint master bars only after resolving all source positions (also used by paste).
    src.master.splice(0,src.master.length,...masters);
    for(const [i,id] of changed){const refs=ids(child(src.master[i],'Bars'));refs[slot]=id;setText(src.master[i],'Bars',refs.join(' '));}
    for(const [i] of changed){
      const pedalTimes=b=>{let offset=0;return b.beats.flatMap(x=>{const pos=offset/(b.numerator*3840/b.denominator);offset+=GuitarDraftCore.ticks(x);return x.effects.sustainPedal?[[pos,x.effects.sustainPedal]]:[];});};
      const previous=d.bars[i].origin==null?[]:pedalTimes(base.bars[d.bars[i].origin]),next=pedalTimes(d.bars[i]);if(same(previous,next))continue;
      const trackId=ids(child(child(src.root,'MasterTrack'),'Tracks'))[option.track.index];
      const track=src.Track.get(trackId);let autos=child(track,'Automations');
      if(!autos){autos=src.doc.createElement('Automations');track.append(autos);}
      for(const n of [...autos.children]){
        if(child(n,'Type')?.textContent!=='SustainPedal'||Number(child(n,'Bar')?.textContent)!==i)continue;
        if(previous.some(([p])=>Math.abs(p-Number(child(n,'Position')?.textContent))<.00001))n.remove();
      }
      for(const [p,action] of next){const n=src.doc.createElement('Automation');autos.append(n);
        for(const [tag,val] of Object.entries({Type:'SustainPedal',Linear:'false',Bar:String(i),Position:String(p),Visible:'true',Value:action===1?'0 1':'0 3'}))setText(n,tag,val);}
    }
    src.reuseOriginalIds();
    const bytes=GuitarArchive.replace(file.bytes,new XMLSerializer().serializeToString(src.doc));
    const reopened=alphaTab.importer.ScoreLoader.loadScoreFromBytes(GuitarArchive.forEditor(bytes),new alphaTab.Settings());
    if(reopened.tracks.some(t=>t.staves.some(s=>s.bars.length!==d.bars.length)))
      throw Error('重读后音轨小节数不一致，原谱已保留。');
    const staff=reopened.tracks[option.track.index].staves[option.staff.index];
    for(const [i] of changed){
      const actual=staff.bars[i].voices[voice].beats,expected=d.bars[i].beats.flatMap(GuitarDraftCore.portableBeats);
      if(actual.length!==expected.length)throw Error('重读后拍数不一致，原谱已保留。');
      const desiredBar=fresh.score.tracks[0].staves[0].bars[i];
      expected.forEach((b,j)=>{
        const wantedBeat=desiredBar.voices[0].beats[j];
        if(actual[j].duration!==wantedBeat.duration||actual[j].dots!==wantedBeat.dots||
          actual[j].tupletNumerator!==wantedBeat.tupletNumerator||actual[j].tupletDenominator!==wantedBeat.tupletDenominator)
          throw Error('重读后时值发生变化，原谱已保留。');
        for(const id of Object.keys(b.effects)){
          if(id!=='sustainPedal'&&actual[j][id]!==wantedBeat[id])throw Error('重读后拍位技巧 '+id+' 变化，原谱已保留。');
        }
        for(const n of b.notes){
          const saved=actual[j].notes.find(x=>7-x.string===n.string);
          if(!saved||saved.fret!==(n.fret??0))throw Error('重读后弦位或品位变化，原谱已保留。');
          const want=desiredBar.voices[0].beats[j].notes.find(x=>7-x.string===n.string);
          for(const id of Object.keys(n.effects)){
            if(want&&saved[id]!==want[id])throw Error('重读后音符技巧 '+id+' 变化，原谱已保留。');
          }
        }
      });
    }
    return bytes;
  }
  return {open,select,check,save};
})();
