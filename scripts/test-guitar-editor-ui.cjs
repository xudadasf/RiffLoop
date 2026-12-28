const assert=require('node:assert/strict'),http=require('node:http'),fs=require('node:fs/promises'),path=require('node:path');
const pw=require(process.env.RIFFLOOP_PLAYWRIGHT||'playwright');
const root=path.resolve(__dirname,'../RiffLoop/Resources'),schema=require('../RiffLoop/Resources/ScoreEditor/techniques.json'),edit=require('../RiffLoop/Resources/ScoreEditor/editor-state.js');
const fixture={version:3,title:'触屏编辑测试',tempo:70,numerator:4,denominator:4,tuning:[40,45,50,55,59,64],capo:0,program:27,bars:[{...edit.bar(),beats:[edit.beat(),edit.beat(),edit.beat(),edit.beat()]}]};
// A single tool activation waits for the touch double-tap window; the real
// browser events and delayed production action still run before assertions.
async function activateTool(locator,method='click'){
  await locator[method]();
  await locator.page().waitForFunction(()=>!toolHelp.pending);
}
async function capture(page,name){
  if(!process.env.RIFFLOOP_SCREENSHOT_DIR)return;
  await fs.mkdir(process.env.RIFFLOOP_SCREENSHOT_DIR,{recursive:true});
  await page.screenshot({path:path.join(process.env.RIFFLOOP_SCREENSHOT_DIR,name)});
}
// Inspect the actual engraved SVG. TAB lines can be split around fret numbers.
async function expectTimingLines(page,invalid){
  await page.waitForFunction(expected=>{
    const bars=scoreEditor.barRects;
    if(!bars.length||bars.length!==session.draft.bars.length)return false;
    const origin=document.getElementById('engraving').getBoundingClientRect();
    const rows=bars.map(()=>new Set());
    const marked=document.querySelectorAll('#engraving svg [fill="#D3797E" i]');
    for(const element of marked){
      const r=element.getBoundingClientRect();
      if(element.tagName!=='rect'||r.height>3)return false;
      const left=r.left-origin.left,right=r.right-origin.left,y=r.top-origin.top;
      const i=bars.findIndex(({bounds:b})=>left>=b.x-0.5&&right<=b.x+b.w+0.5&&y>=b.y-0.5&&y<=b.y+b.h+0.5);
      if(i<0)return false;
      rows[i].add(Math.round(y*10));
    }
    return rows.every((lines,i)=>lines.size===(expected.includes(i)?11:0));
  },invalid,{timeout:6000});
}
async function checkControls(page){
  const issues=await page.evaluate(()=>{
    const issues=[];
    const dock=document.querySelector('.editDock').getBoundingClientRect();
    for(const tab of document.querySelectorAll('#toolTabs button[role=tab]')){
      tab.click();
      const bounds=document.querySelector('.editDock').getBoundingClientRect();
      if(bounds.top!==dock.top||bounds.height!==dock.height)issues.push(tab.textContent+' 切换后工具区移动');
      for(const b of document.querySelectorAll('button')){
        if(!b.getClientRects().length||b.matches('.scoreTarget'))continue;
        if(b.closest('#toolStrip,.sidebar'))b.scrollIntoView({block:'nearest',inline:'nearest'});
        const r=b.getBoundingClientRect();
        const label=b.getAttribute('aria-label')||b.textContent;
        if(r.width<=0||r.left<-.5||r.right>innerWidth+.5||r.top<-.5||r.bottom>innerHeight+.5)issues.push(label+' 超出屏幕');
        if(b.scrollWidth>b.clientWidth+1||b.scrollHeight>b.clientHeight+1)issues.push(label+' 文字溢出');
        if(!b.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2)))issues.push(label+' 被遮挡');
        if([b,...b.children].some(el=>getComputedStyle(el).userSelect!=='none'))issues.push(label+' 可选字');
      }
    }
    return [...new Set(issues)];
  });
  assert.deepEqual(issues,[]);
}
async function checkParameterSheet(page){
  await page.locator('#techniques').tap();
  await page.getByRole('button',{name:'更多设置',exact:true}).tap();
  const nav=page.getByRole('navigation',{name:'技巧参数分类'});
  await nav.waitFor({state:'visible'});
  await capture(page,`technique-settings-${page.viewportSize().width}.png`);
  const sheet=page.locator('#panel'),close=page.locator('#panelClose');
  const bounds=await sheet.boundingBox(),closeBounds=await close.boundingBox();
  const keys=new Set();
  for(const tab of await nav.getByRole('button').all()){
    await tab.tap();
    assert.deepEqual(await sheet.boundingBox(),bounds,'Switching parameter categories keeps all four edges fixed');
    assert.deepEqual(await close.boundingBox(),closeBounds,'Done stays in the same place');
    assert.equal(await tab.getAttribute('aria-pressed'),'true');
    const size=await tab.boundingBox();
    assert.ok(size.width>=44&&size.height>=44,'Parameter categories have finger-sized targets');
    for(const key of await page.locator('.parameterFields [data-technique]').evaluateAll(els=>els.map(e=>e.dataset.technique)))keys.add(key);
    assert.ok(await page.locator('#panelClose').evaluate(b=>{const r=b.getBoundingClientRect();return b.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2));}),'Close stays reachable');
  }
  assert.deepEqual(keys,new Set(schema.map(s=>s.scope+':'+s.id)));
  await nav.getByRole('button',{name:'效果',exact:true}).tap();
  const last=page.locator('.parameterFields [data-technique]').last();
  await last.scrollIntoViewIfNeeded();
  assert.ok(await last.evaluate(el=>{const r=el.getBoundingClientRect();return el.contains(document.elementFromPoint(r.x+r.width/2,r.y+r.height/2));}),'Last parameter is reachable by scrolling the fields');
  assert.deepEqual(await close.boundingBox(),closeBounds);
  await close.tap();
  await page.locator('#toolSearch').tap();
  const searchBounds=await sheet.boundingBox();
  for(const query of ['击弦','绝对没有这个技巧','']){
    await page.locator('#techniqueQuery').fill(query);
    assert.deepEqual(await sheet.boundingBox(),searchBounds,'Filtering search results cannot move the sheet');
  }
  await page.locator('#panelClose').tap();
}
(async()=>{const server=http.createServer(async(req,res)=>{try{const name=path.resolve(root,'.'+decodeURIComponent(new URL(req.url,'http://localhost').pathname));if(!name.startsWith(root+path.sep))throw Error();const data=await fs.readFile(name);res.setHeader('Content-Type',name.endsWith('.js')?'text/javascript':name.endsWith('.css')?'text/css':name.endsWith('.svg')?'image/svg+xml':name.endsWith('.html')?'text/html':'application/octet-stream');res.end(data);}catch{res.statusCode=404;res.end();}});await new Promise(r=>server.listen(0,'127.0.0.1',r));let browser;try{
browser=await pw.chromium.launch({headless:true,executablePath:process.env.RIFFLOOP_BROWSER});const page=await browser.newPage({viewport:{width:1133,height:744},deviceScaleFactor:2,hasTouch:true});const errors=[];page.on('pageerror',e=>{errors.push(e.message);console.error(e.stack)});await page.addInitScript(()=>{window.messages=[];window.webkit={messageHandlers:{guitarEditor:{postMessage:m=>window.messages.push(m)}}};});
await page.goto(`http://127.0.0.1:${server.address().port}/ScoreEditor/editor.html`);await page.waitForFunction(()=>window.messages.some(m=>m.action==='ready'));
// While the reference is open editing stays live, and stale images cannot cover the current selection.
const reviewPage=await browser.newPage({viewport:{width:1133,height:744},hasTouch:true});
await reviewPage.addInitScript(()=>{window.requests=[];window.webkit={messageHandlers:{guitarEditor:{postMessage:m=>requests.push(m)}}};});
await reviewPage.goto(page.url());
const frame=(id,n)=>({name:'review.pdf',digest:'a'.repeat(64),page:n,region:{id,x:.05,y:.1,width:.9,height:.2}});
const reviewDraft={...fixture,editorPosition:{bar:0,beat:1,string:3},bars:[{...fixture.bars[0],review:['待核对节奏'],source:frame('one',0)},{...fixture.bars[0],source:frame('two',1)},fixture.bars[0],{...fixture.bars[0],source:frame('two',1)}]};
await reviewPage.evaluate(({draft,schema})=>loadGuitarDraft(draft,schema),{draft:reviewDraft,schema});
assert.deepEqual(await reviewPage.evaluate(()=>[session.bar,session.beat,session.string]),[0,1,3]);
assert.equal(await reviewPage.locator('#status').textContent(),'','Review flags do not create a permanent instruction banner');
assert.equal(await reviewPage.locator('#status').evaluate(el=>el.getBoundingClientRect().height),0);
await reviewPage.locator('#review').tap();
assert.equal(await reviewPage.locator('#review').isVisible(),false);
assert.deepEqual(await reviewPage.evaluate(()=>session.currentBar.review),[]);
await reviewPage.locator('#undo').tap();
assert.equal(await reviewPage.locator('#review').isVisible(),true);
await reviewPage.locator('#source').click();
const currentToken=()=>reviewPage.evaluate(()=>requests.filter(m=>m.action==='source').at(-1).token);
const firstToken=await currentToken();
await reviewPage.locator('#next').click();
const secondToken=await currentToken();
assert.ok(secondToken>firstToken);
await reviewPage.evaluate(token=>guitarSourceReply({token,image:'stale',label:'wrong frame'}),firstToken);
assert.equal(await reviewPage.locator('#sourceImage').isVisible(),false);
await reviewPage.evaluate(token=>guitarSourceReply({token,image:'AA==',label:'第 2 页 · 识别框 2',
  width:400,height:100,tabTop:.2,tabHeight:.8,legacyLines:[[.12,.2,.89,.24],[.12,.8,.89,.84]]}),secondToken);
assert.equal(await reviewPage.locator('#sourceMeasure').getAttribute('x1'),'48');
assert.equal(await reviewPage.locator('#sourceMeasure').getAttribute('x2'),'356');
assert.equal(await reviewPage.locator('#sourceMeasure').evaluate(line=>getComputedStyle(line).display!=='none'&&line.getBoundingClientRect().width>0),true);
assert.equal(await reviewPage.locator('#sourceLabel').textContent(),'第 2 页 · 识别框 2');
for(const [width,height] of [[1133,744],[744,1133]]){
  await reviewPage.setViewportSize({width,height});
  const bounds=await reviewPage.evaluate(()=>[document.querySelector('#reference').getBoundingClientRect().bottom,document.querySelector('#scoreViewport').getBoundingClientRect().top]);
  assert.ok(bounds[0]<=bounds[1]+1,'Reference must leave a separate editable viewport');
  const marker=await reviewPage.evaluate(()=>{
    const picture=document.querySelector('#sourceImage').getBoundingClientRect();
    const line=document.querySelector('#sourceMeasure').getBoundingClientRect();
    return {gap:line.top-1.5-picture.bottom,start:(line.left-picture.left)/picture.width,end:(line.right-picture.left)/picture.width};
  });
  assert.ok(marker.gap>=1,'The red stroke must sit entirely outside the original image: '+JSON.stringify(marker));
  assert.ok(Math.abs(marker.start-.12)<.002 && Math.abs(marker.end-.89)<.002,'The external marker must keep the actual bar boundaries');
  const rowPosition=()=>reviewPage.evaluate(()=>{
    const image=$('sourceImage').getBoundingClientRect(),row=$('sourceRowMark').getBoundingClientRect();
    return {leftGap:image.left-row.right,height:(row.top+row.height/2-image.top)/image.height,line:$('sourceMeasure').getAttribute('x1')};
  });
  const firstRow=await rowPosition();
  await reviewPage.locator('#barChoice').selectOption('3');
  const lowerRow=await rowPosition();
  assert.ok(firstRow.leftGap>=1&&lowerRow.leftGap>=1,'The row marker stays outside the image');
  assert.ok(lowerRow.height-firstRow.height>.45&&firstRow.line===lowerRow.line,'Bars with identical widths on two systems need distinct row markers');
  assert.equal(await currentToken(),secondToken,'Moving between rows of the same crop does not reload the source');
  await reviewPage.locator('#barChoice').selectOption('1');
  const layout=await reviewPage.evaluate(()=>({
    referenceTop:document.querySelector('#reference').getBoundingClientRect().top,
    toolbarBottom:document.querySelector('.documentTools').getBoundingClientRect().bottom,
    statusHeight:document.querySelector('#status').getBoundingClientRect().height
  }));
  assert.equal(layout.statusHeight,0,'Opening the reference does not restore the yellow band');
  assert.ok(layout.referenceTop>=layout.toolbarBottom&&layout.referenceTop<=layout.toolbarBottom+12,
    'The reference starts just beneath the toolbar, reclaiming the old instruction area');
}
await reviewPage.locator('#next').click();
assert.equal(await reviewPage.locator('#sourceLabel').textContent(),'此小节没有对应原图');
assert.ok(await reviewPage.locator('#sourcePage').isEnabled());
const untouched=await reviewPage.evaluate(()=>[session.bar,session.beat,session.string,session.revision,$('scoreViewport').scrollTop]);
const localHeight=await reviewPage.locator('#reference').evaluate(el=>el.offsetHeight);
await reviewPage.locator('#sourcePage').tap();
const fullRequest=await reviewPage.evaluate(()=>requests.findLast(m=>m.action==='sourcePage'));
assert.equal(fullRequest.source.page,1,'An unmatched bar may open the nearest original page for review without inventing a bar marker');
assert.equal(await reviewPage.locator('#reference').evaluate(el=>el.offsetHeight),localHeight);
assert.ok(fullRequest.slot.height>100 && fullRequest.slot.height<localHeight);
await reviewPage.evaluate(token=>guitarWholePageReply({token,page:1,count:3,enlarged:false}),fullRequest.token);
await reviewPage.locator('#sourcePageNext').tap();
assert.equal(await reviewPage.evaluate(()=>requests.at(-1).command),'next');
await reviewPage.evaluate(token=>{guitarWholePageReply({token,page:2,count:3,enlarged:true});render();},fullRequest.token);
assert.equal(await reviewPage.locator('#sourcePageLabel').textContent(),'第 3 / 3 页','Manual browsing survives an editor refresh on the same source page');
assert.equal(await reviewPage.locator('#sourcePageFit').textContent(),'整页适配');
await reviewPage.locator('#settings').tap();
await reviewPage.waitForFunction(()=>requests.findLast(m=>m.action==='sourcePageSlot')?.slot===null);
await reviewPage.locator('#panelClose').tap();
await reviewPage.waitForFunction(()=>!!requests.findLast(m=>m.action==='sourcePageSlot')?.slot?.width);
assert.deepEqual(await reviewPage.evaluate(()=>[session.bar,session.beat,session.string,session.revision,$('scoreViewport').scrollTop]),untouched);
for(const dimensions of [{width:1133,height:744},{width:744,height:1133}]){
  await reviewPage.setViewportSize(dimensions);
  const inside=await reviewPage.evaluate(()=>{
    const r=$('reference').getBoundingClientRect(),slot=$('sourcePageSlot').getBoundingClientRect(),score=$('scoreViewport').getBoundingClientRect();
    return {height:r.height,inside:slot.x>=r.x&&slot.right<=r.right&&slot.y>=r.y&&slot.bottom<=r.bottom&&r.bottom<=score.top+1};
  });
  assert.ok(inside.inside&&inside.height<dimensions.height*.3);
}
await reviewPage.locator('#barChoice').selectOption('0');
const firstPage=await reviewPage.evaluate(()=>requests.findLast(m=>m.action==='sourcePage'));
assert.equal(firstPage.source.page,0);
await reviewPage.evaluate(token=>guitarWholePageReply({token,page:2,count:3}),fullRequest.token);
assert.ok((await reviewPage.locator('#sourcePageLabel').textContent()).includes('读取第 1 页'),'Out-of-order old page cannot take over the slot');
await reviewPage.locator('#source').click();
assert.equal(await reviewPage.locator('#reference').isVisible(),false);
assert.equal(await reviewPage.evaluate(()=>requests.some(m=>m.action==='closeSourcePage')),true);
await reviewPage.evaluate(()=>{
  session.change(d=>{d.bars=[3,5,4].map(count=>({...GuitarEdit.bar(),beats:Array.from({length:count},
    ()=>({...GuitarEdit.beat(),notes:[GuitarEdit.note(2,8)]}))}));});
  render();
});
await expectTimingLines(reviewPage,[0,1]);
await reviewPage.setViewportSize({width:1133,height:744});
await expectTimingLines(reviewPage,[0,1]);
await reviewPage.locator('#barChoice').selectOption('0');
assert.match(await reviewPage.locator('#timing').textContent(),/3 \/ 4 拍 · 时值未齐/);
await reviewPage.locator('#tab-beat').tap();
await activateTool(reviewPage.locator('#fill'),'tap');
await expectTimingLines(reviewPage,[1]);
await reviewPage.locator('#undo').tap();
await expectTimingLines(reviewPage,[0,1]);
await reviewPage.locator('#redo').tap();
await expectTimingLines(reviewPage,[1]);
await reviewPage.locator('#exportGP').tap();
assert.match(await reviewPage.locator('#status').textContent(),/第 2 小节/);
assert.equal(await reviewPage.evaluate(()=>requests.some(m=>m.action==='exportGP')),false);
await reviewPage.locator('#save').tap();
assert.equal(await reviewPage.evaluate(()=>requests.at(-1).action),'save','Invalid measures still allow progress saves');
assert.deepEqual(await reviewPage.evaluate(()=>requests.at(-1).draft.editorPosition),await reviewPage.evaluate(()=>({bar:session.bar,beat:session.beat,string:session.string})));
await reviewPage.evaluate(()=>guitarReply({saved:true}));
await reviewPage.locator('#barChoice').selectOption('1');
assert.match(await reviewPage.locator('#timing').textContent(),/5 \/ 4 拍 · 时值未齐/);
await activateTool(reviewPage.locator('#deleteBeat'),'tap');
await expectTimingLines(reviewPage,[]);
await reviewPage.locator('#exportGP').tap();
assert.equal(await reviewPage.evaluate(()=>requests.at(-1).action),'exportGP','A corrected score reaches explicit export');
await reviewPage.close();
// The native bridge loads the draft asynchronously. Static HTML controls must
// not accept a tap before the draft and its final layout are available.
assert.equal(await page.locator('#bars').isVisible(),false,'Editing controls wait for the draft');
assert.equal(await page.locator('#close').isVisible(),true,'Return remains available during loading');
await page.evaluate(({fixture,schema})=>loadGuitarDraft(fixture,schema),{fixture,schema});
await page.waitForSelector('.scoreTarget');
const target=(bar,beat,string)=>page.locator(`.scoreTarget[data-bar="${bar}"][data-beat="${beat}"][data-string="${string}"]`);
await target(0,0,3).tap();
await page.locator('#toolSearch').tap();
await page.locator('#techniqueQuery').fill('闷音扫弦');
await page.locator('#techniqueResults').getByRole('button',{name:'死音 X',exact:true}).tap();
const mutedTarget=page.getByRole('button',{name:'第 1 小节 第 1 拍位 第 3 弦 死音 X',exact:true});
await mutedTarget.waitFor();
assert.equal(await mutedTarget.textContent(),'','Unknown-fret overlay must never cover the engraved X');
assert.ok(await page.locator('#engraving svg text').evaluateAll(es=>es.some(e=>e.textContent.toLowerCase()==='x')));
await activateTool(page.getByRole('button',{name:'死音 X',exact:true}),'tap');
assert.equal(await page.evaluate(()=>session.currentBeat.notes.length),0,'Tapping the same X tool restores the empty string');
await target(0,0,3).tap();await page.keyboard.press('x');
assert.equal(await page.evaluate(()=>session.currentNote.effects.isDead),1,'External keyboard X uses the same note entry as touch');
await page.locator('#undo').tap();
assert.equal(await page.evaluate(()=>session.currentBeat.notes.length),0);
await page.evaluate(()=>{window.firstBarOption=document.querySelector('#barChoice option');});
await target(0,0,2).click();
assert.ok(await page.evaluate(()=>firstBarOption===document.querySelector('#barChoice option')),'Moving the cursor keeps the bar menu intact');
await page.locator('#keypad button').filter({hasText:/^1$/}).click();await page.waitForTimeout(1350);await page.locator('#keypad button').filter({hasText:/^3$/}).click();
assert.equal(await page.evaluate(()=>session.currentNote.fret),13);assert.equal(await page.evaluate(()=>session.currentNote.string),2);
await page.locator('#beatRight').click();
await page.waitForFunction(()=>scoreEditor.api.renderer.boundsLookup.findBeats(scoreEditor.score.tracks[0].staves[0].bars[0].voices[0].beats[0])?.some(b=>b.notes?.length));
const staffHead=await page.evaluate(()=>{const b=scoreEditor.score.tracks[0].staves[0].bars[0].voices[0].beats[0],bounds=scoreEditor.api.renderer.boundsLookup.findBeats(b).filter(b=>b.notes?.length).sort((a,b)=>a.barBounds.visualBounds.y-b.barBounds.visualBounds.y)[0].notes[0].noteHeadBounds,r=document.querySelector('#engraving').getBoundingClientRect();return {x:r.left+bounds.x+bounds.w/2,y:r.top+bounds.y+bounds.h/2};});
await page.mouse.click(staffHead.x,staffHead.y);assert.deepEqual(await page.evaluate(()=>[session.beat,session.string,session.currentNote?.fret]),[0,2,13],'Single tapping the staff still selects its TAB note');
assert.equal(await page.locator('.sidebar #insertMenu, .sidebar #appliedTechniques').count(),0);
await page.locator('#tab-beat').click();await activateTool(page.locator('#insertBefore'),'click');assert.equal(await page.evaluate(()=>session.currentBar.beats.length),5);assert.equal(await page.evaluate(()=>session.currentNote.fret),null);await page.getByRole('button',{name:'8',exact:true}).click();assert.deepEqual(await page.evaluate(()=>session.currentBar.beats.slice(0,2).map(b=>b.notes[0].fret)),[8,13]);await page.locator('#undo').click();await page.locator('#undo').click();assert.equal(await page.evaluate(()=>session.currentBar.beats.length),4);await page.locator('#redo').click();assert.equal(await page.evaluate(()=>session.currentBar.beats.length),5);await page.locator('#undo').click();
await activateTool(page.locator('#insertRestBefore'),'click');assert.equal(await page.evaluate(()=>session.currentBeat.notes.length),0);assert.equal(await page.evaluate(()=>session.currentBar.beats[1].notes[0].fret),13);await page.locator('#undo').click();
await page.locator('#techniques').click();await activateTool(page.getByRole('button',{name:'掌根闷音 P.M.',exact:true}),'click');assert.equal(await page.locator('#panel').evaluate(e=>e.open),false,'Common techniques leave the score available');
assert.equal(await page.evaluate(()=>session.currentNote.effects.isPalmMute),1);await activateTool(page.getByRole('button',{name:'掌根闷音 P.M.',exact:true}),'click');assert.equal(await page.evaluate(()=>session.currentNote.effects.isPalmMute),0);await activateTool(page.getByRole('button',{name:'掌根闷音 P.M.',exact:true}),'click');
await page.locator('#tab-note').click();await activateTool(page.getByRole('button',{name:'全音推弦',exact:true}),'click');
assert.equal(await page.evaluate(()=>session.currentNote.bend.length),2);
await activateTool(page.locator('#appliedTechniques'),'click');assert.equal(await page.locator('[data-applied="note:isPalmMute"]').count(),1);
await page.locator('[data-applied="note:bend"]').getByRole('button',{name:'修改',exact:true}).click();
await page.getByLabel('控制点 2 变化半音',{exact:true}).fill('1.5');await page.getByLabel('控制点 2 变化半音',{exact:true}).press('Tab');assert.equal(await page.evaluate(()=>session.currentNote.bend[1].value),3);
await page.getByRole('button',{name:'添加控制点',exact:true}).click();assert.equal(await page.evaluate(()=>session.currentNote.bend.length),3);
await capture(page,'curve-editor.png');
await page.getByRole('button',{name:'全音',exact:true}).click();assert.equal(await page.getByLabel('控制点 2 变化半音',{exact:true}).inputValue(),'2','Preset refreshes editable points');await page.locator('#panelClose').click();
await activateTool(page.locator('#appliedTechniques'),'click');await page.locator('[data-applied="note:isPalmMute"]').getByRole('button',{name:'取消',exact:true}).click();assert.equal(await page.evaluate(()=>session.currentNote.effects.isPalmMute),undefined);assert.equal(await page.evaluate(()=>session.currentNote.bend.length),2,'Removing PM keeps the bend');
await page.locator('#panelClose').click();await page.locator('#undo').click();assert.equal(await page.evaluate(()=>session.currentNote.effects.isPalmMute),1);
await activateTool(page.locator('#appliedTechniques'),'click');await capture(page,'applied-techniques.png');await page.locator('#panelClose').click();
await page.locator('#bars').click();await page.getByLabel('插入空白小节数',{exact:true}).fill('2');await page.getByRole('button',{name:'在本小节后插入',exact:true}).click();assert.equal(await page.evaluate(()=>session.draft.bars.length),3);await page.locator('#undo').click();assert.equal(await page.evaluate(()=>session.draft.bars.length),1);
// Reflow's delete is deliberately two-stage: note -> rest -> removed beat.
await page.locator('#tab-beat').click();await activateTool(page.locator('#insertAfter'),'click');await page.getByRole('button',{name:'7',exact:true}).click();
await page.locator('#deleteNote').click();assert.equal(await page.evaluate(()=>session.currentBar.beats.length),5);assert.equal(await page.evaluate(()=>session.currentBeat.notes.length),0);
await page.locator('#deleteNote').click();assert.equal(await page.evaluate(()=>session.currentBar.beats.length),4);
await page.locator('#beatLeft').click();await page.locator('#shiftKey').click();await page.locator('#beatRight').click();await page.locator('#techniques').click();
await activateTool(page.getByRole('button',{name:'掌根闷音 P.M.',exact:true}),'click');assert.equal(await page.locator('.scoreTarget.inRange').count(),12);await page.locator('#shiftKey').click();
await target(0,0,2).click();
const soundFont=await fs.readFile(path.join(root,'GpWeb/soundfont/sonivox.sf3'));await page.evaluate(b=>loadEditorSoundFont(b),soundFont.toString('base64'));await page.waitForFunction(()=>!document.getElementById('play').disabled,{timeout:30000});
await page.evaluate(()=>{const o=scoreEditor.api.player.output;window.audioProbe=o.context.createAnalyser();audioProbe.fftSize=2048;o.riffloopDestination.connect(audioProbe);const silent=o.context.createGain();silent.gain.value=0;audioProbe.connect(silent);silent.connect(o.context.destination);});
await page.locator('#play').click();await page.waitForFunction(()=>{const samples=new Float32Array(audioProbe.fftSize);audioProbe.getFloatTimeDomainData(samples);return samples.some(x=>Math.abs(x)>0.000001)});await page.waitForFunction(()=>scoreEditor.api.playerState===1&&scoreEditor.api.tickPosition>100);
await page.locator('#play').click();const paused=await page.evaluate(()=>scoreEditor.api.tickPosition);await page.waitForTimeout(350);assert.equal(await page.evaluate(()=>scoreEditor.api.playerState),0);assert.ok(Math.abs(await page.evaluate(()=>scoreEditor.api.tickPosition)-paused)<=2,'Paused MIDI position must remain fixed (integer tick rounding)');assert.equal(await page.evaluate(()=>scoreEditor.api.player.output.riffloopDestination.gain.value),0,'Pause immediately silences the audio gate');
await page.locator('#play').click();await page.locator('#stop').click();await page.waitForTimeout(350);assert.equal(await page.evaluate(()=>scoreEditor.api.playerState),0);assert.ok(await page.evaluate(()=>scoreEditor.api.tickPosition)<=1,'Stop returns to the first MIDI tick');assert.equal(await page.evaluate(()=>scoreEditor.api.player.output.riffloopDestination.gain.value),0);
await page.locator('#keypad button').filter({hasText:/^5$/}).click();await page.waitForFunction(()=>!document.getElementById('play').disabled);await page.locator('#play').click();await page.waitForFunction(()=>scoreEditor.api.playerState===1&&scoreEditor.api.tickPosition>100);await page.locator('#stop').click();
await page.locator('#save').click();assert.equal(await page.evaluate(()=>messages.at(-1).action),'save');await page.evaluate(()=>guitarReply({saved:true,message:'已保存同一份曲谱'}));assert.equal(await page.locator('#save').textContent(),'已保存');assert.ok(await page.locator('#exportGP').isVisible());
// A synthetic multi-system score checks hit positions and the real mini layout.
await page.evaluate(()=>{session.change(d=>{d.title='电吉他编辑与试听';d.bars=Array.from({length:8},(_,i)=>({...GuitarEdit.bar(),section:i===0?'前奏':i===4?'主歌':'',beats:Array.from({length:8},(_,j)=>({...GuitarEdit.beat(8),notes:[GuitarEdit.note(j<4?2:3,[8,10,8,10,6,8,6,8][j])]}))}));d.bars[0].beats[2].notes.push(GuitarEdit.note(4,19));d.bars[2].beats[0].notes=[{string:4,effects:{},bend:[],review:['待核对']}];d.bars[0].beats[0].notes[0].effects.isHammerPullOrigin=1;d.bars[1].beats[3].notes[0].effects.vibrato=1;});session.bar=0;session.beat=1;session.string=2;render();});
await page.waitForSelector('.scoreTarget[data-bar="7"]');assert.equal(await target(2,0,4).textContent(),'?', 'Swift omitted nil frets remain visible as unknown notes');await target(0,1,2).click();assert.equal(await page.evaluate(()=>session.currentNote.fret),10);
await page.waitForFunction(()=>!document.getElementById('play').disabled);await page.locator('#techniques').click();
// Replay a real touch scroll over an engraved note. Pointer-down must not pick.
const touch=await page.context().newCDPSession(page);const hit=await target(0,2,2).boundingBox();
const barPoint=async(bar,beat=2,string=6)=>{
  const bounds=await target(bar,beat,string).boundingBox();
  return {x:bounds.x+bounds.width/2,y:bounds.y+bounds.height/2};
};
const firstPoint=await barPoint(0),secondPoint=await barPoint(1);
const startHold=async(point,mode='bars')=>{
  await touch.send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[point]});
  await page.waitForFunction(mode=>mode==='notes'?session.noteRange:session.anchor?.wholeBars,mode);
};
// A one-note range lists its outbound H/P even when its destination is outside
// the range. Removing that displayed row must actually remove the marking.
await startHold(await barPoint(0,0,2),'notes');
await touch.send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
await activateTool(page.locator('#appliedTechniques'),'tap');
await page.locator('[data-applied="note:isHammerPullOrigin"]').getByRole('button',{name:'取消',exact:true}).tap();
assert.equal(await page.locator('[data-applied="note:isHammerPullOrigin"]').count(),0);
assert.equal(await page.evaluate(()=>session.currentNote.effects.isHammerPullOrigin),undefined);
await page.locator('#panelClose').tap();await page.locator('#undo').tap();
await target(0,1,2).tap();
// Drag backwards over three printed frets; the simultaneous fourth-string note stays out.
await touch.send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[await barPoint(0,3,2)]});
await page.evaluate(()=>scoreEditor.drawTargets());
await page.waitForFunction(()=>session.noteRange);
await touch.send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:[await barPoint(0,1,2)]});
await touch.send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
assert.equal(await page.locator('#selection').textContent(),'已选 3 个音符');
assert.equal(await page.locator('.scoreTarget.noteInRange').count(),3);
assert.equal(await page.locator('.selectedHead:visible').count(),3);
await page.locator('#selectMode').tap();
await target(0,2,2).tap();
assert.equal(await page.locator('#selection').textContent(),'已选 2 个音符');
await target(0,2,4).tap();
assert.equal(await page.locator('#selection').textContent(),'已选 3 个音符');
await page.locator('#editMode').tap();
assert.equal(await page.locator('#selection').textContent(),'已选 3 个音符');
await activateTool(page.getByRole('button',{name:'掌根闷音 P.M.',exact:true}),'tap');
assert.deepEqual(await page.evaluate(()=>session.currentBar.beats.slice(0,4).map(b=>b.notes.map(n=>n.effects.isPalmMute||0))),[[0],[1],[0,1],[1]]);
await page.locator('#undo').tap();
await target(0,1,2).tap();
// A staff notehead starts the same note selection.
const headPoint=await page.evaluate(()=>{
  const note=scoreEditor.notesByBar[0].find(n=>n.beat===1&&n.string===2).boxes[1];
  const rect=document.querySelector('#engraving').getBoundingClientRect();
  return {x:rect.left+note.x,y:rect.top+note.y};
});
await startHold(headPoint,'notes');
await touch.send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
assert.equal(await page.locator('#selection').textContent(),'已选 1 个音符');
await target(0,1,2).tap();
await startHold(secondPoint);
await touch.send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:[firstPoint]});
await touch.send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
assert.deepEqual(await page.evaluate(()=>[session.firstBar,session.lastBar,session.selectedBeats.length]),[0,1,16]);
assert.equal(await page.locator('.barRanges>div:visible').count(),2);
await activateTool(page.getByRole('button',{name:'掌根闷音 P.M.',exact:true}),'click');
assert.ok(await page.evaluate(()=>session.targets('note').every(n=>n.effects.isPalmMute===1)));
await page.locator('#copyBeat').click();
await page.locator('#pasteBeat').click();
assert.deepEqual(await page.evaluate(()=>session.draft.bars.slice(0,2)),await page.evaluate(()=>session.draft.bars.slice(2,4)));
await page.locator('#undo').click();
await page.locator('#undo').click();
await target(0,1,2).tap();
await startHold(firstPoint);
await touch.send('Input.dispatchTouchEvent',{type:'touchCancel',touchPoints:[]});
assert.deepEqual(await page.evaluate(()=>[session.bar,session.beat,session.anchor]),[0,1,null]);
const beforeTouch=await page.evaluate(()=>[session.bar,session.beat,session.string]);
await touch.send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[{x:hit.x+15,y:hit.y+hit.height/2}]});
assert.deepEqual(await page.evaluate(()=>[session.bar,session.beat,session.string]),beforeTouch,'Finger-down is not selection');
for(let step=1;step<=6;step++)await touch.send('Input.dispatchTouchEvent',{type:'touchMove',touchPoints:[{x:hit.x+15,y:hit.y+hit.height/2-step*18}]});
// Pause before lifting the finger so a fling cannot consume the next tap.
await page.waitForTimeout(180);
await touch.send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
await page.waitForTimeout(350);
assert.deepEqual(await page.evaluate(()=>[session.bar,session.beat,session.string]),beforeTouch,'Scroll must not pick or extend notes');
assert.ok(await page.locator('#scoreViewport').evaluate(e=>e.scrollTop)>40,'Touch scroll moved the page');
await page.locator('#scoreViewport').evaluate(e=>e.scrollTop=600);
const scrolled=await page.locator('#scoreViewport').evaluate(e=>e.scrollTop);
assert.ok(scrolled>40,'Touch scrolling remains available');await page.locator('#tab-note').click();
assert.equal(await page.locator('#scoreViewport').evaluate(e=>e.scrollTop),scrolled,'Switching tools must not pull the page back to the edit cursor');
// A musician can scroll elsewhere while the cursor remains on the previous
// line. Adding, removing or undoing a technique must preserve that viewport.
await page.locator('#techniques').tap();
assert.equal(await page.locator('#techniques').getAttribute('aria-selected'),'true');
const palm=page.getByRole('button',{name:'掌根闷音 P.M.',exact:true});
for(const [action,muted] of [[()=>activateTool(palm,'tap'),true],[()=>activateTool(palm,'tap'),false],[()=>page.locator('#undo').tap(),true]]){
  const selected=await page.evaluate(()=>[session.bar,session.beat,session.string]);
  await action();
  assert.equal(await page.evaluate(()=>Boolean(session.targets('note')[0].effects.isPalmMute)),muted);
  await page.waitForFunction(()=>scoreEditor.barRects.length===session.draft.bars.length);
  assert.equal(await page.locator('#scoreViewport').evaluate(e=>e.scrollTop),scrolled,'Technique edits preserve the visible score position');
  assert.deepEqual(await page.evaluate(()=>[session.bar,session.beat,session.string]),selected);
}
await page.locator('#undo').tap();await page.locator('#tab-note').tap();
await page.locator('#shiftKey').click();assert.equal(await page.locator('#scoreViewport').evaluate(e=>e.scrollTop),scrolled,'Range mode does not move the page');await page.evaluate(()=>guitarReply({saved:true}));assert.equal(await page.locator('#scoreViewport').evaluate(e=>e.scrollTop),scrolled,'Saved reply does not move the page');await page.locator('#shiftKey').click();
// Push from the centre with a real touch. Neutral, release and cancel stop repetition.
await target(0,1,2).tap();
const stick=await page.locator('.navButtons').boundingBox();
const center={x:stick.x+stick.width/2,y:stick.y+stick.height/2};
const right={x:center.x+stick.width*.46,y:center.y};
const down={x:center.x,y:center.y+stick.height*.45};
const gesture=(type,point)=>touch.send('Input.dispatchTouchEvent',{type,touchPoints:point?[point]:[]});
await gesture('touchStart',center);
await gesture('touchMove',right);
assert.equal(await page.evaluate(()=>session.beat),2);
await page.waitForTimeout(260);
assert.equal(await page.evaluate(()=>session.beat),2,'First step has a deliberate pause');
await page.waitForFunction(()=>session.beat>=4);
await gesture('touchMove',center);
const rested=await page.evaluate(()=>session.beat);await page.waitForTimeout(450);
assert.equal(await page.evaluate(()=>session.beat),rested);
await gesture('touchMove',down);
await gesture('touchEnd');
assert.deepEqual(await page.evaluate(()=>[session.string,session.anchor]),[3,null]);
await page.waitForTimeout(500);
assert.equal(await page.evaluate(()=>session.string),3);
await gesture('touchStart',right);await gesture('touchCancel');
const cancelled=await page.evaluate(()=>session.beat);await page.waitForTimeout(500);
assert.equal(await page.evaluate(()=>session.beat),cancelled);
await target(7,7,3).tap();await gesture('touchStart',right);
await page.waitForTimeout(650);await gesture('touchEnd');
assert.deepEqual(await page.evaluate(()=>[session.draft.bars.length,session.beat]),[8,7],'Holding at the end cannot create measures');
assert.equal(await page.locator('#toolTabs [role=tab]').count(),8);
await page.locator('#selectMode').click();
const oldRange=await page.evaluate(()=>JSON.stringify([session.bar,session.beat,session.string,session.anchor]));
await target(7,0,2).evaluate(el=>{el.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true,pointerId:90,clientX:100,clientY:100}));window.dispatchEvent(new PointerEvent('pointercancel',{bubbles:true,pointerId:90}));el.click();});
assert.equal(await page.evaluate(()=>JSON.stringify([session.bar,session.beat,session.string,session.anchor])),oldRange,'Cancelled drag and compatibility click never extend selection');
await page.locator('#editMode').click();await target(7,0,2).tap();assert.equal(await page.evaluate(()=>session.bar),7,'A fresh single tap still selects after a cancelled gesture');

