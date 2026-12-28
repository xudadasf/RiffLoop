'use strict';
let session,schema,busy=false,savedHere=false,existingGP,pendingFont,barMenuRevision;
const $=id=>document.getElementById(id),core=GuitarDraftCore;
const send=(action,payload={})=>window.webkit?.messageHandlers.guitarEditor.postMessage({action,...payload});
const status=text=>{$('status').textContent=text;};
let displayedImageToken;
const reference = new GuitarSourceReference(send, ({open,label,image,token,width,height,tabTop,tabHeight,line}) => {
  document.body.classList.toggle('reference-open',open);
  $('source').setAttribute('aria-pressed',String(open));
  $('reference').hidden=!open;
  $('sourceLabel').textContent=label||'';
  const figure=$('sourceFigure'), img=$('sourceImage'), mark=$('sourceMeasure');
  figure.toggleAttribute('hidden',!image);
  if(!image){img.removeAttribute('href');displayedImageToken=undefined;}
  else if(displayedImageToken!==token){
    displayedImageToken=token;
    figure.style.setProperty('--source-ratio',(width||1)/(height||1));
    $('sourcePicture').setAttribute('viewBox',`0 0 ${width||1} ${height||1}`);
    $('sourceRail').setAttribute('viewBox',`0 0 ${width||1} 7`);
    img.setAttribute('href','data:image/jpeg;base64,'+image);
  }
  mark.style.display=image&&line?'':'none';
  $('sourceRowMark').hidden=!(image&&line);
  if(image&&line){
    figure.setAttribute('aria-label',`当前第 ${session.bar+1} 小节，红线标出原谱位置`);
    mark.setAttribute('x1',line[0]*width);mark.setAttribute('x2',line[2]*width);
    $('sourceRowMark').style.top=(tabTop+tabHeight*(line[1]+line[3])/2)*100+'%';
  }else figure.setAttribute('aria-label','当前识别区域的原谱');
});
window.guitarSourceReply=result=>reference.receive(result);
function currentSource(){return existingGP?existingGP.sources?.[session.currentBar.origin]:session.currentBar.source;}
function pageSource(){
  if(currentSource())return currentSource();
  // Inserted bars have no crop. Open the nearest source for a whole-page review only.
  const bars=session.draft.bars,sources=existingGP?.sources;
  if(existingGP&&!existingGP.hasSources)return existingGP.pageSource;
  for(let distance=1;distance<bars.length;distance++){
    for(const i of [session.bar-distance,session.bar+distance]){
      const source=existingGP?sources?.[bars[i]?.origin]:bars[i]?.source;
      if(source)return source;
    }
  }
}
function perform(fn,keepDigits=false){
  if(busy)return;
  surface?.pause();
  if(!keepDigits)session?.endDigits();
  const revision=session?.revision,bar=session?.bar,beat=session?.beat,string=session?.string;
  try{
    fn();
    const navigated=revision===session.revision&&(bar!==session.bar||beat!==session.beat||string!==session.string);
    render(navigated&&!session.noteRange&&!session.anchor?.wholeBars);
  }catch(e){status(e.message);if($('panel').open)$('panelError').textContent=e.message;}
}
function button(text,action,parent){const el=document.createElement('button');el.textContent=text;el.onclick=()=>perform(action,parent.id==='keypad'&&/^\d$/.test(text));parent.append(el);return el;}
function field(label,value,change,options){const row=document.createElement('label');row.append(document.createTextNode(label));const input=document.createElement(options?'select':'input');input.setAttribute('aria-label',label);if(options){for(const [name,val] of options){const o=document.createElement('option');o.value=val;o.textContent=name;input.append(o);}}else input.type=typeof value==='number'?'number':'text';input.value=value;input.onchange=()=>perform(()=>change(options||input.type==='number'?Number(input.value):input.value));row.append(input);$('panelBody').append(row);return input;}
// A docked iPad keyboard can shrink only the visual viewport in WKWebView.
function fitPanelToViewport(){
  const sheet=$('panel'),viewport=window.visualViewport;
  if(!sheet.open||!viewport)return;
  sheet.style.setProperty('--visible-top',viewport.offsetTop+'px');
  sheet.style.setProperty('--visible-height',viewport.height+'px');
}
window.visualViewport?.addEventListener('resize',fitPanelToViewport);
window.visualViewport?.addEventListener('scroll',fitPanelToViewport);
function panel(title){surface?.pause();$('panelTitle').textContent=title;$('panelBody').replaceChildren();$('panelBody').className='';$('panelError').textContent='';if(!$('panel').open)$('panel').showModal();fitPanelToViewport();$('panelBody').scrollTop=0;}
function heading(text){const h=document.createElement('h3');h.textContent=text;$('panelBody').append(h);}
function text(value){const p=document.createElement('p');p.textContent=value;$('panelBody').append(p);}
function select(beat,string,bar=session.bar){
  surface?.pause();
  if(selecting&&session.noteRange){
    session.togglePickedNote(bar,beat,string);
    if(!session.noteRange)selecting=false;
  }else{
    if(selecting)session.startSelection();else session.clearSelection();
    Object.assign(session,{bar,beat,string});
    session.endDigits();
  }
  render();
}
function markers(b){let names=[];if(b.tupletNumerator!==b.tupletDenominator)names.push(`${b.tupletNumerator}:${b.tupletDenominator}`);for(const spec of schema){let val=spec.scope==='beat'?b.effects[spec.id]:null;if(spec.scope==='note'){if(b.notes.some(n=>n.effects[spec.id]!==undefined&&n.effects[spec.id]!==0&&n.effects[spec.id]!==spec.default))names.push(spec.label);}else if(val!==undefined&&val!==0&&val!==spec.default)names.push(spec.label);}if(b.notes.some(n=>n.bend.length))names.push('推弦');if(b.whammy.length)names.push('摇把');if(b.tremolo)names.push('震音');return [...new Set(names)].join(' · ');}
function render(reveal=false){if(!session)return;session.clamp();const d=session.draft,bar=session.currentBar;
  $('undo').disabled=!session.undoStack.length||busy;$('redo').disabled=!session.redoStack.length||busy;
  const moved=!existingGP&&!editsPublishedGP&&JSON.stringify(cursorPosition())!==savedPosition;
  $('save').textContent=session.dirty||!savedHere||moved?(existingGP||editsPublishedGP?'保存':'保存进度'):'已保存';$('prev').disabled=session.bar===0;$('next').disabled=session.bar===d.bars.length-1;
  $('review').hidden=!!existingGP||!reviewTargets().length;
  const choice=$('barChoice');
  if(barMenuRevision!==session.revision){
    while(choice.options.length>d.bars.length)choice.remove(choice.options.length-1);
    d.bars.forEach((b,i)=>{
      const label=`第 ${i+1} 小节${b.review.length?' · 待核对':''}`;
      const option=choice.options[i];
      if(!option)choice.add(new Option(label,String(i)));
      else if(option.text!==label)option.text=label;
    });
    barMenuRevision=session.revision;
  }
  choice.value=session.bar;
  $('selection').textContent=session.noteRange?noteRangeLabel():session.anchor?.wholeBars?barRangeLabel():`第 ${session.beat+1} 拍位 · 第 ${session.string} 弦`;
  const {actual,expected,mismatch}=core.barTiming(d,session.bar,session.sourceStaff);
  const beatCount=Number((actual/960).toFixed(3));
  $('timing').textContent=expected===null?`自由拍 · ${beatCount} 拍`:
    `${bar.numerator??d.numerator}/${bar.denominator??d.denominator} · ${beatCount} / ${Number((expected/960).toFixed(3))} 拍${mismatch?' · 时值未齐':''}`;
  $('sourcePage').disabled=!wholePage&&!pageSource();
  $('source').disabled=$('sourcePage').disabled&&!reference.open;
  followReference();
  status('');
  refreshTools();
  surface.update(d,session,schema,reveal);if(!playing)surface.seekSelection();
}
let surface,playing=false;
let previousCursor;
function barRangeLabel(){
  const first=session.firstBar+1,last=session.lastBar+1;
  return first===last?`已选第 ${first} 小节`:`已选第 ${first}–${last} 小节`;
}
function noteRangeLabel(){return `已选 ${session.targets('note').length} 个音符`;}
function previewRange(first,last){
  if(typeof first==='number')session.selectBars(first,last);
  else session.selectNotes(first,last);
  followReference();
  surface.paintBarRange();
  surface.paintNoteRange();
  $('selection').textContent=session.noteRange?noteRangeLabel():barRangeLabel();
}
const rangeSelection={
  begin(first){
    previousCursor={bar:session.bar,beat:session.beat,string:session.string,anchor:session.anchor};
    surface.clearCursorHighlight();
    previewRange(first,first);
  },
  extend:previewRange,
  end(cancel){
    if(cancel)Object.assign(session,previousCursor);
    else selecting=false;
    previousCursor=null;
    render();
  }
};
let editsPublishedGP=false,savedPosition;
const cursorPosition=()=>({bar:session.bar,beat:session.beat,string:session.string});
function draftForSave(){return {...session.draft,editorPosition:cursorPosition()};}
window.loadGuitarDraft=(draft,techniques,published=false)=>{
  editsPublishedGP=published;
  $('exportGP').hidden=published||Boolean(existingGP);
  GuitarSourceReference.indexLegacyBars(draft.bars);
  toolHelp.cancel();toolHelp.hide();
  schema=techniques;core.validate(draft,schema,false);session=new GuitarEdit.Session(draft,d=>{core.validate(d,schema,false);if(existingGP)GuitarGP.check(existingGP,d);});
  const position=draft.editorPosition;
  if(!existingGP&&!published&&position&&[position.bar,position.beat,position.string].every(Number.isSafeInteger)){
    session.bar=position.bar;session.beat=position.beat;session.string=Math.max(1,Math.min(6,position.string));
    session.clamp();
  }
  savedPosition=JSON.stringify(cursorPosition());
  barMenuRevision=undefined;
  session.sourceStaff=existingGP?.option.staff;
  surface=new GuitarScoreSurface($('engraving'),$('noteTargets'),(bar,beat,string)=>{select(beat,string,bar);surface.seekSelection();},state=>{playing=state.playing;$('play').disabled=!state.ready;$('play').textContent=state.ready?(playing?'暂停':'播放'):'加载音色';},status,rangeSelection);
  window.scoreEditor=surface;render(true);document.body.removeAttribute('data-loading');
};
window.loadEditorSoundFont=base64=>{
  if(surface)surface.loadSoundFont(Uint8Array.from(atob(base64),c=>c.charCodeAt(0)));else pendingFont=base64;
};
window.loadExistingGuitarGP=(encoded,techniques,referenceDraft=null)=>{
  const bytes=Uint8Array.from(atob(encoded),c=>c.charCodeAt(0));
  const file=GuitarGP.open(bytes,techniques);
  function select(option){
    existingGP=GuitarGP.select(file,option);
    if(referenceDraft && option.slot===0 && option.voice===0){
      existingGP.sources=GuitarSourceReference.matchGPBars(existingGP.draft,referenceDraft);
      existingGP.hasSources=existingGP.sources.some(Boolean);
      existingGP.pageSource=referenceDraft.bars.find(bar=>bar.source)?.source;
    }
    $('panel').close();$('panelClose').textContent='完成';loadGuitarDraft(existingGP.draft,techniques);
    $('settings').disabled=true;
    $('selection').title=option.label;
    if(pendingFont){loadEditorSoundFont(pendingFont);pendingFont=null;}
  }
  if(file.options.length===1){select(file.options[0]);return;}
  panel('选择要编辑的吉他声部');text('保存会更新整份 GP，其他轨道和声部保留。');
  for(const option of file.options)button(option.label,()=>select(option),$('panelBody'));
  $('panelClose').textContent='返回';
};
window.pauseGuitarEditor=()=>{toolHelp.flush();toolHelp.hide();surface?.pause();};
window.disposeGuitarEditor=()=>{toolHelp.cancel();toolHelp.hide();surface?.destroy();};
window.guitarReply=(result)=>{busy=false;document.body.inert=false;if(result.saved&&session){session.saved=session.serializedDraft;savedPosition=JSON.stringify(cursorPosition());savedHere=true;render();}status(result.message||(result.exported&&!editsPublishedGP?'已导出到 GP 练习列表。':''));};
window.guitarRequestClose=()=>{toolHelp.flush();toolHelp.hide();surface?.pause();if(session?.dirty)send('closeDirty');else send('close');};
$('close').onclick=()=>window.guitarRequestClose();

