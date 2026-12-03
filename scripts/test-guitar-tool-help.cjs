const assert=require('node:assert/strict'),http=require('node:http'),fs=require('node:fs/promises'),path=require('node:path');
const pw=require(process.env.RIFFLOOP_PLAYWRIGHT||'playwright');
const root=path.resolve(__dirname,'../RiffLoop/Resources');
const schema=require('../RiffLoop/Resources/ScoreEditor/techniques.json');
const edit=require('../RiffLoop/Resources/ScoreEditor/editor-state.js');
const fixture={version:3,title:'技巧触控回归',tempo:70,numerator:4,denominator:4,
  tuning:[40,45,50,55,59,64],capo:0,program:27,
  bars:[{...edit.bar(),beats:[7,9,11,12].map(fret=>({...edit.beat(),notes:[edit.note(2,fret)]}))}]};

async function point(locator){
  await locator.scrollIntoViewIfNeeded();
  const box=await locator.boundingBox();
  assert.ok(box,'Touch target must be visible');
  return {x:box.x+box.width/2,y:box.y+box.height/2};
}
async function tap(page,locator){await locator.tap();}
async function pointer(button,type,values={}){
  await button.evaluate((button,{type,values})=>{
    const r=button.getBoundingClientRect();
    button.dispatchEvent(new PointerEvent(type,{bubbles:true,cancelable:true,pointerType:'touch',
      isPrimary:true,pointerId:7201,clientX:r.left+r.width/2,clientY:r.top+r.height/2,...values}));
  },{type,values});
}
async function pointerTap(button,values){await pointer(button,'pointerdown',values);await pointer(button,'pointerup',values);}
async function doubleTap(page,locator){
  const p=await point(locator);
  // Exercise actual browser touch input. Chromium commonly emits two clicks;
  // the separate native-event replay below covers iOS coalescing them instead.
  await page.touchscreen.tap(p.x,p.y);
  await page.touchscreen.tap(p.x,p.y);
}
async function snapshot(page){return page.evaluate(()=>({draft:session.serializedDraft,undo:session.undoStack.length}));}
async function expectHelp(page,button){
  await page.locator('#toolHelp').waitFor({state:'visible',timeout:2500});
  assert.equal(await page.locator('#toolHelp').textContent(),await button.getAttribute('aria-label'));
  const bounds=await page.evaluate(()=>{
    const help=document.querySelector('#toolHelp'),r=help.getBoundingClientRect();
    return {left:r.left,right:r.right,top:r.top,bottom:r.bottom,width:r.width,
      viewportWidth:innerWidth,viewportHeight:innerHeight,select:getComputedStyle(help).userSelect};
  });
  const b=await button.boundingBox();
  assert.ok(bounds.left>=4&&bounds.right<=bounds.viewportWidth-4,'Tooltip stays within the horizontal safe margin');
  assert.ok(bounds.top>=4&&bounds.bottom<=bounds.viewportHeight-4,'Tooltip stays within the vertical safe margin');
  assert.ok(bounds.width<=240,'Chinese help stays compact');
  assert.ok(bounds.bottom<=b.y+1,'The name appears above its tool');
  assert.ok(b.y-bounds.bottom<=12,'The name stays anchored to its tool after layout settles');
  assert.equal(bounds.select,'none','Technique names cannot select/copy on touch');
}
async function hiddenHelp(page){await page.locator('#toolHelp').waitFor({state:'hidden',timeout:1500});}
async function capture(page,name){
  if(!process.env.RIFFLOOP_SCREENSHOT_DIR)return;
  await fs.mkdir(process.env.RIFFLOOP_SCREENSHOT_DIR,{recursive:true});
  await page.screenshot({path:path.join(process.env.RIFFLOOP_SCREENSHOT_DIR,name)});
}