await capture(page,'editor-mini.png');

await checkControls(page);
await checkParameterSheet(page);
await page.locator('#barChoice').selectOption('7');await page.waitForTimeout(100);
const reached=await target(7,0,2).boundingBox();assert.ok(reached.y>100&&reached.y<480,'Bar navigation brings selection above floating controls');
await page.evaluate(()=>{window.rotated=false;scoreEditor.api.renderFinished.on(()=>setTimeout(()=>window.rotated=true,100));});await page.setViewportSize({width:744,height:1133});await page.waitForFunction(()=>window.rotated);await page.waitForFunction(()=>{const r=document.querySelector('.scoreTarget[data-bar="7"][data-beat="0"][data-string="2"]')?.getBoundingClientRect();return r&&r.y>160&&r.y<680});assert.ok(await page.evaluate(()=>document.querySelector('#keypad').getBoundingClientRect().right<=innerWidth),'Portrait keypad stays on screen');await capture(page,'editor-portrait.png');
await checkControls(page);
await checkParameterSheet(page);
await page.locator('#settings').click();
const title=page.getByLabel('曲名',{exact:true});
await title.focus();await title.press('Control+a');
assert.equal(await title.evaluate(el=>el.value.slice(el.selectionStart,el.selectionEnd)),await title.inputValue());
await page.locator('#panelClose').click();
await page.locator('#tab-beat').dblclick();
assert.equal(await page.evaluate(()=>window.getSelection().toString()),'','Double tapping a tool cannot copy its caption');
assert.equal(await page.locator('#tab-beat span').evaluate(el=>el.dispatchEvent(new MouseEvent('contextmenu',{bubbles:true,cancelable:true}))),false);
assert.equal(await page.locator('img.toolIcon').evaluateAll(images=>images.every(i=>i.complete&&i.naturalWidth>0)),true,'All bundled icons load');assert.deepEqual(errors,[]);const overflow=await page.evaluate(()=>document.documentElement.scrollWidth>innerWidth);assert.equal(overflow,false,'No page-level horizontal overflow');
console.log('iPad mini: direct score/string selection, frets, techniques, local bars, real playback/pause/stop and one Save passed');

