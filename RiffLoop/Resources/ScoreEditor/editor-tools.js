'use strict';
// Tool categories mirror the musical editing task. Buttons keep the score and
// cursor available; only parameter-heavy controls open a small settings sheet.
let activeTool='rhythm',selecting=false,altMove=false,toolRefresh=[];
const categories=[['rhythm','节奏',0xE1D7],['dynamics','力度','mf'],['articulation','奏法','accent'],['effect','效果','audio-lines'],['harmonic','泛音','diamond'],['beat','拍','panel-top'],['attach','附加','paperclip'],['note','音符','corner-right-up']];
const musicFont=document.fonts.load('28px EditorMusic');
const techniqueSymbols={
  '附点':{text:'•'},'双附点':{text:'••'},'延音':{path:'M4 23 Q16 7 28 23'},
  ppp:0xE52A,pp:0xE52B,p:0xE520,mp:0xE52C,mf:0xE52D,f:0xE522,ff:0xE52F,fff:0xE530,
  '渐强':{path:'M28 8 L4 16 L28 24'},'渐弱':{path:'M4 8 L28 16 L4 24'},
  '音量渐入':0xE843,'音量渐出':0xE844,'音量起伏':0xE845,'保持音':0xE4A4,
  '虚音':{text:'(♩)'},'死音 X':{text:'×'},'下拨':{text:'Π'},'上拨':{text:'V'},
  '琶音上行':{text:'↟'},'琶音下行':{text:'↡'},'向下扫弦':{text:'↓'},'向上扫弦':{text:'↑'},
  '轮扫':{text:'rasg.'},'扫弦间隔':{text:'↕ ♪'},
  '击勾弦 H/P':{path:'M3 25 Q16 13 29 25',text:'H/P'},
  '滑音':{path:'M5 25 L27 7'},'连滑音':{path:'M5 25 L27 13 M4 12 Q16 0 28 12'},
  '揉弦':{path:'M2 17 Q5 9 8 17 T14 17 T20 17 T26 17 T32 17'},'宽揉弦':{path:'M2 19 Q6 2 10 19 T18 19 T26 19'},'掌根闷音 P.M.':{text:'P.M.'},'持续发声':{text:'let\nring'},
  '向上滑出':{path:'M6 26 L23 9 M14 9 H23 V18'},'向下滑出':{path:'M6 6 L23 23 M14 23 H23 V14'},
  '从低音滑入':{path:'M4 28 L20 12 M16 12 H25 V16 H16 Z'},
  '从高音滑入':{path:'M4 4 L20 20 M16 20 H25 V24 H16 Z'},
  '踏板踩下 Ped.':0xE650,'踏板松开 ✱':0xE655,'哇音踏板':0xE83D,
  '摇把曲线':{path:'M3 9 L12 23 L21 9 H29'},'摇把轻揉':{text:'~'},'摇把宽揉':{text:'≈'},
  '左手点弦':0xE840,'向下刮弦':{text:'⇣'},'向上刮弦':{text:'⇡'},'拍击闷音':{text:'X'},
  '拇指敲击':{text:'G·P'},'手指敲击':0xE842,'点弦':{text:'tap'},'拍弦 Slap':{text:'slap'},'勾弦 Pop':{text:'pop'},
  '自然泛音':{text:'◇'},'人工泛音':{text:'◆'},'拨片泛音':{text:'P.H.'},'点弦泛音':{text:'T.H.'},
  '半泛音':{text:'S.H.'},'反馈泛音':{text:'Fdbk'},'泛音音高':{text:'◇ ♪'},
  '左手指法':0xED11,'右手指法':0xED17,'显示弦号':0xE839,
  '连奏':{path:'M3 22 Q16 2 29 22',text:'leg.'},'颤音':0xE566,'回音 / 波音':0xE567,
  '装饰音类型':0xE562,'加前倚音':0xE562,
  '半音推弦':{path:'M4 27 Q20 27 25 11 M20 14 L25 9 L28 15',text:'½'},
  '全音推弦':{path:'M4 27 Q20 27 25 11 M20 14 L25 9 L28 15',text:'1'},
  '推弦释放':{path:'M3 26 L16 10 L29 26 M11 13 L16 8 L21 13'},
  '预推释放':{path:'M4 27 V7 L28 26 M1 13 L4 7 L9 13'},
  '推弦曲线':{path:'M3 27 L12 8 H22 L29 18'},'升半音':{text:'♯'},'降半音':{text:'♭'}
};
function notation(symbol){
  const el=document.createElementNS('http://www.w3.org/2000/svg','svg');
  el.setAttribute('viewBox','0 0 32 32');el.setAttribute('aria-hidden','true');el.classList.add('notationSymbol');
  if(symbol.path){const p=document.createElementNS(el.namespaceURI,'path');p.setAttribute('d',symbol.path);p.setAttribute('fill','none');p.setAttribute('stroke','currentColor');p.setAttribute('stroke-width','1.6');p.setAttribute('stroke-linecap','round');el.append(p);}
  if(symbol.text){
    const lines=symbol.text.split('\n');
    lines.forEach((line,i)=>{const t=document.createElementNS(el.namespaceURI,'text');t.textContent=line;t.setAttribute('x','16');t.setAttribute('y',symbol.path?'10':String(lines.length===1?22:13+i*13));t.setAttribute('text-anchor','middle');t.setAttribute('fill','currentColor');t.setAttribute('font-size',symbol.path?'10':line.length>3?'12':'18');el.append(t);});
  }
  return el;
}
const toolHelp=new GuitarToolHelp(document.getElementById('toolStrip'));
function glyph(symbol){
  const canvas=document.createElement('canvas');
  canvas.className='musicSymbol';
  canvas.setAttribute('aria-hidden','true');
  const size=32,scale=window.devicePixelRatio||1;
  canvas.width=canvas.height=Math.round(size*scale);
  musicFont.then(()=>{
    const ctx=canvas.getContext('2d');
    const value=String.fromCodePoint(symbol);
    ctx.font='28px EditorMusic';
    const metrics=ctx.measureText(value);
    const width=metrics.actualBoundingBoxLeft+metrics.actualBoundingBoxRight;
    const height=metrics.actualBoundingBoxAscent+metrics.actualBoundingBoxDescent;
    const fit=Math.min(1,(size-4)/Math.max(1,width,height));
    ctx.scale(scale*fit,scale*fit);
    ctx.fillStyle='white';
    ctx.fillText(value,(size/fit-width)/2+metrics.actualBoundingBoxLeft,
      (size/fit-height)/2+metrics.actualBoundingBoxAscent);
  });
  return canvas;
}
function icon(name){const img=document.createElement('img');img.src=`icons/${name}.svg`;img.alt='';img.className='toolIcon';return img;}
function decorated(el,label,visual){el.setAttribute('aria-label',label);el.title=label;el.replaceChildren();if(typeof visual==='number')el.append(glyph(visual));else if(visual)el.append(icon(visual));const caption=document.createElement('span');caption.textContent=label;el.append(caption);return el;}
function tool(label,action,options={}){
  const b=button(label,action,$('toolStrip'));if(options.id)b.id=options.id;b.classList.add('toolButton');
  const symbol=options.symbol??techniqueSymbols[label];
  b.toolSymbol=symbol;
  const chinese={ppp:'极弱 ppp',pp:'很弱 pp',p:'弱 p',mp:'中弱 mp',mf:'中强 mf',f:'强 f',ff:'很强 ff',fff:'极强 fff'};
  b.setAttribute('aria-label',chinese[label]||label);
  if(symbol){b.replaceChildren(typeof symbol==='number'?glyph(symbol):notation(symbol));b.classList.add('symbolTool');}
  toolHelp.bind(b,()=>perform(action));
  if(options.active||options.disabled)toolRefresh.push(()=>{b.setAttribute('aria-disabled',String(!!options.disabled?.()));if(options.active)b.setAttribute('aria-pressed',String(!!options.active()));});return b;
}
function effect(label,scope,id,value=1,defaultValue=0,symbol){return tool(label,()=>session.toggleEffect(scope,id,value,defaultValue),{symbol,active:()=>{const ts=session.effectTargets(scope,id,value);return ts.length&&ts.every(t=>(t.effects[id]??defaultValue)===value);},disabled:()=>!session.targets(scope).length});}
function preset(label,scope,key,value){return tool(label,()=>{const ts=session.targets(scope),clear=ts.every(t=>JSON.stringify(t[key])===JSON.stringify(value));session.setCurve(scope,clear?[]:value);},{active:()=>{const ts=session.targets(scope);return ts.length&&ts.every(t=>JSON.stringify(t[key])===JSON.stringify(value));},disabled:()=>!session.targets(scope).length});}
function chooseTool(name){if(busy)return;toolHelp.flush();toolHelp.hide();activeTool=name;session?.endDigits();buildTools();if(session){refreshTools();}}
function buildTools(){
  $('toolStrip').replaceChildren();toolRefresh=[];
  for(const b of $('toolTabs').querySelectorAll('[role=tab]')){const on=b.dataset.tool===activeTool;b.setAttribute('aria-selected',String(on));b.classList.toggle('active',on);}
  const noteReady=()=>!session.targets('note').length;
  if(['effect','note'].includes(activeTool))tool('已用技巧',appliedTechniques,{id:'appliedTechniques'});
  if(activeTool==='rhythm'){
    for(const [n,symbol] of [[1,0xE1D2],[2,0xE1D3],[4,0xE1D5],[8,0xE1D7],[16,0xE1D9],[32,0xE1DB],[64,0xE1DD]]){const b=tool(`1/${n}`,()=>session.setDuration(n),{symbol,active:()=>session.selectedBeats.every(b=>b.duration===n)});b.dataset.duration=n;b.setAttribute('aria-label',({1:'全音符',2:'二分音符',4:'四分音符',8:'八分音符',16:'十六分音符',32:'三十二分音符',64:'六十四分音符'})[n]);}
    tool('附点',()=>session.toggleDots(1),{id:'dots',active:()=>session.selectedBeats.every(b=>b.dots===1)});
    tool('双附点',()=>session.toggleDots(2),{active:()=>session.selectedBeats.every(b=>b.dots===2)});
    effect('延音','note','isTieDestination');
    tool('变休止',()=>session.noteRange?session.removeSelectedNotes():session.change(()=>session.selectedBeats.forEach(b=>b.notes=[])),{id:'rest',symbol:0xE4E5});
  }else if(activeTool==='dynamics'){
    ['ppp','pp','p','mp','mf','f','ff','fff'].forEach((name,i)=>effect(name,'beat','dynamics',i,5));
    effect('渐强','beat','crescendo',1);effect('渐弱','beat','crescendo',2);effect('音量渐入','beat','fade',1);effect('音量渐出','beat','fade',2);effect('音量起伏','beat','fade',3);
  }else if(activeTool==='articulation'){
    effect('重音','note','accentuated',1,0,0xE4A0);effect('强重音','note','accentuated',2,0,0xE4AC);effect('断音','note','isStaccato',1,0,0xE4A2);effect('保持音','note','accentuated',3);
    effect('虚音','note','isGhost');
    tool('死音 X',()=>session.toggleDeadNote(),{disabled:()=>!!session.anchor&&noteReady(),
      active:()=>{const notes=session.targets('note');return !!notes.length&&notes.every(n=>n.effects.isDead);}});
    effect('下拨','beat','pickStroke',2);effect('上拨','beat','pickStroke',1);
    effect('琶音上行','beat','brushType',3);effect('琶音下行','beat','brushType',4);effect('向下扫弦','beat','brushType',2);effect('向上扫弦','beat','brushType',1);
    tool('轮扫',()=>openAdvanced(['beat:rasgueado']));tool('扫弦间隔',()=>openAdvanced(['beat:brushDuration']));
  }else if(activeTool==='effect'){
    effect('击勾弦 H/P','note','isHammerPullOrigin');effect('滑音','note','slideOutType',1);effect('连滑音','note','slideOutType',2);
    effect('揉弦','note','vibrato',1);effect('宽揉弦','note','vibrato',2);effect('掌根闷音 P.M.','note','isPalmMute');effect('持续发声','note','isLetRing');
    effect('向上滑出','note','slideOutType',3);effect('向下滑出','note','slideOutType',4);effect('从低音滑入','note','slideInType',1);effect('从高音滑入','note','slideInType',2);
    effect('踏板踩下 Ped.','beat','sustainPedal',1);effect('踏板松开 ✱','beat','sustainPedal',2);
    tool('摇把曲线',()=>{panel('摇把曲线');curves('beat');});effect('摇把轻揉','beat','vibrato',1);effect('摇把宽揉','beat','vibrato',2);effect('左手点弦','note','isLeftHandTapped');effect('向下刮弦','note','slideOutType',5);effect('向上刮弦','note','slideOutType',6);effect('拍击闷音','beat','deadSlapped');effect('拇指敲击','beat','golpe',1);effect('手指敲击','beat','golpe',2);effect('点弦','beat','tap');effect('拍弦 Slap','beat','slap');effect('勾弦 Pop','beat','pop');
    tool('哇音踏板',()=>openAdvanced(['beat:wahPedal']));
  }else if(activeTool==='harmonic'){
    ['自然泛音','人工泛音','拨片泛音','点弦泛音','半泛音','反馈泛音'].forEach((label,i)=>effect(label,'note','harmonicType',i+1));
    tool('泛音音高',()=>{panel('泛音音高');field('泛音音高',core.harmonicNode(session.targets('note')[0]),v=>session.change(()=>session.targets('note').forEach(n=>n.effects.harmonicValue=v)));},{disabled:noteReady});
  }else if(activeTool==='beat'){
    for(const [label,after,noteEntry,id] of [['前插音符',false,true,'insertBefore'],['前插休止',false,false,'insertRestBefore'],['后插音符',true,true,'insertAfter'],['后插休止',true,false,'insertRestAfter']])tool(label,()=>{selecting=false;session.insertBeat(after,noteEntry);},{id});
    tool('拆分',()=>session.split(),{id:'splitBeat'});
    tool('原位复制选区',()=>{session.copy('beat');session.paste();},{id:'duplicateBeat'});
    tool('删除拍',()=>session.deleteBeat(),{id:'deleteBeat'});
    for(const n of [3,2,4,5,6,7,8,9])tool(`${n} 连音`,()=>session.tuplet(n,core),{active:()=>session.currentBeat.tupletNumerator===n});
    tool('补齐休止',()=>session.fill(core),{id:'fill'});
    tool('自定连音',()=>{panel('连音比例');field('几个音',session.currentBeat.tupletNumerator,v=>session.change(()=>session.selectedBeats.forEach(b=>b.tupletNumerator=v)));field('占几个音的时间',session.currentBeat.tupletDenominator,v=>session.change(()=>session.selectedBeats.forEach(b=>b.tupletDenominator=v)));});
  }else if(activeTool==='attach'){
    tool('文字',()=>{panel('文字标记');field('文字标记',session.currentBeat.text||'',v=>session.change(()=>session.currentBeat.text=v));});
    tool('段落',()=>{panel('段落名称');field('段落名称',session.currentBar.section||'',v=>session.change(()=>session.currentBar.section=v));},{disabled:()=>!!existingGP});
    tool('左手指法',()=>openAdvanced(['leftHandFinger']));tool('右手指法',()=>openAdvanced(['rightHandFinger']));effect('显示弦号','note','showStringNumber');tool('小节设置',()=>$('bars').click(),{disabled:()=>!!existingGP});
  }else if(activeTool==='note'){
    effect('连奏','beat','isLegatoOrigin');tool('颤音',()=>openAdvanced(['note:trillValue','note:trillSpeed']));tool('回音 / 波音',()=>openAdvanced(['note:ornament']));
    tool('装饰音类型',()=>openAdvanced(['beat:graceType']));
    tool('加前倚音', ()=>{session.clearSelection();session.change(()=>{if(!session.currentBeat.notes.length)throw Error('先选中音符。');const b=GuitarEdit.copy(session.currentBeat);b.duration=8;b.dots=0;b.tupletNumerator=1;b.tupletDenominator=1;b.effects={graceType:2};b.notes.forEach(n=>{n.effects={};n.bend=[];});b.whammy=[];b.tremolo=0;b.text='';session.currentBar.beats.splice(session.beat,0,b);});},{disabled:()=>session.noteRange||session.anchor?.wholeBars||noteReady()});
    preset('半音推弦','note','bend',[{offset:0,value:0},{offset:60,value:2}]);preset('全音推弦','note','bend',[{offset:0,value:0},{offset:60,value:4}]);
    preset('推弦释放','note','bend',[{offset:0,value:0},{offset:30,value:4},{offset:60,value:0}]);preset('预推释放','note','bend',[{offset:0,value:4},{offset:60,value:0}]);
    tool('升半音',()=>session.transpose(1),{disabled:noteReady});tool('降半音',()=>session.transpose(-1),{disabled:noteReady});
    tool('品位 / 待核对',()=>{panel('当前音符');field('当前品位（留空待核对）',String(session.currentNote?.fret??''),v=>session.setFret(v.trim()===''?null:Number(v)));for(const message of new Set([...session.currentBar.review,...session.currentBeat.review,...(session.currentNote?.review||[])]))text(message);});
    tool('推弦曲线',()=>{panel('推弦曲线');curves('note');},{disabled:noteReady});
    [8,16,32,64].forEach((v,i)=>tool(`震音 ${i+1}`,()=>{const next=session.selectedBeats.every(b=>b.tremolo===v)?0:v;session.change(()=>session.selectedBeats.forEach(b=>b.tremolo=next));},{symbol:0xE220+i,active:()=>session.selectedBeats.every(b=>b.tremolo===v)}));
  }
  if(!['beat','rhythm','attach'].includes(activeTool))tool('更多设置',()=>openAdvanced());
}
function refreshTools(){for(const update of toolRefresh)update();$('toolHint').textContent=session.noteRange?(selecting?'轻点音符增减 · 编辑退出':'点「选择」逐音增减 · 时值按拍'):session.anchor?.wholeBars?barRangeLabel()+' · 全弦':session.anchor?`已选 ${session.selectedBeats.length} 个拍位 · 全弦`:'单击应用 · 双击看名称 · 上下滑动工具区';$('selectMode').setAttribute('aria-pressed',String(selecting));$('editMode').setAttribute('aria-pressed',String(!selecting));$('shiftKey').setAttribute('aria-pressed',String(selecting));$('altKey').setAttribute('aria-pressed',String(altMove));$('pasteBeat').disabled=!session.clipboard;
  const remove=$('deleteBeat');
  if(remove){remove.textContent=session.noteRange?'删除所选音符':session.anchor?.wholeBars?'删除所选小节':session.anchor?'删除所选拍位':'删除拍';remove.setAttribute('aria-label',remove.textContent);}
  const duplicate=$('duplicateBeat');
  if(duplicate){duplicate.textContent=session.anchor?'原位复制选区':'原位复制拍';duplicate.setAttribute('aria-label',duplicate.textContent);}
  $('copyBeat').title=session.anchor?'复制选区':'复制当前拍';
  $('pasteBeat').title=session.clipboard?.scope==='bars'?'在当前小节或选区后粘贴小节':'在当前位置后粘贴';
}
function searchTools(){
  toolHelp.flush();toolHelp.hide();
  // Read the same tools that draw the palette, so search cannot drift into a
  // separate set of editing commands. Restore the live controls synchronously.
  const strip=$('toolStrip'),current=[...strip.children],refresh=toolRefresh;
  const selected=activeTool,scroll=strip.scrollTop,entries=[];
  try{
    for(const [category,group] of categories){
      activeTool=category;buildTools();toolRefresh.forEach(update=>update());
      for(const b of strip.querySelectorAll('.symbolTool'))entries.push({
        category,group,name:b.getAttribute('aria-label'),symbol:b.toolSymbol,
        disabled:b.getAttribute('aria-disabled')==='true'
      });
    }
  }finally{
    activeTool=selected;strip.replaceChildren(...current);toolRefresh=refresh;strip.scrollTop=scroll;
    for(const b of $('toolTabs').querySelectorAll('[role=tab]')){const on=b.dataset.tool===activeTool;b.setAttribute('aria-selected',String(on));b.classList.toggle('active',on);}
  }
  const aliases={
    '死音 X':'闷音 制音 切音 哑音 闷音扫弦 扫弦闷音 dead note ×',
    '击勾弦 H/P':'击弦 钩弦 勾弦 hammer-on pull-off',
    '掌根闷音 P.M.':'palm mute','延音':'延音线 tie','揉弦':'vibrato',
    '轮扫':'rasgueado','颤音':'trill','摇把曲线':'摇杆 whammy',
    '自然泛音':'natural harmonic','人工泛音':'artificial harmonic','拨片泛音':'pinch harmonic'
  };
  const normalize=value=>value.normalize('NFKC').toLowerCase().replace(/[\s./-]/g,'');
  panel('搜索技巧');
  const input=document.createElement('input');input.type='search';input.id='techniqueQuery';
  input.placeholder='名称或符号，如 击弦、泛音、P.M.';input.setAttribute('aria-label','搜索技巧名称或符号');input.autocomplete='off';
  const results=document.createElement('div');results.id='techniqueResults';
  $('panelBody').append(input,results);
  const show=()=>{
    const query=normalize(input.value);results.replaceChildren();
    for(const entry of entries.filter(e=>normalize(e.name+' '+e.group+' '+(aliases[e.name]||'')).includes(query))){
      const b=document.createElement('button');b.setAttribute('aria-label',entry.name);b.disabled=entry.disabled;
      b.append(typeof entry.symbol==='number'?glyph(entry.symbol):notation(entry.symbol));
      const caption=document.createElement('span');caption.textContent=entry.name;
      const group=document.createElement('small');group.textContent=entry.group;caption.append(group);b.append(caption);
      b.onclick=()=>{
        $('panel').close();chooseTool(entry.category);
        const target=[...strip.children].find(tool=>tool.getAttribute('aria-label')===entry.name);
        target?.click();target?.scrollIntoView({block:'nearest'});
      };
      results.append(b);
    }
    if(!results.children.length){const empty=document.createElement('p');empty.textContent='没有匹配的技巧';results.append(empty);}
  };
  input.oninput=show;show();input.focus();
}
function initTools(){for(const [id,label,image] of categories){const b=document.createElement('button');b.dataset.tool=id;b.id=id==='effect'?'techniques':id==='rhythm'?'rhythmMenu':`tab-${id}`;b.setAttribute('role','tab');decorated(b,label,image==='mf'?0xE52D:image==='accent'?0xE4A0:image);b.onclick=()=>chooseTool(id);$('toolTabs').append(b);}const search=button('搜索',searchTools,$('toolTabs'));search.id='toolSearch';search.setAttribute('aria-label','搜索技巧');search.prepend(notation({path:'M23 14 A9 9 0 1 1 5 14 A9 9 0 1 1 23 14 M21 21 L29 29'}));buildTools();}
