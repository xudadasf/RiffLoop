'use strict';
// Separate a request for a symbol's name from an edit. Commit a pending single
// tap before another control can move the cursor, save, or close the document.
class GuitarToolHelp {
  constructor(strip) {
    this.label=document.createElement('div');
    this.label.id='toolHelp';this.label.role='tooltip';this.label.hidden=true;
    document.body.append(this.label);
    document.addEventListener('pointerdown',e=>{
      if(this.pending?.button!==e.target.closest('button'))this.flush();
      this.hide();
    },true);
    document.addEventListener('keydown',()=>{this.flush();this.hide();},true);
    // Includes programmatic/VoiceOver activation, which has no pointerdown.
    document.addEventListener('click',e=>{
      if(this.pending?.button!==e.target.closest('button'))this.flush();
      if(!strip.contains(e.target))this.hide();
    },true);
    document.addEventListener('scroll',()=>this.hide(),true);
    window.addEventListener('resize',()=>this.hide());
    window.addEventListener('blur',()=>{this.flush();this.hide();});
    document.addEventListener('visibilitychange',()=>{if(document.hidden){this.flush();this.hide();}});
    new GuitarTapGuard(strip,{allowAccessibleClick:true});
  }
  bind(button,action) {
    const apply=()=>{if(button.getAttribute('aria-disabled')!=='true')action();};
    button.onclick=e=>{
      // Keyboard and accessibility activation remain immediate.
      if(!e.detail&&!e.pointerType){this.flush();this.hide();apply();return;}
      if(this.pending?.button===button&&e.timeStamp-this.pending.at<=300){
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
    if(pending?.button.isConnected)pending.apply();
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