// The player hears the same attacks as the saved GP; touch targets still follow written beats.
await page.evaluate(()=>{
  scoreEditor.api.midiLoad.on(file=>{window.trillNotes=file.tracks.flatMap(t=>t.events)
    .filter(e=>e instanceof alphaTab.midi.NoteOnEvent).map(e=>[e.tick,e.noteKey]);});
  session.change(d=>{d.bars=[{...GuitarEdit.bar(),beats:[7,8,10,12].map(f=>({...GuitarEdit.beat(),notes:[GuitarEdit.note(1,f)]}))}];
    d.bars[0].beats[0].notes[0].effects={trillValue:9,trillSpeed:32,harmonicType:1};});
  session.clearSelection();session.bar=0;session.beat=0;session.string=1;render();
});
await page.waitForFunction(()=>window.trillNotes?.some(([tick,key])=>tick===120&&key===73)&&!document.getElementById('play').disabled);
assert.deepEqual(await page.evaluate(()=>trillNotes.filter(n=>n[0]<960)),[83,73,83,73,83,73,83,73].map((key,i)=>[i*120,key]));
await page.waitForFunction(()=>document.querySelectorAll('.scoreTarget[data-string="1"]').length===4);
await target(0,1,1).tap();
assert.equal(await page.evaluate(()=>scoreEditor.api.tickPosition),960,'Tapping the note after the trill seeks to the second written beat');
await page.locator('#play').tap();await page.waitForFunction(()=>scoreEditor.api.playerState===1&&scoreEditor.api.tickPosition>960);
await page.locator('#stop').tap();assert.deepEqual(errors,[]);