$('undo').onclick=()=>perform(()=>session.undo());$('redo').onclick=()=>perform(()=>session.redo());
$('save').onclick=()=>{if(busy)return;surface.pause();
  if(existingGP){
    try{
      const bytes=GuitarGP.save(existingGP,session.draft),chunks=[];
      for(let i=0;i<bytes.length;i+=8192)chunks.push(String.fromCharCode(...bytes.subarray(i,i+8192)));
      busy=true;document.body.inert=true;send('saveGP',{file:btoa(chunks.join(''))});
    }catch(e){busy=false;document.body.inert=false;status(e.message);}
  }else if(editsPublishedGP){exportDraft();}
  else{busy=true;document.body.inert=true;send('save',{draft:draftForSave()});}};
function exportDraft(){
  if(busy||!session||existingGP)return;
  toolHelp.flush();
  surface.pause();
  try{core.validate(session.draft,schema,true);}
  catch(e){status(e.message);return;}
  busy=true;document.body.inert=true;send('exportGP',{draft:draftForSave()});
}
$('exportGP').onclick=exportDraft;
$('prev').onclick=()=>perform(()=>{session.clearSelection();session.bar--;session.beat=0;});$('next').onclick=()=>perform(()=>{session.clearSelection();session.bar++;session.beat=0;});$('barChoice').onchange=e=>perform(()=>{session.clearSelection();session.bar=Number(e.target.value);session.beat=0;});
function toggleReference(open){
  if(!session)return;
  if(!open&&wholePage)setWholePage(false,false);
  reference.setOpen(open,currentSource());
  $('source').disabled=!pageSource()&&!open;
  if(open)requestAnimationFrame(()=>surface?.revealSelection());
}
$('source').onclick=()=>toggleReference(!reference.open);
let wholePage=false,pageToken=0,pageAnchor,lastSlot,pageFailed=false;
function pageSlot(){
  if(!wholePage || document.hidden || $('panel').open || document.body.inert)return null;
  const r=$('sourcePageSlot').getBoundingClientRect(),v=window.visualViewport;
  if(!r.width||!r.height)return null;
  return {x:r.x-(v?.offsetLeft||0),y:r.y-(v?.offsetTop||0),width:r.width,height:r.height,viewportWidth:v?.width||innerWidth};
}
function updatePageSlot(){
  if(!wholePage)return;
  const slot=pageSlot(),key=JSON.stringify(slot);
  if(lastSlot===key)return;
  lastSlot=key;send('sourcePageSlot',{token:pageToken,slot});
}
function followReference(){
  if(!wholePage){reference.follow(currentSource());return;}
  const source=pageSource(),key=source?JSON.stringify([source.name,source.digest,source.page]):null;
  if(key===pageAnchor)return; // Manual paging and panning survive edits on the same source page.
  pageAnchor=key;
  const token=++pageToken;
  pageFailed=false;
  $('sourcePaging').hidden=true;$('sourcePageFit').disabled=true;
  $('sourcePageFit').textContent='放大';$('sourcePageFit').setAttribute('aria-label','放大原谱至适宽');
  $('sourcePageLabel').textContent=source?'正在读取第 '+(source.page+1)+' 页…':'此曲谱没有对应原图';
  if(!source){send('closeSourcePage');return;}
  const slot=pageSlot();
  lastSlot=JSON.stringify(slot);
  send('sourcePage',{token,source,slot});
}
function setWholePage(enabled,follow=true){
  wholePage=enabled;pageAnchor=undefined;lastSlot=undefined;
  $('reference').classList.toggle('wholePage',enabled);
  $('sourcePage').textContent=enabled?'局部':'整页';
  $('sourcePage').setAttribute('aria-label',enabled?'查看当前识别框':'查看整页原谱');
  if(!enabled)send('closeSourcePage');
  if(follow)followReference();
}
$('sourcePage').onclick=()=>{if(wholePage||pageSource())setWholePage(!wholePage);};
for(const [id,command] of [['sourcePageFit','fit'],['sourcePagePrev','prev'],['sourcePageNext','next']]){
  $(id).onclick=()=>{
    if(command==='fit'&&pageFailed){pageAnchor=undefined;followReference();}
    else send('sourcePageControl',{token:pageToken,command});
  };
}
window.guitarWholePageReply=({token,page,count,enlarged,error})=>{
  if(!wholePage||token!==pageToken)return;
  $('sourcePageLabel').textContent=error||`第 ${page+1} / ${count} 页`;
  $('sourcePaging').hidden=!!error||count<=1;
  $('sourcePagePrev').disabled=page===0;
  $('sourcePageNext').disabled=page+1>=count;
  pageFailed=!!error;
  $('sourcePageFit').disabled=false;
  $('sourcePageFit').textContent=error?'重试':enlarged?'整页适配':'放大';
  $('sourcePageFit').setAttribute('aria-label',error?'重试读取整页原谱':enlarged?'整页适配':'放大原谱至适宽');
};
new ResizeObserver(updatePageSlot).observe($('sourcePageSlot'));
const pageVisibility=new MutationObserver(updatePageSlot);
pageVisibility.observe($('panel'),{attributes:true,attributeFilter:['open']});
pageVisibility.observe(document.body,{attributes:true,attributeFilter:['class','inert']});
document.addEventListener('visibilitychange',updatePageSlot);
window.visualViewport?.addEventListener('resize',updatePageSlot);
window.visualViewport?.addEventListener('scroll',updatePageSlot);
$('preview').onclick=()=>{document.body.classList.toggle('reading');$('preview').textContent=document.body.classList.contains('reading')?'编辑':'阅读';surface.api.render();};
$('play').onclick=()=>{if(playing)surface.pause();else{send('activateAudio');surface.play();}};$('stop').onclick=()=>surface.stop();
$('loop').onclick=()=>{const enabled=$('loop').getAttribute('aria-pressed')!=='true';$('loop').setAttribute('aria-pressed',String(enabled));surface.loop(enabled);};
$('zoomIn').onclick=()=>surface.zoom(.15);$('zoomOut').onclick=()=>surface.zoom(-.15);
$('keypadToggle').onclick=()=>document.body.classList.toggle('hideKeypad');
function move(dx,dy,event){perform(()=>session.move(dx,dy,altMove||!!event?.altKey,selecting||!!event?.shiftKey));}
$('stringUp').onclick=e=>move(0,-1,e);$('stringDown').onclick=e=>move(0,1,e);
$('beatLeft').onclick=e=>move(-1,0,e);$('beatRight').onclick=e=>move(1,0,e);
function setSelecting(on){
  selecting=on;
  if(on){
    if(session.anchor?.wholeBars)session.clearSelection();
    session.startSelection();
  }else if(!session.noteRange)session.clearSelection();
  render();
}
$('selectMode').onclick=()=>setSelecting(true);$('editMode').onclick=()=>setSelecting(false);
function reviewTargets(){
  const notes=session.noteRange?session.targets('note'):[];
  const targets=[];
  if(!session.noteRange){
    if(!session.anchor||session.anchor.wholeBars)targets.push(...session.draft.bars.slice(session.firstBar,session.lastBar+1));
    for(const beat of session.anchor?session.selectedBeats:session.currentBar.beats){
      targets.push(beat);
      notes.push(...beat.notes);
    }
  }
  return targets.concat(notes.filter(n=>n.fret!=null)).filter(item=>item.review?.length);
}
$('review').onclick=()=>perform(()=>session.change(()=>reviewTargets().forEach(item=>item.review=[])));

