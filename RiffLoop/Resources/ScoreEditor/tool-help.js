'use strict';
// Separate a request for a symbol's name from an edit. Commit a pending single
// tap before another control can move the cursor, save, or close the document.
class GuitarToolHelp {
  constructor(strip) {
    this.label=document.createElement('div');
    this.label.id='toolHelp';this.label.role='tooltip';this.label.hidden=true;
    document.body.append(this.label);
    document.addEventListener('pointerdown',e=>{
      const button=e.target.closest('button');
      if(this.pending?.button!==button)this.flush();
      this.consumedTouch=null;this.touchClick=e.pointerType==='touch';
      this.hide();
      if(e.pointerType==='touch'&&e.isPrimary&&button&&strip.contains(button)&&this.touchRun?.id==null){
        this.touchRun={button,previousAt:this.touchRun?.button===button?this.touchRun.at:null,
          id:e.pointerId,x:e.clientX,y:e.clientY,started:e.timeStamp};
      }else this.touchRun=null;
    },true);
    window.addEventListener('pointermove',e=>{
      const touch=this.touchRun;
      if(touch?.id===e.pointerId&&Math.hypot(e.clientX-touch.x,e.clientY-touch.y)>8)this.touchRun=null;
    },{capture:true,passive:true});
    const finishTap=(touch,x,y,time)=>{
      this.touchRun=null;
      if(Math.hypot(x-touch.x,y-touch.y)>8||time-touch.started>300)return;
      // WKWebView can omit both compatibility clicks. Finish touch help here.
      if(touch.previousAt!=null&&time-touch.previousAt<=300){
        this.cancel();this.consumedTouch=touch.button;this.show(touch.button);
      }else this.touchRun={button:touch.button,id:null,at:time};
    };
    window.addEventListener('pointerup',e=>{
      const touch=this.touchRun;
      if(touch?.id===e.pointerId)finishTap(touch,e.clientX,e.clientY,e.timeStamp);
    },{capture:true,passive:true});
    strip.addEventListener('touchend',e=>{
      const button=e.target.closest('button'),touch=this.touchRun;
      if(!button||e.touches.length||e.changedTouches.length!==1)return;
      if(touch?.id!=null&&touch.button===button){
        const point=e.changedTouches[0];
        finishTap(touch,point.clientX,point.clientY,e.timeStamp);
      }
      // Cancelling dblclick is too late for iPad's page zoom. The first tap,
      // swipes and pinches still use the browser's ordinary touch handling.
      if(e.cancelable&&this.consumedTouch===button)e.preventDefault();
    },{passive:false});
    window.addEventListener('pointercancel',()=>{this.touchRun=null;},{capture:true,passive:true});
    document.addEventListener('keydown',()=>{this.touchRun=null;this.consumedTouch=null;this.touchClick=false;this.flush();this.hide();},true);
    // Includes programmatic/VoiceOver activation, which has no pointerdown.
    document.addEventListener('click',e=>{
      if(this.pending?.button!==e.target.closest('button'))this.flush();
      if(!strip.contains(e.target)){this.touchRun=null;this.hide();}
    },true);
    document.addEventListener('scroll',()=>{this.touchRun=null;this.hide();},true);
    window.addEventListener('resize',()=>{this.touchRun=null;this.hide();});
    window.addEventListener('blur',()=>{this.touchRun=null;this.flush();this.hide();});
    document.addEventListener('visibilitychange',()=>{if(document.hidden){this.touchRun=null;this.flush();this.hide();}});
    new GuitarTapGuard(strip,{allowAccessibleClick:true});
  }
  bind(button,action) {
    const apply=()=>{if(button.getAttribute('aria-disabled')!=='true')action();};
    button.onclick=e=>{
      // Keyboard and accessibility activation remain immediate.
      if(!e.detail&&!e.pointerType){
        this.touchRun=null;this.consumedTouch=null;this.touchClick=false;
        this.flush();this.hide();apply();return;
      }
      if(this.consumedTouch===button)return;
      if(!this.touchClick&&this.pending?.button===button&&e.timeStamp-this.pending.at<=300){
        this.cancel();this.show(button);return;
      }
      this.flush();this.hide();
      this.pending={button,apply,at:e.timeStamp};
      this.timer=setTimeout(()=>this.flush(),300);
    };
    button.ondblclick=e=>e.preventDefault();
  }
  flush() {
    const pending=this.pending;this.cancel();
    if(pending?.button.isConnected){this.touchRun=null;pending.apply();}
  }
  cancel() {clearTimeout(this.timer);this.pending=null;}
  hide() {
    this.owner?.removeAttribute('aria-describedby');this.owner=null;
    this.label.hidden=true;
  }
  show(button) {
    this.hide();this.owner=button;
    this.label.textContent=button.getAttribute('aria-label');
    this.label.hidden=false;button.setAttribute('aria-describedby','toolHelp');
    const rect=button.getBoundingClientRect(),hint=this.label.getBoundingClientRect();
    this.label.style.left=Math.max(8,Math.min(innerWidth-hint.width-8,rect.left+(rect.width-hint.width)/2))+'px';
    this.label.style.top=Math.max(8,rect.top-hint.height-8)+'px';
  }
}