const gpPage=await browser.newPage({viewport:{width:1133,height:744},hasTouch:true});
await gpPage.addInitScript(()=>{window.messages=[];window.webkit={messageHandlers:{guitarEditor:{postMessage:m=>messages.push(m)}}};});
await gpPage.goto(page.url());await gpPage.waitForFunction(()=>window.messages.some(m=>m.action==='ready'));
await gpPage.evaluate(({fixture,schema})=>{
  const a=alphaTab,m=a.model;
  const d={...fixture,bars:Array.from({length:12},()=>({...GuitarEdit.bar(),beats:[8,8,11,8].map(f=>({...GuitarEdit.beat(),notes:[GuitarEdit.note(1,f)]}))}))};
  const score=GuitarDraftCore.makeScore(a,d,schema),other=GuitarDraftCore.makeScore(a,d,schema).tracks[0];
  other.name='Bass reference';score.addTrack(other);
  for(const bar of score.tracks[0].staves[0].bars){
    const v=new m.Voice();bar.addVoice(v);
    const b=new m.Beat();v.addBeat(b);b.duration=1;const n=new m.Note();n.string=4;n.fret=9;b.addNote(n);
  }
  score.finish(new a.Settings());
  const bytes=new a.exporter.Gp7Exporter().export(score,new a.Settings()),zip=fflate.unzipSync(bytes);
  zip['Content/keep.bin']=new Uint8Array([255,0,13,87,71]);
  const encoded=fflate.zipSync(zip);window.fixtureGP=encoded;
  loadExistingGuitarGP(btoa(String.fromCharCode(...encoded)),schema);
},{fixture,schema});
await gpPage.keyboard.press('Escape');
await gpPage.waitForFunction(()=>messages.some(m=>m.action==='close'),{},{timeout:2000});
// A linked original remains available to review even if edits changed every GP bar.
await gpPage.evaluate(({schema,draft})=>loadExistingGuitarGP(btoa(String.fromCharCode(...fixtureGP)),schema,draft),{schema,draft:reviewDraft});
await gpPage.getByRole('button',{name:'Electric Guitar · 声部 1',exact:true}).tap();
await gpPage.locator('.scoreTarget[data-bar="11"]').first().waitFor();
assert.equal(await gpPage.locator('#review').isVisible(),false);
for(const id of ['bars','keypadToggle']){
  await gpPage.locator('#'+id+' img').evaluate(img=>img.decode());
}
await gpPage.locator('#keypadToggle').tap();
assert.equal(await gpPage.locator('#keypad').isVisible(),false);
await gpPage.locator('#keypadToggle').tap();
await gpPage.locator('#bars').tap();
await gpPage.getByRole('button',{name:'删除本小节',exact:true}).tap();
assert.equal(await gpPage.evaluate(()=>GuitarGP.open(GuitarGP.save(existingGP,session.draft),schema).score.masterBars.length),11);
await gpPage.locator('#undo').tap();
await gpPage.evaluate(()=>{session.selectBars(0,11);render();});
await gpPage.locator('#bars').tap();
assert.equal(await gpPage.getByRole('button',{name:'删除所选小节'}).isDisabled(),true);
await gpPage.locator('#panelClose').tap();
await gpPage.evaluate(()=>{session.selectBars(1,3);render();});
await gpPage.locator('#bars').tap();
await gpPage.getByRole('button',{name:'删除所选小节'}).tap();
assert.equal(await gpPage.evaluate(()=>session.draft.bars.length),9);
await gpPage.locator('#undo').tap();
await gpPage.evaluate(()=>{session.clearSelection();session.bar=0;render();});
await gpPage.locator('#bars').tap();
await gpPage.getByRole('button',{name:'在本小节后插入'}).tap();
assert.equal(await gpPage.evaluate(()=>GuitarGP.open(GuitarGP.save(existingGP,session.draft),schema).score.masterBars.length),13);
await gpPage.locator('#undo').tap();
assert.equal(await gpPage.evaluate(()=>session.draft.bars.length),12);
await gpPage.locator('#source').tap();
assert.equal(await gpPage.locator('#sourceLabel').textContent(),'此小节没有对应原图');
await gpPage.locator('#sourcePage').tap();
assert.equal(await gpPage.evaluate(()=>messages.findLast(m=>m.action==='sourcePage').source.region.id),'one');
await gpPage.locator('#source').tap();
await gpPage.locator('#techniques').tap();
const gpScroll=await gpPage.locator('#scoreViewport').evaluate(el=>{el.scrollTop=400;return el.scrollTop;});
assert.ok(gpScroll>50);
for(let i=0;i<2;i++){
  await activateTool(gpPage.getByRole('button',{name:'掌根闷音 P.M.',exact:true}),'tap');
  await gpPage.waitForFunction(()=>scoreEditor.barRects.length===session.draft.bars.length);
  assert.equal(await gpPage.locator('#scoreViewport').evaluate(el=>el.scrollTop),gpScroll,'Imported GP stays at the same scroll position');
}
await gpPage.locator('#scoreViewport').evaluate(el=>{el.scrollTop=0;});
await gpPage.locator('#tab-beat').tap();
await activateTool(gpPage.locator('#insertRestBefore'),'tap');
await expectTimingLines(gpPage,[0]);
await gpPage.locator('#undo').tap();
await expectTimingLines(gpPage,[]);
await gpPage.locator('.scoreTarget[data-beat="1"][data-string="1"]').first().tap();
await gpPage.locator('#keypad button').filter({hasText:/^7$/}).tap();
await gpPage.locator('#tab-harmonic').tap();await activateTool(gpPage.getByRole('button',{name:'自然泛音',exact:true}),'tap');
await activateTool(gpPage.getByRole('button',{name:'泛音音高',exact:true}),'tap');assert.equal(await gpPage.locator('#panelBody').getByLabel('泛音音高',{exact:true}).inputValue(),'7');await gpPage.locator('#panelClose').tap();
await gpPage.locator('#techniques').tap();await activateTool(gpPage.getByRole('button',{name:'踏板踩下 Ped.',exact:true}),'tap');
await gpPage.locator('.scoreTarget[data-beat="3"][data-string="1"]').first().tap();await activateTool(gpPage.getByRole('button',{name:'踏板松开 ✱',exact:true}),'tap');
await gpPage.locator('#save').tap();
const inspected=await gpPage.evaluate(()=>{
  const msg=messages.findLast(x=>x.action==='saveGP');if(!msg)throw Error(document.getElementById('status').textContent);
  const bytes=Uint8Array.from(atob(msg.file),c=>c.charCodeAt(0)),score=alphaTab.importer.ScoreLoader.loadScoreFromBytes(bytes,new alphaTab.Settings());
  const zip=fflate.unzipSync(bytes),original=fflate.unzipSync(fixtureGP);
  for(const key of Object.keys(original))if(key!=='Content/score.gpif'&&String(zip[key])!==String(original[key]))throw Error('Changed '+key);
  const bars=score.tracks.map(t=>t.staves[0].bars[0]);
  return [bars[0].voices[0].beats.map(b=>b.notes[0].fret),bars[1].voices[0].beats.map(b=>b.notes[0].fret),bars[0].voices[1].beats[0].notes[0].fret,bars[0].voices[0].beats[1].notes[0].realValue,bars[0].sustainPedals.map(p=>[p.ratioPosition,p.pedalType])];
});
assert.deepEqual(inspected,[[8,7,11,8],[8,8,11,8],9,83,[[.25,0],[.75,2]]]);
await gpPage.evaluate(()=>guitarReply({saved:true}));await gpPage.locator('#save').tap();
assert.equal(await gpPage.evaluate(()=>{const saved=messages.filter(x=>x.action==='saveGP');return saved.length===2&&saved[0].file===saved[1].file;}),true);
await gpPage.close();console.log('Existing GP: touch edit, save twice, harmonic pitch, pedals, second voice, other track and ZIP attachments passed');
}finally{if(browser){const active=browser.contexts()[0]?.pages()[0];if(active){await capture(active,'editor-latest.png').catch(()=>{});}await browser.close();}await new Promise(r=>server.close(r));}})().catch(e=>{console.error(e.stack);process.exitCode=1;});
