// SPDX-License-Identifier: GPL-3.0-only
// OpenRemote original portions only. Copyright (c) 2026 pepedd864.
// See LICENSE and NOTICE (GPLv3 section 7(b) attribution). No warranty.
// Third-party materials retain their own licenses. See THIRD_PARTY.md.

(() => {
  'use strict';
  const el = id => document.getElementById(id);
  const bridge = (action, data = {}) => window.TerminalBridge.postMessage(JSON.stringify([action,data]));
  let term, fit, search, observer, id, offset = 0, writer = false, ended = false, history = false;
  let replayEnd = 0, replay = true, hydrating = false, pendingChunks = [];
  let online = false, polling, generation = 0;
  let resizeTimer = null, sentCols = 0, sentRows = 0, fitted = false;
  const RESIZE_DEBOUNCE_MS = 100;
  const packet = (kind, data = {}) => bridge('send', {kind, id, ...data});
  function decodeBase64(b64) {
    const bin = atob(b64);
    const bytes = new Uint8Array(bin.length);
    for (let i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
    return bytes;
  }
  function concatChunks(chunks) {
    if (!chunks.length) return null;
    if (chunks.length === 1) return chunks[0];
    let total = 0;
    for (const c of chunks) total += c.length;
    const merged = new Uint8Array(total);
    let pos = 0;
    for (const c of chunks) { merged.set(c, pos); pos += c.length; }
    return merged;
  }
  function send(text) {
    if (!online || !writer || ended || (replay && text !== '\x03')) return;
    if (modifiers.ctrl && /^[a-z@\[\]\\^_]$/i.test(text))
      text = String.fromCharCode(text.toUpperCase().charCodeAt(0) & 31);
    if (modifiers.alt) text = '\x1b' + text;
    if (modifiers.ctrl || modifiers.alt) {
      modifiers = {};
      bridge('modifiers', modifiers);
    }
    const bytes = new TextEncoder().encode(text);
    for (let i = 0; i < bytes.length; i += 12288)
      packet('input', {data: btoa(String.fromCharCode(...bytes.subarray(i, i + 12288)))});
  }
  const colors = {
    night: {background:'#10141d',foreground:'#dde4ee',cursor:'#79d6b8',selectionBackground:'#476d91'},
    light: {background:'#f8fafc',foreground:'#192636',cursor:'#086365',selectionBackground:'#add7f8'},
    black: {background:'#000000',foreground:'#eeeeee',cursor:'#ffffff'}
  };
  function computeDims(local) {
    if (!term || !term.element) return null;
    const box = el('screen');
    if (!box || box.clientWidth < 16 || box.clientHeight < 16) return null;
    const dims = fit.proposeDimensions();
    if (!dims || !dims.cols || !dims.rows) return null;
    if (local) {
      // FitAddon reserves a scrollbar gutter even when the bar is hidden.
      // Measure the rendered cell instead, without resizing the remote PTY.
      const coreCell = term._core?._renderService?.dimensions?.css?.cell?.width;
      const grid = term.element.querySelector('.xterm-screen');
      const cell = coreCell || (grid ? grid.getBoundingClientRect().width / term.cols : 0);
      const cols = cell > 0 ? Math.max(2, Math.floor(box.clientWidth / cell)) : dims.cols;
      return {cols, rows: dims.rows};
    }
    // On a phone the IME can leave fewer rows than the meters and footer
    // of a full-screen TUI. Keep a scrollable alternate screen in that case.
    if (window.mobile && term.buffer.active.type === 'alternate' && dims.rows < 14) {
      return {cols: dims.cols, rows: 14};
    }
    return dims;
  }
  function applyResize(forceSend = false) {
    clearTimeout(resizeTimer);
    resizeTimer = null;
    if (!term) return;
    const local = !writer || ended;
    el('screen').classList.toggle('readonly', local);
    if (hydrating) return;
    if (!local && (replay || !online)) return;
    const dims = computeDims(local);
    if (!dims) return;
    if (term.cols !== dims.cols || term.rows !== dims.rows) {
      term.resize(dims.cols, dims.rows);
    }
    fitted = true;
    if (!local && (forceSend || term.cols !== sentCols || term.rows !== sentRows)) {
      sentCols = term.cols;
      sentRows = term.rows;
      packet('resize', {cols: term.cols, rows: term.rows});
    }
  }
  function scheduleResize() {
    if (!term || hydrating) return;
    if (!fitted) {
      applyResize(writer && !ended);
      return;
    }
    clearTimeout(resizeTimer);
    resizeTimer = setTimeout(() => applyResize(false), RESIZE_DEBOUNCE_MS);
  }
  function resize() { applyResize(false); }
  window.addEventListener('resize', scheduleResize);
  let joiner, modifiers = {};
  const appearance = {font:'JetBrains', size:14, theme:'black', cursor:'block', liga:false};

  // xterm splits runs at cell boundaries. Only join punctuation, never
  // characters whose terminal column width can differ from UTF-16 length.
  function operators(text) {
    return Array.from(text.matchAll(/[!#%&*+\-./:<=>?@^|~]{2,}/g),
      m => [m.index, m.index + m[0].length]);
  }
  function style() {
    if (!term) return;
    const face = appearance.font;
    term.options.fontFamily = (face === 'monospace' ? face : JSON.stringify(face)) +
      ', "Apple Color Emoji", "Segoe UI Emoji", "Noto Color Emoji", "Noto Sans Mono CJK SC", "PingFang SC", "Microsoft YaHei", monospace';
    term.options.fontSize = Number(appearance.size);
    term.options.cursorStyle = appearance.cursor;
    term.options.theme = colors[appearance.theme];
    const bg = term.options.theme.background;
    document.documentElement.style.background = document.body.style.background = el('screen').style.background = bg;
    const vp = term.element.querySelector('.xterm-viewport');
    if (vp) vp.style.backgroundColor = bg;
    const enabled = appearance.liga;
    term.element.style.fontFeatureSettings = enabled ? '"liga" 1, "calt" 1' : '"liga" 0, "calt" 0';
    term.element.style.fontVariantLigatures = enabled ? 'normal' : 'none';
    if (enabled && joiner === undefined) joiner = term.registerCharacterJoiner(operators);
    if (!enabled && joiner !== undefined) {
      term.deregisterCharacterJoiner(joiner);
      joiner = undefined;
    }
    term.refresh(0,term.rows-1);
    resize();
  }
  function link(url) { if (/^https?:\/\//i.test(url)) bridge('link',{url}); }
  // Width runs are captured on the PTY host (wcwidth_l), ordered by scalar.
  // Bits 1..2 and bit 0 of the xterm 6 charProperties result encode the cell
  // width and the join flag. Do not promote VS16 to wide or collapse a ZWJ
  // sequence to two columns when the remote line editor counts each scalar.
  function useHostWidths(runs, overrides) {
    if (!Array.isArray(runs) || !runs.length || runs.length > 4096 ||
        (runs[0] >>> 2) !== 0 || runs.some((v,i) => !Number.isInteger(v) ||
          v < 0 || v > 0x43ffff || (i && (runs[i-1] >>> 2) >= (v >>> 2)))) return;
    const widths = new Uint8Array(0x110000);
    runs.forEach((v,i) => widths.fill(v & 3, v >>> 2,
      i+1 < runs.length ? runs[i+1] >>> 2 : widths.length));
    const shell = new Map();
    if (Array.isArray(overrides) && overrides.length <= 1024) {
      for (const v of overrides) {
        if (Number.isInteger(v) && v > 0 && v <= 0x43ffff && [1,2].includes(v & 3))
          shell.set(v >>> 2, v & 3);
      }
    }
    function wcwidth(cp) {
      if (cp < 127 && cp >= 32) return 1;
      // Full-screen programs on the alternate screen use the libc profile.
      const override = shell.get(cp);
      if (override && term.buffer.active.type === 'normal') return override;
      const w = widths[cp];
      if (w <= 2) return w;
      // No printable libc width for e.g. Unicode additions on an older OS.
      return /\p{Emoji_Presentation}/u.test(String.fromCodePoint(cp)) ? 2 : 1;
    }
    term.unicode.register({
      version:'host-wcwidth-v1', wcwidth,
      charProperties(cp, previous) {
        const w = wcwidth(cp);
        if (w === 0 && (previous & 6)) return (previous & 6) | 1;
        return w << 1;
      }
    });
    term.unicode.activeVersion = 'host-wcwidth-v1';
    // xterm applies negative letter spacing to wide glyphs in narrow cells.
    // This advances the cursor correctly but a color VS16 glyph can still
    // paint over the following cell. Scale just that glyph within its span.
    const rows = term.element.querySelector('.xterm-rows');
    const view = term;
    view.onRender(({start,end}) => {
      if (!rows || view !== term) return;
      for (let y=start; y<=end; y++) {
        const row = rows.children[y];
        if (!row || !row.textContent.includes('\ufe0f')) continue;
        for (const span of row.children) {
          const spacing = parseFloat(span.style.letterSpacing);
          if (!(spacing < -1) || !span.textContent.includes('\ufe0f')) continue;
          const width = span.offsetWidth;
          if (!width) continue;
          span.style.transformOrigin = 'left center';
          span.style.transform = 'scaleX(' + width/(width-spacing) + ')';
        }
      }
    });
    // Shape emoji as a single glyph without changing the PTY's cell count.
    // xterm's character joiner receives UTF-16 offsets, not cell offsets.
    if (typeof Intl.Segmenter === 'function') {
      const segmenter = new Intl.Segmenter(undefined,{granularity:'grapheme'});
      term.registerCharacterJoiner(text => {
        if (!/[\u200d\ud83c-\ud83e]/.test(text)) return [];
        const ranges = [];
        for (const {segment,index} of segmenter.segment(text)) {
          if (segment.length > 2 && /[\u200d\ud83c]/.test(segment))
            ranges.push([index,index+segment.length]);
        }
        return ranges;
      });
    }
  }
  // Never open the IME on attach. If the user taps during initial replay,
  // wait for xterm to enable stdin before focusing its actual text area.
  let keyboardRequested = false;
  function focusInput() {
    if (!term || !writer || ended || !online) return;
    keyboardRequested = replay;
    if (replay) return;
    term.focus();
    if (document.activeElement === term.textarea) bridge('keyboardReady', {id});
  }
  let cancelTouch;
  if (window.mobile) document.documentElement.classList.add('mobile');

  function bindTerminalTouch(view) {
    const root = view.element, grid = root.querySelector('.xterm-screen');
    let drag, frame, hold, suppressClick = false;

    function cancel() {
      clearTimeout(hold);
      cancelAnimationFrame(frame);
      drag = undefined;
    }

    // xterm's public scroll API accepts whole lines. Carry unused pixels
    // through the drag and fling, including when the direction reverses.
    function moveBy(d, pixels) {
      const buffer = view.buffer.active;
      if (buffer.type !== d.type) return false;
      d.pixels += pixels;
      const lines = Math.trunc(d.pixels / d.height);
      if (!lines) return true;
      d.pixels -= lines * d.height;
      if (d.type === 'alternate') {
        if (!writer || ended || replay || !online) return false;
        // Use xterm's desktop encoder for mouse protocols and cursor modes.
        for (let i = 0; i < Math.abs(lines); i++) {
          grid.dispatchEvent(new WheelEvent('wheel', {
            bubbles:true, cancelable:true, deltaMode:WheelEvent.DOM_DELTA_LINE,
            deltaY:Math.sign(lines), clientX:d.x, clientY:d.y,
          }));
        }
        return true;
      }
      view.scrollLines(lines);
      const more = lines < 0 ? buffer.viewportY > 0 : buffer.viewportY < buffer.baseY;
      if (!more) d.pixels = 0;
      return more;
    }

    function fling(d) {
      let last = performance.now();
      function step(now) {
        const dt = Math.max(0, now - last);
        last = now;
        // Integrate exponential drag in milliseconds, independent of frame rate.
        const decay = Math.exp(-dt / 300);
        if (!moveBy(d, d.speed * 300 * (1 - decay))) return;
        d.speed *= decay;
        if (Math.abs(d.speed) > 0.035) frame = requestAnimationFrame(step);
      }
      frame = requestAnimationFrame(step);
    }

    function cell(x, y) {
      const rect = grid.getBoundingClientRect();
      const col = Math.max(0, Math.min(view.cols - 1, Math.floor((x - rect.left) * view.cols / rect.width)));
      const row = Math.max(0, Math.min(view.rows - 1, Math.floor((y - rect.top) * view.rows / rect.height)));
      return (row + view.buffer.active.viewportY) * view.cols + col;
    }

    // The DOM renderer disables native text selection. Select a word in the
    // terminal buffer, then extend by cells as the finger moves.
    function selectWord(d) {
      if (drag !== d || d.mode) return;
      suppressClick = true;
      d.mode = 'select';
      const index = cell(d.x, d.y), col = index % view.cols;
      const line = view.buffer.active.getLine(Math.floor(index / view.cols));
      const word = i => {
        const c = line?.getCell(i);
        return c && (!c.getWidth() || /\S/.test(c.getChars()));
      };
      let left = col, right = col + 1;
      if (word(col)) {
        while (left > 0 && word(left - 1)) left--;
        while (right < view.cols && word(right)) right++;
      }
      d.anchor = index - col + left;
      view.select(left, Math.floor(index / view.cols), right - left);
    }

    root.addEventListener('touchstart', e => {
      cancel();
      suppressClick = e.touches.length !== 1;
      if (suppressClick) return;
      const t = e.touches[0], height = grid.offsetHeight / view.rows;
      if (!height) return;
      const d = drag = {x:t.clientX, y:t.clientY, last:t.clientY, time:e.timeStamp,
        height, type:view.buffer.active.type, speed:0, pixels:0};
      hold = setTimeout(() => selectWord(d), 500);
    }, {capture:true, passive:true});

    root.addEventListener('touchmove', e => {
      if (!drag || e.touches.length !== 1) return cancel();
      const d = drag, {clientX:x, clientY:y} = e.touches[0];
      if (!d.mode) {
        const dx = Math.abs(d.x - x), dy = Math.abs(d.y - y);
        if (Math.max(dx, dy) < 6) return;
        clearTimeout(hold);
        suppressClick = true;
        d.mode = dy > dx ? 'scroll' : 'ignore';
      }
      e.preventDefault();
      e.stopPropagation();
      if (d.mode === 'ignore') return;
      if (d.mode === 'select') {
        const index = cell(x, y), start = Math.min(d.anchor, index);
        view.select(start % view.cols, Math.floor(start / view.cols), Math.abs(index - d.anchor) + 1);
        return;
      }
      const dt = Math.max(1, e.timeStamp - d.time);
      const dy = d.last - y;
      const speed = Math.max(-4, Math.min(4, dy / dt));
      d.speed = dt > 90 ? speed : d.speed * 0.6 + speed * 0.4;
      d.last = y;
      d.time = e.timeStamp;
      if (!moveBy(d, dy)) d.speed = 0;
    }, {capture:true, passive:false});

    root.addEventListener('touchend', e => {
      const d = drag;
      cancel();
      if (suppressClick) e.preventDefault();
      // Never send speculative keystrokes after the finger leaves a program.
      if (d?.mode === 'scroll' && d.type === 'normal' &&
          e.timeStamp - d.time < 90 && Math.abs(d.speed) >= 0.12) fling(d);
    }, {capture:true, passive:false});
    root.addEventListener('touchcancel', cancel);
    root.addEventListener('contextmenu', e => e.preventDefault());
    root.addEventListener('click', e => {
      if (suppressClick) {
        e.preventDefault();
        e.stopPropagation();
      } else if (!view.hasSelection()) focusInput();
    }, true);
    view.buffer.onBufferChange(cancel);
    return cancel;
  }
  function mount(r) {
    cancelTouch?.();
    keyboardRequested = false;
    clearTimeout(resizeTimer);
    resizeTimer = null;
    if (r.fontSize) appearance.size = r.fontSize;
    replayEnd = r.end || 0;
    if (term && id===r.id && !hydrating) {
      replay=true;hydrating=false;pendingChunks=[];
      writer=!!r.writer;ended=!!r.ended;history=!!r.history;
      sentCols=0;sentRows=0;
      el('screen').classList.remove('hydrating');
      applyResize(false);
      clearTimeout(polling);pull(false,false);return;
    }
    generation++;
    clearTimeout(polling);
    observer?.disconnect(); term?.dispose();
    el('screen').textContent='';
    el('screen').classList.add('hydrating');
    id = r.id; offset = 0; writer = !!r.writer; ended = !!r.ended; history = !!r.history;
    replay = true; hydrating = true; pendingChunks = []; sentCols = 0; sentRows = 0; fitted = false;
    modifiers = {};
    term = new Terminal({allowProposedApi:true,scrollback:50000,cursorBlink:true,
      cols:r.cols||80,rows:r.rows||24,disableStdin:true,allowTransparency:false,
      linkHandler:{activate:(e,url)=>link(url)}, macOptionIsMeta:true});
    fit = new FitAddon.FitAddon(); search = new SearchAddon.SearchAddon();
    term.loadAddon(fit); term.loadAddon(search);
    term.loadAddon(new UnicodeGraphemesAddon.UnicodeGraphemesAddon());
    joiner = undefined;
    term.open(el('screen'));
    if (window.mobile) cancelTouch = bindTerminalTouch(term);
    useHostWidths(r.widths, r.shellWidths);
    term.onData(send);
    if(window.mobile)term.buffer.onBufferChange(()=>requestAnimationFrame(resize));
    term.element.addEventListener('paste',e=>{
      const text=e.clipboardData?.getData('text/plain')||'';
      if(/[\r\n\x1b]/.test(text)){e.stopImmediatePropagation();e.preventDefault();bridge('paste');}
    }, true);
    term.onBinary(b => {if (writer && !replay && online) packet('input',{data:btoa(b)});});
    term.parser.registerOscHandler(52, data => {
      if (!replay && writer && online && data.length < 65536) {
        const i=data.indexOf(';'), b=data.slice(i+1);
        if(i>=0 && b!=='?') bridge('clipboard',{data:b});
      }
      return true;
    });
    term.attachCustomKeyEventHandler(e => {
      const hot = e.metaKey || (e.ctrlKey && e.shiftKey);
      if (!hot || !['c','v','f'].includes(e.key.toLowerCase())) return true;
      // Returning false stops xterm, but the browser can still paste the
      // same clipboard data. Let the native bridge own this shortcut.
      if (e.key.toLowerCase()==='v') {
        e.preventDefault();
        e.stopPropagation();
        if (e.type==='keydown' && !e.repeat) bridge('paste');
        return false;
      }
      if (e.type==='keydown') {
        if (e.key.toLowerCase()==='c') copy();
        else bridge('find');
      }
      return false;
    });
    observer=new ResizeObserver(scheduleResize); observer.observe(el('screen'));
    style();
    // Active sessions request a single current-screen snapshot; ended or
    // explicit history views buffer full output and render it once.
    pull(false, !ended && !history);
  }
  function pull(wait=false,snapshot=false){
    if(id && online) packet('pull', snapshot ? {offset,wait,snapshot:true} : {offset,wait});
  }
  function output(r) {
    if(r.id!==id || !term)return;
    const gen=generation, changed=writer!==!!r.writer || ended!==!!r.ended;
    writer=!!r.writer; ended=!!r.ended;
    if(changed || r.reset) cancelTouch?.();
    if(hydrating){
      if(r.reset){pendingChunks=[];replayEnd=Math.min(r.end,r.offset);}
      if(r.data) pendingChunks.push(decodeBase64(r.data));
      offset=r.offset;
      const done = r.snapshot === true || offset >= replayEnd || (ended && offset >= r.end);
      if(!done){
        clearTimeout(polling);
        pull(false,false);
        return;
      }
      const payload = concatChunks(pendingChunks);
      pendingChunks = [];
      const finish = () => {
        if(gen!==generation || !id || !term)return;
        hydrating=false; replay=false;
        term.options.disableStdin=!writer||ended||!online;
        if(!writer || ended) keyboardRequested=false;
        applyResize(writer && !ended);
        el('screen').classList.remove('hydrating');
        term.refresh(0, term.rows - 1);
        bridge('screenReady', {id});
        if(keyboardRequested) focusInput();
        if(writer && !ended && !window.mobile) term.focus();
        clearTimeout(polling);
        const caught = offset >= r.end;
        if(!ended || !caught){
          if(r.follow) pull(caught, false);
          else polling=setTimeout(()=>pull(false,false), caught?24:0);
        }
      };
      if(r.snapshot && r.cols && r.rows && (term.cols !== r.cols || term.rows !== r.rows)) {
        term.resize(r.cols, r.rows);
      }
      if(payload && payload.length) term.write(payload, finish);
      else finish();
      return;
    }
    if(r.reset){term.reset();replay=true;replayEnd=Math.min(r.end,r.offset);}
    if(changed && (!writer || ended))applyResize(false);
    function next(){
      if(gen!==generation || !id)return;
      offset=r.offset;
      const caught=offset>=r.end, first=replay && offset>=replayEnd;
      if(first)replay=false;
      term.options.disableStdin=!writer||ended||replay||!online;
      if(!writer || ended) keyboardRequested=false;
      if(first && keyboardRequested) focusInput();
      if((changed||first)&&writer&&!ended){
        sentCols=0;sentRows=0;
        applyResize(true);
        if(!window.mobile)term.focus();
      }
      clearTimeout(polling);
      if(!ended||!caught){
        if(r.follow)pull(caught,false);
        else polling=setTimeout(()=>pull(false,false),caught?24:0);
      }
    }
    if(r.data) term.write(decodeBase64(r.data),next);
    else next();
  }
  function copy() {
    if(term?.hasSelection()) bridge('copy',{text:term.getSelection()});
  }
  function key(label) {
    const fixed = {Esc:'\x1b',Tab:'\t','Ctrl+C':'\x03','Ctrl+D':'\x04','Ctrl+Z':'\x1a','Ctrl+L':'\x0c',
      F1:'\x1bOP',F2:'\x1bOQ',F3:'\x1bOR',F4:'\x1bOS'};
    const suffix = {'↑':'A','↓':'B','←':'D','→':'C',Home:'H',End:'F',PgUp:'5~',PgDn:'6~',
      F5:'15~',F6:'17~',F7:'18~',F8:'19~',F9:'20~',F10:'21~',F11:'23~',F12:'24~'}[label];
    if (fixed[label]) send(fixed[label]);
    else if (suffix) send('\x1b'+(term.modes.applicationCursorKeysMode&&suffix.length===1?'O':'[')+suffix);
  }
  window.receive=r=>{
    switch(r.kind){
      case 'connected': online=true;break;
      case 'offline':
        cancelTouch?.();
        online=false;writer=false;keyboardRequested=false;clearTimeout(polling);
        if(term)term.options.disableStdin=true;
        break;
      case 'create':case 'attach':mount(r);break;
      case 'output':output(r);break;
      case 'leave':
        cancelTouch?.();cancelTouch=undefined;
        clearTimeout(resizeTimer);resizeTimer=null;
        generation++;clearTimeout(polling);observer?.disconnect();term?.dispose();
        term=null;id=null;writer=false;ended=false;history=false;
        hydrating=false;pendingChunks=[];sentCols=0;sentRows=0;fitted=false;
        modifiers={};
        el('screen').classList.remove('hydrating');
        el('screen').textContent='';break;
      case 'resize':scheduleResize();break;
      case 'paste':
        if(writer && !ended && !replay && online && term) {
          term.paste(r.text);
          if(r.submit) send('\r');
        }
        break;
      case 'copy':copy();break;
      case 'search':
        if(r.previous)search?.findPrevious(r.text);else search?.findNext(r.text);
        break;
      case 'style':Object.assign(appearance,r.values);style();break;
      case 'focus':
        if(r.show) focusInput();
        else {keyboardRequested=false;term?.blur();}
        break;
      case 'modifiers':modifiers={ctrl:r.ctrl,alt:r.alt};break;
      case 'key':if(term)key(r.label);break;
    }
  };
  document.fonts.load('14px JetBrains').then(resize);
})();