$('copyBeat').onclick=()=>perform(()=>{session.copy('beat');if(session.noteRange)selecting=false;});$('pasteBeat').onclick=()=>perform(()=>session.paste());
for(const value of [7,8,9,'erase',4,5,6,'shorter',1,2,3,'longer',0,'dot','alt','shift']){
  if(typeof value==='number'){button(String(value),()=>session.inputDigit(value),$('keypad'));continue;}
  const spec={erase:['删除',()=>session.erase(),'delete'],shorter:['缩短时值',()=>session.setDuration(Math.min(64,session.currentBeat.duration*2)),'minus'],longer:['延长时值',()=>session.setDuration(Math.max(1,session.currentBeat.duration/2)),'plus'],dot:['附点',()=>session.toggleDots(1)],alt:['Alt',()=>{altMove=!altMove;}],shift:['选择范围',()=>setSelecting(!selecting),'arrow-big-up']}[value];
  const b=button(spec[0],spec[1],$('keypad'));b.id={erase:'deleteNote',shorter:'shorter',longer:'longer',dot:'dotKey',alt:'altKey',shift:'shiftKey'}[value];
  if(spec[2]){b.setAttribute('aria-label',spec[0]);b.title=spec[0];b.replaceChildren(icon(spec[2]));}else if(value==='dot')b.textContent='.';
}
for(const [id,name] of [['selectMode','mouse-pointer-2'],['editMode','pencil'],['bars','measure'],['keypadToggle','keypad'],['copyBeat','copy'],['pasteBeat','clipboard-paste']])decorated($(id),$(id).textContent,name);
$('panel').addEventListener('cancel',event=>{
  if(!session){event.preventDefault();send('close');}
});
$('panelClose').onclick=()=>{if(!session){send('close');return;}$('panel').close();render();};
$('settings').onclick=()=>{panel('曲谱设置');field('曲名',session.draft.title,v=>session.change(d=>d.title=v));field('速度 BPM',session.draft.tempo,v=>session.change(d=>d.tempo=v));field('拍号分子',session.draft.numerator,v=>session.change(d=>d.numerator=v));field('拍号分母',session.draft.denominator,v=>session.change(d=>d.denominator=v),[1,2,4,8,16,32].map(n=>[String(n),n]));field('变调夹',session.draft.capo,v=>session.change(d=>d.capo=v));field('音色',session.draft.program,v=>session.change(d=>d.program=v),[['电吉他清音',27],['电吉他爵士',26],['电吉他闷音',28],['过载',29],['失真',30],['泛音',31]]);text('调弦使用 MIDI 音高：标准 E2 A2 D3 G3 B3 E4 = 40 45 50 55 59 64。修改拍号保留全部音符，请再核对各小节时值。');for(let i=0;i<6;i++)field(`第 ${6-i} 弦`,session.draft.tuning[i],v=>session.change(d=>d.tuning[i]=v));};
$('bars').onclick=()=>{
  panel('小节与空白间隔');
  const count=field('插入空白小节数',1,()=>{});count.min=1;count.max=99;count.step=1;count.onchange=null;
  const error=$('panelError');
  for(const [label,before] of [['在本小节前插入',true],['在本小节后插入',false]]){
    button(session.anchor?.wholeBars?label.replace('本小节','选区'):label,()=>{try{session.insertEmptyBars(Number(count.value),before);$('panel').close();}catch(e){error.textContent=e.message;}},$('panelBody'));
  }
  if(existingGP){
    const range=session.anchor?.wholeBars;
    const first=range?session.firstBar:session.bar,last=range?session.lastBar:session.bar;
    heading('删除小节');
    text('插入和删除会同步修改所有音轨。删除范围为第 '+(first+1)+(first===last?'':'–'+(last+1))+' 小节，可撤销。');
    const remove=button(range?'删除所选小节':'删除本小节',()=>{session.deleteBar();$('panel').close();},$('panelBody'));
    remove.disabled=last-first+1===session.draft.bars.length;
    if(remove.disabled)text('请至少保留一个小节。');
    return;
  }
  heading('小节与复制');
  for(const [label,fn] of [['后插小节',()=>session.insertBar()],[session.anchor?.wholeBars?'删除所选小节':'删除本小节',()=>{session.deleteBar();$('panel').close();}],[session.anchor?'复制选区':'复制本拍位',()=>session.copy('beat')],...(session.anchor?.wholeBars?[]:[['复制本小节',()=>session.copy('bar')]]),['粘贴到后面',()=>{session.paste();$('panel').close();}]])button(label,()=>{fn();if($('panel').open)$('panel').close();},$('panelBody'));
  const bars=session.anchor?.wholeBars?session.draft.bars.slice(session.firstBar,session.lastBar+1):[session.currentBar];
  const scope=bars.length>1?'选区':'本小节';
  // Resolve the bars on change: undo or validation can replace draft objects.
  const changeBars=fn=>session.change(()=>{
    const selected=session.anchor?.wholeBars?session.draft.bars.slice(session.firstBar,session.lastBar+1):[session.currentBar];
    selected.forEach(fn);
  });
  field(scope+' BPM（留 0 使用全曲）',session.currentBar.tempo||0,v=>changeBars(b=>{if(v)b.tempo=v;else delete b.tempo;}));
  heading('第 '+(session.bar+1)+' 小节标记');
  field('段落名称',session.currentBar.section,v=>session.change(()=>session.currentBar.section=v));
  field('反复开始',+session.currentBar.repeatStart,v=>session.change(()=>session.currentBar.repeatStart=!!v),[['否',0],['是',1]]);
  field('反复次数（0 关闭）',session.currentBar.repeatCount,v=>session.change(()=>session.currentBar.repeatCount=v));
  field(scope+'拍号分子',session.currentBar.numerator??session.draft.numerator,v=>changeBars(b=>b.numerator=v));
  field(scope+'拍号分母',session.currentBar.denominator??session.draft.denominator,v=>changeBars(b=>b.denominator=v),[1,2,4,8,16,32].map(n=>[String(n),n]));
};
document.addEventListener('keydown',e=>{
  if(!session||busy||['INPUT','SELECT','TEXTAREA'].includes(document.activeElement.tagName)||$('panel').open)return;
  if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='z'){e.preventDefault();perform(()=>e.shiftKey?session.redo():session.undo());return;}
  if(e.metaKey||e.ctrlKey)return;
  if(/^\d$/.test(e.key)){e.preventDefault();perform(()=>session.inputDigit(Number(e.key)),true);return;}
  const actions={ArrowLeft:()=>move(-1,0,e),ArrowRight:()=>move(1,0,e),ArrowUp:()=>move(0,-1,e),ArrowDown:()=>move(0,1,e),Delete:()=>perform(()=>session.erase()),Backspace:()=>perform(()=>session.erase()),'-':()=>$('shorter').click(),'+':()=>$('longer').click(),',':()=>$('dotKey').click(),'.':()=>$('dotKey').click(),'/':()=>perform(()=>session.split()),Insert:()=>perform(()=>{selecting=false;session.insertBeat(false,true);}),Escape:()=>setSelecting(false)};
  const effects={l:['note','isHammerPullOrigin'],t:['note','isTieDestination'],p:['note','isPalmMute'],s:['note','isStaccato'],a:['note','accentuated'],v:['note','vibrato']};
  if(actions[e.key]){e.preventDefault();actions[e.key]();}else if(effects[e.key.toLowerCase()]){e.preventDefault();perform(()=>session.toggleEffect(...effects[e.key.toLowerCase()]));}else if(e.key.toLowerCase()==='x'){e.preventDefault();perform(()=>session.toggleDeadNote());}
});
for(const [id,name] of [['stringUp','chevron-up'],['stringDown','chevron-down'],['beatLeft','chevron-left'],['beatRight','chevron-right']])$(id).replaceChildren(icon(name));
new GuitarJoystick(document.querySelector('.navButtons'),(dx,dy)=>{
  if(!session||busy||$('panel').open||document.body.classList.contains('reading'))return;
  if(dy&&!(session.string+dy>=1&&session.string+dy<=6))return;
  if(dx>0&&session.bar===session.draft.bars.length-1&&session.beat===session.currentBar.beats.length-1)return;
  perform(()=>session.move(dx,dy,false,selecting));
},()=>surface?.revealSelection());
$('thumbPad').onclick=()=>surface?.revealSelection();
// Keep long-press menus off controls while retaining standard text-field editing.
document.addEventListener('contextmenu',e=>{
  if(e.target.closest?.('button'))e.preventDefault();
});
initTools();
document.addEventListener('visibilitychange',()=>{if(document.hidden)surface?.pause();});window.addEventListener('pagehide',()=>surface?.stop());
send('ready');
