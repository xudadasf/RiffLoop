'use strict';

class GuitarSourceReference {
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