(async()=>{
  const server=http.createServer(async(req,res)=>{
    try{
      const name=path.resolve(root,'.'+decodeURIComponent(new URL(req.url,'http://localhost').pathname));
      if(!name.startsWith(root+path.sep))throw Error();
      const data=await fs.readFile(name);
      res.setHeader('Content-Type',name.endsWith('.js')?'text/javascript':name.endsWith('.css')?'text/css':name.endsWith('.svg')?'image/svg+xml':name.endsWith('.html')?'text/html':'application/octet-stream');
      res.end(data);
    }catch{res.statusCode=404;res.end();}
  });
  await new Promise(r=>server.listen(0,'127.0.0.1',r));
  let browser;
  try{
    browser=await pw.chromium.launch({headless:true,executablePath:process.env.RIFFLOOP_BROWSER});
    const page=await browser.newPage({viewport:{width:1133,height:744},deviceScaleFactor:2,hasTouch:true});
    const errors=[];
    page.on('pageerror',e=>errors.push(e.message));
    await page.addInitScript(()=>{
      window.messages=[];
      window.webkit={messageHandlers:{guitarEditor:{postMessage:m=>messages.push(m)}}};
    });
    await page.goto(`http://127.0.0.1:${server.address().port}/ScoreEditor/editor.html`);
    await page.waitForFunction(()=>window.messages.some(m=>m.action==='ready'));
    await page.evaluate(({fixture,schema})=>loadGuitarDraft(fixture,schema),{fixture,schema});
    await page.waitForSelector('.scoreTarget');
    assert.equal(await page.locator('#status').textContent(),'','Editor instructions do not occupy a persistent banner');
    assert.equal(await page.locator('#status').evaluate(el=>el.getBoundingClientRect().height),0);
    await page.evaluate(()=>guitarReply({saved:false,message:'保存失败：测试错误'}));
    assert.equal(await page.locator('#status').textContent(),'保存失败：测试错误');
    assert.equal(await page.locator('#status').isVisible(),true,'Actual native operation failures remain visible');
    const note=beat=>page.locator(`.scoreTarget[data-bar="0"][data-beat="${beat}"][data-string="2"]`);
    await tap(page,note(0));
    assert.equal(await page.locator('#status').evaluate(el=>el.getBoundingClientRect().height),0);
    await tap(page,page.locator('#techniques'));
    const palm=page.getByRole('button',{name:'掌根闷音 P.M.',exact:true});
    let before=await snapshot(page);
    await doubleTap(page,palm);
    await expectHelp(page,palm);
    await page.waitForTimeout(420);
    assert.deepEqual(await snapshot(page),before,'Double-tap help must not add/remove a technique or undo entry');
    await capture(page,'technique-help-landscape.png');

    // Observed iOS trace (6ab76b5): two touches coalesce into one mouse-like
    // click(detail=2), followed by dblclick, with no first click. Keep this
    // replay in addition to the real touchscreen and native iOS tests.
    for(const ending of ['pointer-only','click','dblclick','touchend-first','pan','cancel']){
      await tap(page,note(0));await hiddenHelp(page);
      before=await snapshot(page);
      const blockedZoom=await palm.evaluate((button,ending)=>{
        const prevented=[];
        const r=button.getBoundingClientRect();
        const event={bubbles:true,cancelable:true,detail:2,clientX:r.left+r.width/2,clientY:r.top+r.height/2};
        for(const id of [7101,7102]){
          const pointer={...event,detail:0,pointerType:'touch',pointerId:id,isPrimary:true};
          const touch=new Touch({identifier:id,target:button,clientX:event.clientX,clientY:event.clientY});
          button.dispatchEvent(new PointerEvent('pointerdown',pointer));
          if(ending!=='pointer-only')button.dispatchEvent(new TouchEvent('touchstart',{bubbles:true,cancelable:true,touches:[touch],targetTouches:[touch],changedTouches:[touch]}));
          if(id===7102&&ending==='pan'){
            pointer.clientX+=30;
            button.dispatchEvent(new PointerEvent('pointermove',pointer));
          }
          if(id===7102&&ending==='cancel'){
            button.dispatchEvent(new PointerEvent('pointercancel',pointer));
            button.dispatchEvent(new TouchEvent('touchcancel',{bubbles:true,cancelable:true,touches:[],targetTouches:[],changedTouches:[touch]}));
            continue;
          }
          if(ending!=='touchend-first')button.dispatchEvent(new PointerEvent('pointerup',pointer));
          if(ending!=='pointer-only')prevented.push(!button.dispatchEvent(new TouchEvent('touchend',{bubbles:true,cancelable:true,touches:[],targetTouches:[],changedTouches:[touch]})));
          if(ending==='touchend-first')button.dispatchEvent(new PointerEvent('pointerup',pointer));
        }
        if(['click','pan','cancel'].includes(ending))button.dispatchEvent(new PointerEvent('click',{...event,pointerType:'mouse',pointerId:1}));
        if(ending!=='pointer-only')button.dispatchEvent(new MouseEvent('dblclick',event));
        return prevented;
      },ending);
      await page.waitForTimeout(420);
      const after=await snapshot(page);
      const valid=['pointer-only','click','dblclick','touchend-first'].includes(ending);
      if(valid&&ending!=='pointer-only')assert.deepEqual(blockedZoom,[false,true],'Only the completed second tap consumes WebKit smart zoom');
      if(!valid)assert.ok(blockedZoom.every(value=>!value),'A drag or cancellation keeps native scrolling');
      assert.deepEqual({visible:await page.locator('#toolHelp').isVisible(),
        label:await page.locator('#toolHelp').textContent(),
        changed:after.draft!==before.draft,addedUndo:after.undo-before.undo},
      {visible:valid,label:'掌根闷音 P.M.',changed:false,addedUndo:0},
      `iOS touch replay (${ending}) must not edit, and only two completed taps show help`);
      if(valid)await expectHelp(page,palm);
    }

    // Two completed touches are required; old touches, holds, drags, multiple
    // fingers and another button cannot become help when a late dblclick arrives.
    for(const invalid of ['gap','first-hold','second-hold','move-return','cancel','multi','other-button']){
      await tap(page,note(0));before=await snapshot(page);
      await pointer(palm,'pointerdown');
      if(invalid==='first-hold')await page.waitForTimeout(330);
      await pointer(palm,'pointerup');
      if(invalid==='gap')await page.waitForTimeout(330);
      const target=invalid==='other-button'?page.getByRole('button',{name:'持续发声',exact:true}):palm;
      await pointer(target,'pointerdown',{pointerId:7202});
      if(invalid==='second-hold')await page.waitForTimeout(330);
      if(invalid==='move-return'){
        const p=await point(target);
        await pointer(target,'pointermove',{pointerId:7202,clientX:p.x+30});
        await pointer(target,'pointermove',{pointerId:7202});
      }
      if(invalid==='multi'){
        await pointer(target,'pointerdown',{pointerId:7203,isPrimary:false});
        await pointer(target,'pointerup',{pointerId:7203,isPrimary:false});
      }
      await pointer(target,invalid==='cancel'?'pointercancel':'pointerup',{pointerId:7202});
      await target.evaluate(button=>button.dispatchEvent(new MouseEvent('dblclick',{bubbles:true,cancelable:true,detail:2})));
      await hiddenHelp(page);
      assert.deepEqual(await snapshot(page),before,`${invalid} must not become a double tap`);
    }

    // The click timestamps can be close even when the completed touches are
    // too far apart: a delayed first click must not reintroduce click-only help.
    await tap(page,note(0));before=await snapshot(page);
    await pointerTap(palm);
    await page.waitForTimeout(150);
    await pointer(palm,'click',{pointerType:'mouse',detail:1});
    await pointer(palm,'pointerdown',{pointerId:7202});
    await page.waitForTimeout(170);
    await pointer(palm,'pointerup',{pointerId:7202});
    await pointer(palm,'click',{pointerType:'mouse',detail:2});
    await page.waitForTimeout(420);
    await hiddenHelp(page);
    assert.equal((await snapshot(page)).undo-before.undo,2,'Separated touches make two undoable edits despite close compatibility clicks');
    assert.equal(await page.evaluate(()=>!!session.currentNote.effects.isPalmMute),false);
    await tap(page,page.locator('#undo'));await tap(page,page.locator('#undo'));
    assert.deepEqual(await snapshot(page),before);

    // Hiding a completed gesture must not turn its delayed compatibility click
    // into an edit. The next genuine or assistive input must still work.
    for(const dismiss of ['scroll','resize','keyboard']){
      await tap(page,note(0));before=await snapshot(page);
      await pointerTap(palm);await pointerTap(palm,{pointerId:7202});
      await expectHelp(page,palm);
      if(dismiss==='keyboard'){
        await palm.focus();await page.keyboard.press('Enter');
      }else{
        await page.evaluate(type=>(type==='scroll'?document.getElementById('toolStrip'):window).dispatchEvent(new Event(type)),dismiss);
        await hiddenHelp(page);
        await pointer(palm,'click',{pointerType:'mouse',detail:2});
        await palm.evaluate(button=>button.dispatchEvent(new MouseEvent('dblclick',{bubbles:true,cancelable:true,detail:2})));
        await page.waitForTimeout(420);
        assert.deepEqual(await snapshot(page),before,`${dismiss} must not release a consumed compatibility click`);
        if(dismiss==='scroll')await palm.evaluate(button=>button.click());
        else await tap(page,palm);
      }
      await page.waitForFunction(()=>session.currentNote.effects.isPalmMute===1);
      await tap(page,page.locator('#undo'));
      assert.deepEqual(await snapshot(page),before,`${dismiss} must allow a new independent activation`);
    }

    // Native touch pans/cancellations over a technique are not edit commands.
    const touch=await page.context().newCDPSession(page);
    const palmPoint=await point(palm);
    await touch.send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[palmPoint]});
    for(let step=1;step<=5;step++)await touch.send('Input.dispatchTouchEvent',{
      type:'touchMove',touchPoints:[{x:palmPoint.x+step*10,y:palmPoint.y}]
    });
    await touch.send('Input.dispatchTouchEvent',{type:'touchEnd',touchPoints:[]});
    await page.waitForTimeout(420);
    assert.deepEqual(await snapshot(page),before,'Sliding over a tool must not apply it');
    await touch.send('Input.dispatchTouchEvent',{type:'touchStart',touchPoints:[palmPoint]});
    await touch.send('Input.dispatchTouchEvent',{type:'touchCancel',touchPoints:[]});
    await page.waitForTimeout(420);
    assert.deepEqual(await snapshot(page),before,'Cancelled touches must not apply a tool');

    // Assistive activation has no new pointerdown to reset a cancelled pan.
    await palm.evaluate(button=>button.click());
    assert.equal(await page.evaluate(()=>session.currentNote.effects.isPalmMute),1,
      'A previous cancelled gesture must not swallow an accessibility activation');
    await tap(page,page.locator('#undo'));
    assert.deepEqual(await snapshot(page),before);

    // A regular single tap still performs exactly one edit after the double-tap window.
    await tap(page,note(0));await hiddenHelp(page);
    await tap(page,palm);
    await page.waitForFunction(()=>session.currentNote.effects.isPalmMute===1);
    await tap(page,palm);
    await page.waitForFunction(()=>!session.currentNote.effects.isPalmMute);

    // Moving the selection immediately after a tool tap cannot retarget the pending edit.
    const first=await point(palm),second=await point(note(1));
    await page.touchscreen.tap(first.x,first.y);
    await page.touchscreen.tap(second.x,second.y);
    await page.waitForFunction(()=>session.beat===1);
    await page.waitForTimeout(420);
    assert.deepEqual(await page.evaluate(()=>session.currentBar.beats.slice(0,2).map(b=>!!b.notes[0].effects.isPalmMute)),[true,false]);

    // Saving immediately after a tap includes that edit, and no deferred edit dirties it afterwards.
    const savedPoint=await point(page.locator('#save'));
    await page.touchscreen.tap(first.x,first.y);
    await page.touchscreen.tap(savedPoint.x,savedPoint.y);
    await page.waitForFunction(()=>messages.some(m=>m.action==='save'));
    assert.equal(await page.evaluate(()=>messages.filter(m=>m.action==='save').at(-1).draft.bars[0].beats[1].notes[0].effects.isPalmMute),1);
    await page.evaluate(()=>guitarReply({saved:true,message:'已保存'}));
    await page.waitForTimeout(420);
    assert.equal(await page.evaluate(()=>session.dirty),false,'A delayed tool action must not run after saving');

    // Keyboard navigation also settles the edit before it moves the selected note.
    await tap(page,note(2));
    await tap(page,palm);await page.keyboard.press('ArrowRight');
    await page.waitForTimeout(420);
    assert.deepEqual(await page.evaluate(()=>[session.beat,...session.currentBar.beats.slice(2,4).map(b=>!!b.notes[0].effects.isPalmMute)]),[3,true,false]);

    // Newly visible parameter tools still use the existing musical values.
    // Open each real panel, edit a non-default value, and undo back to the same score.
    const parameterTools=[
      {tab:'#tab-articulation',tool:'轮扫',label:'轮扫 rasgueado',scope:'beat',id:'rasgueado',value:3},
      {tab:'#techniques',tool:'哇音踏板',label:'哇音踏板',scope:'beat',id:'wahPedal',value:1},
      {tab:'#tab-note',tool:'回音 / 波音',label:'回音 / 波音',scope:'note',id:'ornament',value:4},
      {tab:'#tab-note',tool:'装饰音类型',label:'装饰音',scope:'beat',id:'graceType',value:2}
    ];
    for(const spec of parameterTools){
      await tap(page,page.locator(spec.tab));
      before=await snapshot(page);
      await tap(page,page.locator('#toolStrip').getByRole('button',{name:spec.tool,exact:true}));
      await page.locator('#panelBody').getByLabel(spec.label,{exact:true}).selectOption(String(spec.value));
      assert.equal(await page.evaluate(({scope,id})=>(scope==='note'?session.currentNote:session.currentBeat).effects[id],spec),spec.value);
      await tap(page,page.locator('#panelClose'));await tap(page,page.locator('#undo'));
      assert.deepEqual(await snapshot(page),before,`${spec.tool} edits and undo preserve the score`);
    }
    await tap(page,page.locator('#tab-note'));
    before=await snapshot(page);
    await tap(page,page.locator('#toolStrip').getByRole('button',{name:'颤音',exact:true}));
    const trill=page.locator('#panelBody').getByLabel('颤音目标品（-1 关闭）',{exact:true});
    await trill.fill('14');await trill.press('Tab');
    await page.locator('#panelBody').getByLabel('颤音时值',{exact:true}).selectOption('32');
    assert.deepEqual(await page.evaluate(()=>[session.currentNote.effects.trillValue,session.currentNote.effects.trillSpeed]),[14,32]);
    await tap(page,page.locator('#panelClose'));
    await tap(page,page.locator('#undo'));await tap(page,page.locator('#undo'));
    assert.deepEqual(await snapshot(page),before,'Trill target and speed edit and undo independently');

    // This is transport looping, independent of saved notation repeat markers.
    assert.equal(await page.locator('#loop').textContent(),'循环');
    assert.equal(await page.locator('#loop').getAttribute('aria-label'),'循环');
    before=await snapshot(page);
    await tap(page,page.locator('#loop'));
    assert.equal(await page.evaluate(()=>scoreEditor.api.isLooping),true);
    await tap(page,page.locator('#loop'));
    assert.equal(await page.evaluate(()=>scoreEditor.api.isLooping),false);
    assert.deepEqual(await snapshot(page),before);

    // Search is another entry point to the same tools, not a separate edit model.
    const search=async query=>{
      await tap(page,page.locator('#toolSearch'));
      await page.locator('#techniqueQuery').fill(query);
    };
    const result=name=>page.locator('#techniqueResults button').filter({hasText:name});
    await tap(page,note(3));
    before=await snapshot(page);
    await search('pM');
    assert.equal(await result('掌根闷音 P.M.').count(),1,'English abbreviations find the Chinese tool');
    for(const query of ['击弦','钩弦','H/P']){
      await page.locator('#techniqueQuery').fill(query);
      assert.equal(await result('击勾弦 H/P').count(),1,`${query} finds hammer-on/pull-off`);
    }
    await page.locator('#techniqueQuery').fill('泛音');
    assert.equal(await result('自然泛音').count(),1);
    assert.equal(await result('人工泛音').count(),1);
    await page.locator('#techniqueQuery').fill('不存在的技巧xyz');
    assert.match(await page.locator('#techniqueResults').textContent(),/没有匹配的技巧/);
    assert.equal(await page.locator('#techniqueResults button').count(),0);
    assert.deepEqual(await snapshot(page),before,'Searching across categories never edits notes or creates undo entries');
    await tap(page,page.locator('#panelClose'));
    assert.deepEqual(await snapshot(page),before,'Closing search is read-only');

    await search('掌根');
    await tap(page,result('掌根闷音 P.M.'));
    await page.waitForFunction(()=>session.currentNote.effects.isPalmMute===1);
    assert.equal(await page.locator('#panel').evaluate(el=>el.open),false,'Applying a basic result returns to the score');
    assert.deepEqual(await page.evaluate(()=>session.currentBar.beats.map(b=>!!b.notes[0].effects.isPalmMute)),[true,true,true,true]);
    await tap(page,page.locator('#undo'));
    assert.deepEqual(await snapshot(page),before,'Search application is one normal undoable edit');

    // The current range survives searching and receives the selected technique.
    await page.keyboard.down('Shift');await page.keyboard.press('ArrowLeft');await page.keyboard.up('Shift');
    assert.equal(await page.evaluate(()=>session.selectedBeats.length),2);
    await search('自然泛音');
    await tap(page,result('自然泛音'));
    await page.waitForFunction(()=>session.selectedBeats.every(b=>b.notes[0].effects.harmonicType===1));
    assert.deepEqual(await page.evaluate(()=>session.currentBar.beats.map(b=>b.notes[0].effects.harmonicType||0)),[0,0,1,1]);
    await tap(page,page.locator('#undo'));
    assert.deepEqual(await snapshot(page),before);
    await page.keyboard.press('Escape');

    // Parameter results open the existing editor; viewing it does not apply a preset.
    await search('轮扫');
    await tap(page,result('轮扫'));
    const rasgueado=page.locator('#panelBody').getByLabel('轮扫 rasgueado',{exact:true});
    await rasgueado.waitFor({state:'visible'});
    assert.deepEqual(await snapshot(page),before);
    await rasgueado.selectOption('3');
    assert.equal(await page.evaluate(()=>session.currentBeat.effects.rasgueado),3);
    await tap(page,page.locator('#panelClose'));await tap(page,page.locator('#undo'));
    assert.deepEqual(await snapshot(page),before);

    for(const viewport of [{width:1133,height:744},{width:744,height:1133}]){
      await page.setViewportSize(viewport);
      await tap(page,page.locator('#techniques'));
      await doubleTap(page,palm);await expectHelp(page,palm);
      await capture(page,`technique-help-${viewport.width}.png`);
      await tap(page,page.locator('#tab-note'));await hiddenHelp(page);

      // Every category exposes symbols with readable names and touch-sized cells.
      const ids=await page.locator('#toolTabs button[role=tab]').evaluateAll(buttons=>buttons.map(b=>b.id));
      assert.equal(ids.length,8,'Search remains separate from the eight musical categories');
      const searchBounds=await page.locator('#toolSearch').evaluate(b=>{
        const r=b.getBoundingClientRect();
        return {width:r.width,height:r.height,left:r.left,right:r.right,top:r.top,bottom:r.bottom,
          label:b.getAttribute('aria-label'),role:b.getAttribute('role'),
          hit:b.contains(document.elementFromPoint(r.left+r.width/2,r.top+r.height/2))};
      });
      assert.equal(searchBounds.label,'搜索技巧');
      assert.notEqual(searchBounds.role,'tab');
      assert.ok(searchBounds.width>=44&&searchBounds.height>=44,'Search needs a full touch target');
      assert.ok(searchBounds.left>=0&&searchBounds.right<=viewport.width&&searchBounds.top>=0&&searchBounds.bottom<=viewport.height);
      assert.ok(searchBounds.hit,'The search control is not covered');
      before=await snapshot(page);
      await search('泛音');
      const searchLayout=await page.locator('#panel').evaluate(panel=>{
        const r=panel.getBoundingClientRect(),input=panel.querySelector('#techniqueQuery').getBoundingClientRect();
        return {left:r.left,right:r.right,top:r.top,bottom:r.bottom,inputWidth:input.width,inputHeight:input.height};
      });
      assert.ok(searchLayout.left>=0&&searchLayout.right<=viewport.width&&searchLayout.top>=0&&searchLayout.bottom<=viewport.height);
      assert.ok(searchLayout.inputWidth>=160&&searchLayout.inputHeight>=44);
      await capture(page,`technique-search-${viewport.width}.png`);
      await tap(page,page.locator('#panelClose'));
      assert.deepEqual(await snapshot(page),before);
      for(const id of ids){
        await tap(page,page.locator('#'+id));
        const tools=page.locator('#toolStrip .toolButton');
        const count=await tools.count();
        assert.ok(count>0);
        for(let i=0;i<count;i++){
          const tool=tools.nth(i);
          await tool.scrollIntoViewIfNeeded();
          const state=await tool.evaluate(b=>{
            const r=b.getBoundingClientRect();
            return {label:b.getAttribute('aria-label'),symbol:!!b.querySelector('[aria-hidden="true"]'),symbolTool:b.classList.contains('symbolTool'),
              width:r.width,height:r.height,left:r.left,right:r.right,top:r.top,bottom:r.bottom,
              selectable:[b,...b.querySelectorAll('*')].some(el=>getComputedStyle(el).userSelect!=='none'),
              hit:b.contains(document.elementFromPoint(r.left+r.width/2,r.top+r.height/2))};
          });
          assert.ok(state.label,`Accessible name for ${i}`);
          if(state.symbolTool)assert.ok(state.symbol,`Musical symbol for ${state.label}`);
          assert.ok(state.width>=44&&state.height>=44,`${state.label} needs a 44px touch target`);
          assert.ok(state.left>=0&&state.right<=viewport.width&&state.top>=0&&state.bottom<=viewport.height,`${state.label} within screen`);
          assert.equal(state.selectable,false,`${state.label} cannot select/copy`);
          assert.ok(state.hit,`${state.label} is not obscured`);
        }
        // Both ends of the palette clamp longer Chinese names inside the screen.
        for(const tool of [tools.first(),tools.last()]){
          before=await snapshot(page);
          await doubleTap(page,tool);await expectHelp(page,tool);
          await page.waitForTimeout(350);
          assert.deepEqual(await snapshot(page),before,'Help on any palette item cannot execute its command');
        }
      }
    }

    // Disabled note techniques remain discoverable on a rest without creating a note.
    await page.evaluate(()=>{session.change(()=>session.currentBeat.notes=[]);render();});
    await tap(page,page.locator('#techniques'));
    before=await snapshot(page);
    assert.ok(await palm.isDisabled());
    await doubleTap(page,palm);await expectHelp(page,palm);
    await page.waitForTimeout(420);
    assert.deepEqual(await snapshot(page),before);

    // Scroll and orientation changes dismiss old coordinates.
    await page.locator('#toolStrip').evaluate(el=>el.dispatchEvent(new Event('scroll')));
    await hiddenHelp(page);
    await doubleTap(page,palm);await expectHelp(page,palm);
    await page.setViewportSize({width:1133,height:744});await hiddenHelp(page);

    // The native close request must see an edit tapped immediately beforehand.
    await tap(page,note(0));
    await page.evaluate(()=>{session.saved=session.serializedDraft;render();});
    await tap(page,palm);
    await page.evaluate(()=>guitarRequestClose());
    assert.equal(await page.evaluate(()=>messages.at(-1).action),'closeDirty');
    assert.deepEqual(errors,[]);
    console.log('PASS guitar tool help: touch double-tap, pending-edit ordering, transport loop, all categories and iPad mini layouts');
  }finally{
    if(browser)await browser.close();
    await new Promise(r=>server.close(r));
  }
})().catch(error=>{console.error(error);process.exitCode=1;});
