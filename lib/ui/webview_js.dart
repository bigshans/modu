import 'dart:convert';

import '../data/models.dart';

/// 注入网页的译文样式。
///
/// 用暗色媒体查询照顾深色站点；`.modu-src` 是原文文本节点的外包装，
/// 切「仅译文」时只靠一个 html class 隐藏原文，不动 DOM。
const String kWebViewCss = '''
.modu-tr{display:block;width:100%;box-sizing:border-box;margin:.4em 0 0;border-radius:0 6px 6px 0;font-size:.94em;font-weight:400;font-style:normal;line-height:1.75;text-align:inherit;text-transform:none;letter-spacing:normal;white-space:normal;word-break:break-word;color:inherit;opacity:.96}
.modu-style-quote .modu-tr{padding:.35em .65em;border-left:3px solid rgba(179,84,44,.5);background:rgba(179,84,44,.07)}
.modu-style-card .modu-tr{padding:.45em .7em;background:rgba(179,84,44,.07);border-radius:6px}
.modu-style-plain .modu-tr{padding:0;border:0;background:none;border-radius:0;font-size:inherit;line-height:inherit;opacity:1}
@media (prefers-color-scheme:dark){
.modu-style-quote .modu-tr{border-left-color:rgba(216,128,78,.65);background:rgba(216,128,78,.12)}
.modu-style-card .modu-tr{background:rgba(216,128,78,.12)}
}
.modu-only-tr .modu-tr{padding:0!important;margin:0!important;border:0!important;background:none!important;border-radius:0!important;font-size:inherit!important;line-height:inherit!important;opacity:1!important}
.modu-only-tr .modu-src{display:none!important}
.modu-only-tr .modu-f-src{display:none!important}
.modu-only-tr [data-modu-tbl-src]{display:none!important}
.modu-hidden .modu-tr{display:none!important}
.modu-hidden .modu-table-tr{display:none!important}
.modu-table-tr{margin-top:.65em}
''';

/// 页面侧的翻译引擎（v3）。
///
/// 跟沉浸式一个思路，而不是「挑几个选择器」：
/// 1. 用 TreeWalker 走**所有文本节点**，每个文本节点向上找最近的块级祖先当容器，
///    同一个容器里的文本合并成一条译文——所以 `p` 里的 `<a>`、`<strong>` 不会被漏掉，
///    嵌套块也不会把父级文字重复翻一遍；
/// 2. 译文是 `<span class="modu-tr">` 追加在**容器内部**，不用 `<div>` 插在后面，
///    这样 `li` / `td` / `h1` 都不会把文档结构搞坏；
/// 3. 表格整张当一个翻译单元：单元格文字用 `[[n]]` 标记拼成多行送翻，
///    回注时克隆原表、按标记回填译文单元格，原表结构和样式不动；
/// 4. 只有「仅译文」时才把原文文本节点包进 `.modu-src` 隐藏，切回双语/只看原文
///    会原样拆掉——原文始终是同一个文本节点，不复制也不重写；
/// 5. 跳过 script/style/pre/code/输入控件/隐藏元素/`translate=no`，以及已经译过的块。
///
/// 每条脚本都是自安装的：`runJavaScript` 每调用一次都能独立工作，
/// 页面刷新后不需要 Dart 侧额外记账。
const String kInstallBody = r'''
(function(){
  if (window.__modu && window.__modu.stamp === 'v7') return;
  if (!window.__moduScrollWatch) {
    window.__moduScrollWatch = 1;
    window.__moduScrollTick = 0;
    var markScroll = function() { window.__moduScrollTick = (window.__moduScrollTick || 0) + 1; };
    document.addEventListener('scroll', markScroll, true);
    window.addEventListener('resize', markScroll);
  }
  var SKIP = {SCRIPT:1,STYLE:1,NOSCRIPT:1,TEXTAREA:1,CODE:1,PRE:1,KBD:1,SAMP:1,
    SVG:1,MATH:1,IFRAME:1,CANVAS:1,VIDEO:1,AUDIO:1,SELECT:1,OPTION:1,INPUT:1,
    BUTTON:1,HEAD:1,TITLE:1,META:1,LINK:1,TABLE:1};
  var INLINE = {inline:1,'inline-block':1,'inline-flex':1,'inline-grid':1,contents:1,
    'table-row':1,'table-row-group':1,'table-header-group':1,'table-footer-group':1,
    'table-column':1,'table-column-group':1};
  if (window.__moduCss && !document.getElementById('modu-css')) {
    var st = document.createElement('style');
    st.id = 'modu-css';
    st.textContent = window.__moduCss;
    (document.head || document.documentElement).appendChild(st);
  }
  var dispCache = new Map();
  function disp(el) {
    var d = dispCache.get(el);
    if (d === undefined) { d = getComputedStyle(el).display; dispCache.set(el, d); }
    return d;
  }
  function isBlock(el) { var d = disp(el); return !!d && !INLINE[d]; }
  function cls(n) {
    var c = n.className;
    return (typeof c === 'string') ? c : '';
  }
  function rejected(start) {
    // 表格单元格不按普通文本走，整张表由 buildTableUnit 处理。
    if (start.closest && start.closest('table')) return true;
    var n = start;
    for (var i = 0; n && n.nodeType === 1 && i < 24; n = n.parentElement, i++) {
      if (SKIP[n.tagName] || (n.tagName || '').toUpperCase().indexOf('MJX-') === 0) return true;
      var c = cls(n);
      if (c.indexOf('modu-tr') >= 0 || c.indexOf('modu-src') >= 0 || c.indexOf('modu-math') >= 0 ||
          c.indexOf('ztext-math') >= 0 || c.indexOf('MathJax') >= 0 || c.indexOf('katex') >= 0) return true;
      if (n.isContentEditable) return true;
      if (n.getAttribute && n.getAttribute('translate') === 'no') return true;
      if (disp(n) === 'none') return true;
    }
    return false;
  }
  function hasFormulaOrMedia(el) {
    return !!(el.querySelector && el.querySelector(
      'img,video,iframe,svg,math,mjx-container,.modu-math,.ztext-math,.MathJax,.katex'));
  }
  function tableCells(table) {
    var out = [], rows = table.rows || [], i, j;
    for (i = 0; i < rows.length; i++) {
      var row = rows[i];
      if (row.closest && row.closest('table') !== table) continue;
      var cells = row.cells || [];
      for (j = 0; j < cells.length; j++) {
        var cell = cells[j];
        if (cell.closest && cell.closest('table') !== table) continue;
        out.push(cell);
      }
    }
    return out;
  }
  function cellText(cell) {
    var walker = document.createTreeWalker(cell, NodeFilter.SHOW_TEXT, {
      acceptNode: function(nd) {
        if (!nd.nodeValue || !nd.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
        for (var p = nd.parentNode; p && p !== cell; p = p.parentNode) {
          if (p.nodeType !== 1) continue;
          var tag = p.tagName || '';
          if (SKIP[tag] || tag.indexOf('MJX-') === 0 || tag === 'TABLE') return NodeFilter.FILTER_REJECT;
          var c = cls(p);
          if (c.indexOf('modu-tr') >= 0 || c.indexOf('modu-src') >= 0 || c.indexOf('modu-math') >= 0 ||
              c.indexOf('ztext-math') >= 0 || c.indexOf('MathJax') >= 0 || c.indexOf('katex') >= 0) return NodeFilter.FILTER_REJECT;
        }
        return NodeFilter.FILTER_ACCEPT;
      }
    });
    var parts = [], nd;
    while ((nd = walker.nextNode())) {
      var s = (nd.nodeValue || '').replace(/\s+/g, ' ').trim();
      if (s) parts.push(s);
    }
    return parts.join(' ').replace(/\s+/g, ' ').trim();
  }
  function badTableContext(el) {
    if (disp(el) === 'none') return true;
    for (var n = el.parentElement; n && n.nodeType === 1; n = n.parentElement) {
      if (SKIP[n.tagName]) return true;
      var c = cls(n);
      if (c.indexOf('modu-tr') >= 0 || c.indexOf('modu-src') >= 0 || c.indexOf('modu-math') >= 0 ||
          c.indexOf('ztext-math') >= 0 || c.indexOf('MathJax') >= 0 || c.indexOf('katex') >= 0) return true;
      if (n.getAttribute && n.getAttribute('translate') === 'no') return true;
      if (disp(n) === 'none') return true;
    }
    return false;
  }
  // 整张表作为一个翻译单元：单元格文字用 [[n]] 标记拼成多行，
  // 翻译回来后按标记回填到一张克隆表里，原表结构/样式/公式都不动。
  function buildTableUnit(table) {
    if (table.__moduTbl || table.getAttribute('data-modu-tbl-src')) return null;
    var cells = tableCells(table);
    if (!cells.length) return null;
    var rows = table.rows || [], lines = [], markers = [], mi = 0, i, j;
    for (i = 0; i < rows.length; i++) {
      var row = rows[i];
      if (row.closest && row.closest('table') !== table) continue;
      var rc = row.cells || [], parts = [];
      for (j = 0; j < rc.length; j++) {
        var cell = rc[j];
        if (cell.closest && cell.closest('table') !== table) continue;
        var pos = cells.indexOf(cell);
        if (pos < 0) continue;
        if (hasFormulaOrMedia(cell)) continue;
        var txt = cellText(cell);
        if (!txt || !/[\p{L}]/u.test(txt)) continue;
        if (txt.length > 800) txt = txt.slice(0, 800);
        parts.push('[[' + mi + ']] ' + txt);
        markers.push({ mi: mi, pos: pos });
        mi++;
      }
      if (parts.length) lines.push(parts.join(' '));
    }
    if (!markers.length) return null;
    return { el: table, text: lines.join('\n'), cells: cells, markers: markers };
  }
  function isFormulaEl(el) {
    if (!el || el.nodeType !== 1) return false;
    var tag = el.tagName || '';
    if (tag.indexOf('MJX-') === 0 || tag === 'MATH' || tag === 'SVG') return true;
    var c = cls(el);
    return c.indexOf('modu-math') >= 0 || c.indexOf('ztext-math') >= 0 ||
           c.indexOf('MathJax') >= 0 || c.indexOf('katex') >= 0;
  }
  function skipSubtree(el) {
    var tag = el.tagName || '';
    if (SKIP[tag]) return true;
    var c = cls(el);
    if (c.indexOf('modu-tr') >= 0 || c.indexOf('modu-src') >= 0) return true;
    if (el.getAttribute && el.getAttribute('translate') === 'no') return true;
    if (disp(el) === 'none') return true;
    return false;
  }
  // 重新走一遍这个块：按文档顺序拼出文字，公式换成 [[Fn]] 占位符并记下元素，
  // 这样译文里公式不会丢，回注时把公式克隆进去（原公式在仅译文模式藏掉）。
  function unitText(box) {
    var parts = [], formulas = [];
    function walk(node) {
      if (node.nodeType === 3) {
        var s = (node.nodeValue || '').replace(/\s+/g, ' ').trim();
        if (s) parts.push(s);
        return;
      }
      if (node.nodeType !== 1) return;
      if (node !== box) {
        if (isFormulaEl(node)) {
          var idx = formulas.length;
          formulas.push(node);
          parts.push('[[F' + idx + ']]');
          return;
        }
        if (isBlock(node) || skipSubtree(node)) return;
      }
      for (var c = node.firstChild; c; c = c.nextSibling) walk(c);
    }
    for (var c = box.firstChild; c; c = c.nextSibling) walk(c);
    return { text: parts.join(' ').replace(/\s+/g, ' ').trim(), formulas: formulas };
  }
  function scanEntries(root) {
    var units = [], byEl = new Map(), i;
    var tableUnits = [];
    var tables = root.querySelectorAll ? root.querySelectorAll('table') : [];
    for (i = 0; i < tables.length; i++) {
      var tb = tables[i];
      if (tb.closest && tb.closest('table') !== tb) continue;
      if (badTableContext(tb)) continue;
      var tu = buildTableUnit(tb);
      if (tu) tableUnits.push(tu);
    }
    var walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, null);
    var node, text, el, box, n, u;
    while ((node = walker.nextNode())) {
      text = node.nodeValue;
      if (!text || !text.trim()) continue;
      el = node.parentElement;
      if (!el || rejected(el)) continue;
      box = null;
      for (n = el; n && n.nodeType === 1; n = n.parentElement) {
        if (isBlock(n)) { box = n; break; }
      }
      if (!box) continue;
      u = byEl.get(box);
      if (!u) { u = { el: box, text: '' }; byEl.set(box, u); units.push(u); }
      u.text += (u.text ? ' ' : '') + text.replace(/\s+/g, ' ');
    }
    var entries = [];
    for (i = 0; i < units.length; i++) entries.push(units[i]);
    for (i = 0; i < tableUnits.length; i++) {
      entries.push({ el: tableUnits[i].el, text: tableUnits[i].text, table: tableUnits[i] });
    }
    entries.sort(function(a, b) {
      if (a.el === b.el) return 0;
      return (a.el.compareDocumentPosition(b.el) & Node.DOCUMENT_POSITION_FOLLOWING) ? -1 : 1;
    });
    return entries;
  }
  function assignUnit(u, out, maxText) {
    var id = window.__moduSeq || 0;
    var t;
    if (u.table) {
      t = u.text.trim();
      if (!t || !/[\p{L}]/u.test(t)) return false;
      if (u.el.__moduTbl || u.el.getAttribute('data-modu-id') || u.el.getAttribute('data-modu-tbl-src')) return false;
      u.el.__moduTbl = { id: id, cells: u.table.cells, markers: u.table.markers };
      u.el.setAttribute('data-modu-id', String(id));
      window.__moduSeq = id + 1;
      out.push([id, t.length > 4000 ? t.slice(0, 4000) : t]);
      return true;
    }
    if (u.el.getAttribute('data-modu-tr') || u.el.getAttribute('data-modu-id')) return false;
    var ut = unitText(u.el);
    t = ut.text.replace(/\s+/g, ' ').trim();
    var plain = t.replace(/\[\[F\d+\]\]/g, '').trim();
    if (plain.length < 2) return false;
    if (!/[\p{L}]/u.test(plain)) return false;
    u.el.__moduFormulas = ut.formulas;
    u.el.setAttribute('data-modu-id', String(id));
    window.__moduSeq = id + 1;
    out.push([id, t.length > maxText ? t.slice(0, maxText) : t]);
    return true;
  }
  function collect(max) {
    max = max || 400;
    // 阅读模式下原页面还在 DOM 里（只是被藏起来），只抓阅读层，别把底下原页也翻了
    var root = document.getElementById('modu-reader') || document.body || document.documentElement;
    if (!root) return [];
    dispCache.clear();
    var entries = scanEntries(root);
    var out = [], i;
    for (i = 0; i < entries.length && out.length < max; i++) {
      assignUnit(entries[i], out, 1500);
    }
    return out;
  }
  // 只抓当前视口附近（上下各 margin 个视口高度）的待翻译块；滚动/布局变化后再抓下一段。
  function collectWindow(max, margin) {
    max = max || 12;
    var root = document.getElementById('modu-reader') || document.body || document.documentElement;
    var tick = window.__moduScrollTick || 0;
    if (!root) return { units: [], tick: tick, remaining: 0 };
    dispCache.clear();
    var vh = window.innerHeight || document.documentElement.clientHeight || 800;
    var m = (margin === undefined ? 0.8 : margin) * vh;
    var entries = scanEntries(root);
    var inView = [], near = [], remaining = 0, i, u, r;
    for (i = 0; i < entries.length; i++) {
      u = entries[i];
      if (u.table) {
        if (u.el.__moduTbl || u.el.getAttribute('data-modu-id') || u.el.getAttribute('data-modu-tbl-src')) continue;
      } else if (u.el.getAttribute('data-modu-tr') || u.el.getAttribute('data-modu-id')) {
        continue;
      }
      try { r = u.el.getBoundingClientRect(); } catch (_) { r = null; }
      if (!r) { remaining++; continue; }
      if (r.width === 0 && r.height === 0) { remaining++; continue; }
      if (r.bottom > 0 && r.top < vh) inView.push(u);
      else if (r.bottom >= -m && r.top <= vh + m) near.push(u);
      else remaining++;
    }
    var ordered = inView.concat(near);
    var out = [];
    for (i = 0; i < ordered.length && out.length < max; i++) {
      assignUnit(ordered[i], out, 1500);
    }
    return {
      units: out,
      tick: tick,
      remaining: Math.max(0, inView.length + near.length + remaining - out.length)
    };
  }
  function scrollTick() {
    return window.__moduScrollTick || 0;
  }
  function wrapSrc(box) {
    var walker = document.createTreeWalker(box, NodeFilter.SHOW_TEXT, {
      acceptNode: function(nd) {
        if (!nd.nodeValue || !nd.nodeValue.trim()) return NodeFilter.FILTER_REJECT;
        for (var p = nd.parentNode; p && p !== box; p = p.parentNode) {
          var c = cls(p);
          if ((p.tagName || '').toUpperCase().indexOf('MJX-') === 0 ||
              c.indexOf('modu-tr') >= 0 || c.indexOf('modu-src') >= 0 || c.indexOf('modu-math') >= 0 ||
              c.indexOf('ztext-math') >= 0 || c.indexOf('MathJax') >= 0 || c.indexOf('katex') >= 0) return NodeFilter.FILTER_REJECT;
          if (p.tagName === 'TABLE') return NodeFilter.FILTER_REJECT;
        }
        return NodeFilter.FILTER_ACCEPT;
      }
    });
    var list = [], nd;
    while ((nd = walker.nextNode())) list.push(nd);
    for (var i = 0; i < list.length; i++) {
      var t = list[i];
      var sp = document.createElement('span');
      sp.className = 'modu-src';
      t.parentNode.insertBefore(sp, t);
      sp.appendChild(t);
    }
  }
  function findTr(box) {
    for (var c = box.firstElementChild; c; c = c.nextElementSibling) {
      if (cls(c).indexOf('modu-tr') >= 0) return c;
    }
    return null;
  }
  function parseMarkers(text) {
    var out = {}, re = /\[\[\s*(\d+)\s*\]\]/g, m, last = null, start = 0;
    while ((m = re.exec(text))) {
      if (last !== null) out[last] = text.slice(start, m.index).trim();
      last = m[1];
      start = re.lastIndex;
    }
    if (last !== null) out[last] = text.slice(start).trim();
    return out;
  }
  function injectTable(table, meta, translated) {
    var map = parseMarkers(translated || '');
    if (!Object.keys(map).length) return false;
    var clone = table.cloneNode(true);
    clone.removeAttribute('id');
    clone.removeAttribute('data-modu-id');
    clone.removeAttribute('data-modu-tbl-src');
    clone.removeAttribute('data-modu-tr');
    if (clone.classList) clone.classList.add('modu-table-tr');
    else clone.className = (clone.className || '') + ' modu-table-tr';
    clone.setAttribute('data-modu-tbl-for', String(meta.id));
    var dst = tableCells(clone);
    for (var i = 0; i < meta.markers.length; i++) {
      var mk = meta.markers[i];
      var txt = map[String(mk.mi)];
      if (!txt) continue;
      var cell = dst[mk.pos];
      if (!cell || hasFormulaOrMedia(cell)) continue;
      cell.textContent = txt;
    }
    var old = document.querySelectorAll('[data-modu-tbl-for="' + meta.id + '"]');
    for (var k = 0; k < old.length; k++) old[k].remove();
    table.setAttribute('data-modu-tbl-src', String(meta.id));
    if (table.parentNode) table.parentNode.insertBefore(clone, table.nextSibling);
    return true;
  }
  function cloneFormula(el) {
    var c = el.cloneNode(true);
    if (c.classList) c.classList.add('modu-f-copy');
    else c.className = (c.className || '') + ' modu-f-copy';
    if (el.classList) el.classList.add('modu-f-src');
    return c;
  }
  // 把译文里的 [[Fn]] 占位符换回公式元素；翻译丢了占位符也把公式补在末尾。
  function fillWithFormulas(el, text, formulas) {
    var frag = document.createDocumentFragment();
    var used = {};
    var re = /\[\[\s*F(\d+)\s*\]\]/g, m, last = 0;
    while ((m = re.exec(text))) {
      if (m.index > last) frag.appendChild(document.createTextNode(text.slice(last, m.index)));
      var idx = parseInt(m[1], 10);
      var f = formulas && formulas[idx];
      if (f && !used[idx]) {
        used[idx] = true;
        frag.appendChild(cloneFormula(f));
      }
      last = re.lastIndex;
    }
    if (last < text.length) frag.appendChild(document.createTextNode(text.slice(last)));
    if (formulas) {
      for (var i = 0; i < formulas.length; i++) {
        if (used[i]) continue;
        if (frag.childNodes.length) frag.appendChild(document.createTextNode(' '));
        frag.appendChild(cloneFormula(formulas[i]));
      }
    }
    el.textContent = '';
    el.appendChild(frag);
    if (window.__moduRenderMath) {
      try { window.__moduRenderMath(el); } catch (_) {}
    }
  }
  function inject(map) {
    var n = 0, only = document.documentElement.classList.contains('modu-only-tr');
    Object.keys(map).forEach(function(k) {
      var box = document.querySelector('[data-modu-id="' + k + '"]');
      if (!box) return;
      if (box.__moduTbl) {
        if (injectTable(box, box.__moduTbl, map[k])) n++;
        return;
      }
      box.setAttribute('data-modu-tr', '1');
      var tr = findTr(box);
      if (!tr) {
        tr = document.createElement('span');
        tr.className = 'modu-tr';
        tr.setAttribute('dir', 'auto');
        box.appendChild(tr);
      }
      var formulas = box.__moduFormulas || [];
      if (formulas.length) fillWithFormulas(tr, map[k], formulas);
      else tr.textContent = map[k];
      // 只有「仅译文」才需要把原文包起来隐藏；双语模式下不碰原文 DOM
      if (only && !box.__moduWrapped) { wrapSrc(box); box.__moduWrapped = true; }
      n++;
    });
    return n;
  }
  function unwrapAll() {
    var nodes = document.querySelectorAll('.modu-src'), i;
    for (i = 0; i < nodes.length; i++) {
      var sp = nodes[i];
      var t = document.createTextNode(sp.textContent || '');
      if (sp.parentNode) sp.parentNode.replaceChild(t, sp);
    }
    // 拆完要把「已包装」的标记一起清掉，否则下次切到仅译文时不会再包
    nodes = document.querySelectorAll('[data-modu-tr]');
    for (i = 0; i < nodes.length; i++) nodes[i].__moduWrapped = false;
  }
  function setView(view) {
    var de = document.documentElement;
    if (view === 'translated') {
      // 原文本来就是同一个文本节点，包一层 inline span 只是为了能用 CSS 藏起来；
      // 切回双语/只看原文时会原样拆掉，不复制、不重写文字。
      var boxes = document.querySelectorAll('[data-modu-tr]'), i;
      for (i = 0; i < boxes.length; i++) {
        if (!boxes[i].__moduWrapped) { wrapSrc(boxes[i]); boxes[i].__moduWrapped = true; }
      }
      de.classList.add('modu-only-tr');
    } else {
      unwrapAll();
      de.classList.remove('modu-only-tr');
    }
    de.classList.toggle('modu-hidden', view === 'hidden');
    return view;
  }
  function reset() {
    var i, nodes = document.querySelectorAll('.modu-tr, .modu-table-tr, [data-modu-tbl-for]');
    for (i = 0; i < nodes.length; i++) nodes[i].remove();
    unwrapAll();
    nodes = document.querySelectorAll('.modu-f-src');
    for (i = 0; i < nodes.length; i++) {
      if (nodes[i].classList) nodes[i].classList.remove('modu-f-src');
    }
    nodes = document.querySelectorAll('[data-modu-id], [data-modu-tbl-src]');
    for (i = 0; i < nodes.length; i++) {
      var b = nodes[i];
      b.removeAttribute('data-modu-id');
      b.removeAttribute('data-modu-tr');
      b.removeAttribute('data-modu-tbl-src');
      b.__moduWrapped = false;
      b.__moduTbl = null;
      b.__moduFormulas = null;
    }
    var de = document.documentElement;
    de.classList.remove('modu-only-tr');
    de.classList.remove('modu-hidden');
    return true;
  }
  window.__modu = {stamp: 'v7', collect: collect, collectWindow: collectWindow, scrollTick: scrollTick, inject: inject, setView: setView, reset: reset};
})();
''';

/// 安装（幂等）：写样式表 + 挂 `window.__modu`
///
/// [style] 双语译文的展示样式：quote（左竖线）/ card（卡片）/ plain（普通段落）
String buildInstallJs({String style = 'quote'}) =>
    'window.__moduCss = ${jsonEncode(kWebViewCss)};\n'
    '(function(){var de=document.documentElement;if(!de)return;'
    'de.classList.remove("modu-style-quote","modu-style-card","modu-style-plain");'
    'de.classList.add(${jsonEncode('modu-style-$style')});})();\n'
    '$kInstallBody';

/// 抓待翻译文本块，返回 `[[id, text], ...]`，按文档顺序
String buildCollectJs(int maxUnits) =>
    '$kInstallBody\nwindow.__modu.collect($maxUnits);';

/// 只抓当前视口窗口附近的待翻译块（滚动懒翻译用）。
/// 返回值是 `{units: [[id, text], ...], tick: 当前滚动计数}`。
String buildCollectWindowJs(int maxUnits, {double margin = 0.8}) =>
    'window.__modu && window.__modu.collectWindow'
    ' ? window.__modu.collectWindow($maxUnits, $margin)'
    ' : {units: [], tick: -1};';

/// 便宜的滚动状态查询：不扫描 DOM、不重新注入安装脚本
String buildScrollTickJs() =>
    'window.__modu && window.__modu.scrollTick ? window.__modu.scrollTick() : -1;';

/// 回注译文（脚本已在 `buildInstallJs` 里装过；这里只发调用，别每次传 20KB）
String buildInjectJs(Map<int, String> batch) {
  final map = {for (final e in batch.entries) '${e.key}': e.value};
  return 'window.__modu ? window.__modu.inject(${jsonEncode(map)}) : 0;';
}

/// bilingual / translated / hidden
String buildSetViewJs(String view) =>
    'window.__modu ? window.__modu.setView(${jsonEncode(view)}) : null;';

/// 清掉本页所有译文和包装，回到原始 DOM
String buildResetJs() => 'window.__modu ? window.__modu.reset() : false;';

// --------------------------------------------------------------- 去广告

/// 广告位样式：宁可少隐藏，也别误伤「header / read / loading」这种带 ad 的正常词。
const String kAdBlockCss = '''
.adsbygoogle,ins.adsbygoogle,.advertisement,.advertising,.advert,.ad-banner,.ad-container,.ad-wrapper,.ad-slot,.ad-unit,.ads-container,.ads-wrapper,.adsbox,.banner-ad,.gpt-ad,.taboola,.outbrain,[id^="google_ads_iframe"],[data-ad-slot],[data-ad-client],[data-ad-format],[aria-label="Advertisement"],iframe[src*="doubleclick.net"],iframe[src*="googlesyndication.com"],iframe[src*="googletagservices.com"],iframe[src*="amazon-adsystem.com"],iframe[src*="taboola.com"],iframe[src*="outbrain.com"]{display:none!important;visibility:hidden!important;height:0!important;min-height:0!important}
''';

const String _adSelector =
    '.adsbygoogle,ins.adsbygoogle,.advertisement,.advertising,.advert,.ad-banner,.ad-container,.ad-wrapper,.ad-slot,.ad-unit,.ads-container,.ads-wrapper,.adsbox,.banner-ad,.gpt-ad,.taboola,.outbrain,[id^="google_ads_iframe"],[data-ad-slot],[data-ad-client],[data-ad-format],[aria-label="Advertisement"],iframe[src*="doubleclick.net"],iframe[src*="googlesyndication.com"],iframe[src*="googletagservices.com"],iframe[src*="amazon-adsystem.com"],iframe[src*="taboola.com"],iframe[src*="outbrain.com"]';

/// 页面侧去广告：documentStart 注入 CSS 先藏住，MutationObserver 再清掉后加载的。
/// 幂等，页面刷新后自动重装；[buildAdBlockJs] 也用于页面加载完的兜底调用。
const String kAdBlockBody = r'''
(function(){
  if (window.__moduAdBlock) return;
  window.__moduAdBlock = 1;
  var SEL = __AD_SEL__;
  var TOKEN = /(^|[\s_-])(ads?|advert|advertisement|advertising|sponsor|sponsored|promo|adsbygoogle|dfp)([\s_-]|$)/i;
  var AD_URL = /doubleclick\.net|googlesyndication\.com|googletagservices\.com|amazon-adsystem\.com|taboola\.com|outbrain\.com/i;
  function addStyle(){
    if (document.getElementById('modu-adblock-css')) return true;
    var parent = document.head || document.documentElement;
    if (!parent) return false;
    var st = document.createElement('style');
    st.id = 'modu-adblock-css';
    st.textContent = window.__moduAdBlockCss || '';
    parent.appendChild(st);
    return true;
  }
  function inReader(el){
    try { return !!(el.closest && el.closest('#modu-reader')); } catch (_) { return false; }
  }
  function byName(el){
    if (!el || el.nodeType !== 1) return false;
    var tag = el.tagName;
    if (tag === 'HTML' || tag === 'BODY' || tag === 'MAIN' || tag === 'ARTICLE' || tag === 'HEAD') return false;
    if (inReader(el)) return false;
    if (tag === 'IFRAME' && AD_URL.test(el.src || el.getAttribute('src') || '')) return true;
    var id = el.id || '';
    var cls = (typeof el.className === 'string') ? el.className : '';
    var sig = id + ' ' + cls;
    if (!TOKEN.test(sig)) return false;
    if (el.querySelector && el.querySelector('article, main')) return false;
    var text = (el.textContent || '').trim();
    if (text.length > 1200) return false;
    return true;
  }
  function kill(el){
    if (!el || el.nodeType !== 1) return false;
    if (inReader(el)) return false;
    if (el.tagName === 'HTML' || el.tagName === 'BODY') return false;
    try { el.remove(); return true; } catch (_) { return false; }
  }
  function scan(root){
    if (!root || root.nodeType !== 1) return;
    if (root.tagName === 'HTML' || root.tagName === 'BODY') {
      // 根节点本身不删，只扫里面的
    } else if ((root.matches && root.matches(SEL)) || byName(root)) {
      kill(root);
      return;
    }
    if (!root.querySelectorAll) return;
    var nodes = root.querySelectorAll(SEL), i;
    for (i = 0; i < nodes.length; i++) kill(nodes[i]);
    nodes = root.querySelectorAll('[id],[class]');
    for (i = 0; i < nodes.length; i++) {
      if (nodes[i].isConnected && byName(nodes[i])) kill(nodes[i]);
    }
  }
  var pending = [], scheduled = false;
  function drain(){
    scheduled = false;
    var list = pending;
    pending = [];
    for (var i = 0; i < list.length; i++) {
      var n = list[i];
      if (n && n.isConnected) scan(n);
    }
  }
  function enqueue(n){
    if (!n || n.nodeType !== 1 || inReader(n)) return;
    pending.push(n);
    if (!scheduled) { scheduled = true; setTimeout(drain, 80); }
  }
  function start(){
    if (window.__moduAdBlockStarted) return;
    window.__moduAdBlockStarted = 1;
    addStyle();
    if (document.documentElement) scan(document.documentElement);
    if (window.MutationObserver) {
      var obs = new MutationObserver(function(muts){
        for (var i = 0; i < muts.length; i++) {
          var added = muts[i].addedNodes;
          for (var j = 0; j < added.length; j++) enqueue(added[j]);
        }
      });
      obs.observe(document.documentElement || document, {childList: true, subtree: true});
      window.__moduAdBlockObs = obs;
    }
  }
  if (!addStyle()) document.addEventListener('DOMContentLoaded', addStyle);
  if (document.documentElement) start();
  else document.addEventListener('DOMContentLoaded', start);
})();
''';

String buildAdBlockJs() =>
    'window.__moduAdBlockCss = ${jsonEncode(kAdBlockCss)};\n'
    '${kAdBlockBody.replaceAll('__AD_SEL__', jsonEncode(_adSelector))}';

// --------------------------------------------------------------- 阅读模式

/// 阅读模式正文页样式。用 `#modu-reader` 前缀压住原站点样式，深浅色都照顾。
const String kReaderCss = '''
html.modu-reader-on,html.modu-reader-on body{overflow:hidden!important;height:100%!important}
html.modu-reader-on body>*:not(#modu-reader){display:none!important}
#modu-reader{position:fixed;inset:0;z-index:2147483646;overflow-y:auto;-webkit-overflow-scrolling:touch;box-sizing:border-box;background:#fff;color:#1c1c1e;font-family:-apple-system,BlinkMacSystemFont,"Segoe UI","Noto Sans SC","PingFang SC","Microsoft YaHei",sans-serif;line-height:1.8;font-size:18px;padding:28px 20px 80px;text-align:left}
#modu-reader *{box-sizing:border-box}
#modu-reader .modu-reader-inner{max-width:680px;margin:0 auto}
#modu-reader h1.modu-reader-title{font-size:1.5em;line-height:1.35;margin:0 0 .35em;font-weight:700;color:inherit}
#modu-reader .modu-reader-byline{color:#8e8e93;font-size:.78em;margin-bottom:1.4em}
#modu-reader p{margin:0 0 1.05em;font-size:1em;line-height:1.85;color:inherit;text-indent:0}
#modu-reader h1,#modu-reader h2,#modu-reader h3,#modu-reader h4,#modu-reader h5,#modu-reader h6{line-height:1.35;margin:1.4em 0 .6em;font-weight:700;color:inherit}
#modu-reader img{max-width:100%;height:auto;display:block;margin:.8em auto;border-radius:6px}
#modu-reader video{max-width:100%;width:100%;height:auto;max-height:80vh;display:block;margin:1em auto;border-radius:8px;background:#000}
#modu-reader audio{max-width:100%;display:block;margin:1em auto}
#modu-reader iframe{max-width:100%;width:100%;aspect-ratio:16/9;border:0;display:block;margin:1em auto;border-radius:8px;background:#000}
#modu-reader figure{margin:1em 0}
#modu-reader figcaption{font-size:.8em;color:#8e8e93;text-align:center;margin-top:.4em}
#modu-reader a{color:#b3542c;text-decoration:none;border-bottom:1px solid rgba(179,84,44,.3)}
#modu-reader blockquote{margin:1em 0;padding:.4em 0 .4em 1em;border-left:3px solid rgba(179,84,44,.45);color:#555;background:none}
#modu-reader pre{overflow-x:auto;background:#f5f5f7;padding:12px 14px;border-radius:8px;font-size:.82em;line-height:1.6}
#modu-reader code{font-family:ui-monospace,SFMono-Regular,Menlo,Consolas,monospace;font-size:.9em}
#modu-reader table{border-collapse:collapse;width:100%;font-size:.85em;margin:1em 0;display:block;overflow-x:auto}
#modu-reader th,#modu-reader td{border:1px solid #ddd;padding:6px 8px}
#modu-reader .li{display:flex;gap:.55em;margin:.35em 0}
#modu-reader .mk{flex:none;opacity:.5}
#modu-reader hr{border:none;border-top:1px solid #ddd;margin:2em auto;width:40%}
#modu-reader .modu-math{display:inline-block;vertical-align:middle}
#modu-reader .modu-math[data-display="true"]{display:block;text-align:center;margin:1em 0;overflow-x:auto}
#modu-reader .modu-math .katex-display{margin:.2em 0}
#modu-reader .modu-tr{margin:.35em 0 .1em;padding:.3em .6em;font-size:.86em;line-height:1.7}
#modu-reader h1 .modu-tr,#modu-reader h2 .modu-tr,#modu-reader h3 .modu-tr,#modu-reader h4 .modu-tr{font-size:.68em;line-height:1.55;margin-top:.3em}
#modu-reader .modu-reader-title .modu-tr{font-size:.66em}
#modu-reader .modu-reader-byline .modu-tr{font-size:.9em}
html.modu-style-plain #modu-reader .modu-tr{padding:0;margin:.25em 0 .1em;font-size:inherit;line-height:inherit}
html.modu-style-plain #modu-reader h1 .modu-tr,html.modu-style-plain #modu-reader h2 .modu-tr,html.modu-style-plain #modu-reader h3 .modu-tr,html.modu-style-plain #modu-reader h4 .modu-tr,html.modu-style-plain #modu-reader .modu-reader-title .modu-tr,html.modu-style-plain #modu-reader .modu-reader-byline .modu-tr{font-size:inherit;line-height:inherit;margin:0}
html.modu-only-tr #modu-reader .modu-tr{padding:0!important;margin:0!important;border:0!important;background:none!important;border-radius:0!important;font-size:inherit!important;line-height:inherit!important}
html.modu-only-tr #modu-reader h1 .modu-tr,html.modu-only-tr #modu-reader h2 .modu-tr,html.modu-only-tr #modu-reader h3 .modu-tr,html.modu-only-tr #modu-reader h4 .modu-tr,html.modu-only-tr #modu-reader .modu-reader-title .modu-tr,html.modu-only-tr #modu-reader .modu-reader-byline .modu-tr{font-size:inherit!important;line-height:inherit!important;margin:0!important}
@media (prefers-color-scheme:dark){
#modu-reader{background:#111214;color:#d9d9dc}
#modu-reader a{color:#d8804e;border-bottom-color:rgba(216,128,78,.35)}
#modu-reader blockquote{color:#a0a0a6;border-left-color:rgba(216,128,78,.55)}
#modu-reader pre{background:#1c1d20}
#modu-reader th,#modu-reader td{border-color:#33343a}
#modu-reader hr{border-top-color:#33343a}
}
''';

String _escHtml(String s) => s
    .replaceAll('&', '&amp;')
    .replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;')
    .replaceAll('"', '&quot;');

/// 把提取出来的正文块拼成阅读模式 HTML。
/// 标题和首个一级标题重复时只留一个，避免页面上出现两遍大标题。
String buildReaderArticleHtml({
  required String title,
  String byline = '',
  required List<Block> blocks,
}) {
  final t = title.trim();
  var start = 0;
  if (t.isNotEmpty &&
      blocks.isNotEmpty &&
      blocks.first.kind == BlockKind.heading &&
      blocks.first.text.trim() == t) {
    start = 1;
  }
  final buf = StringBuffer('<div class="modu-reader-inner">');
  if (t.isNotEmpty) {
    buf.write('<h1 class="modu-reader-title">${_escHtml(t)}</h1>');
  }
  if (byline.trim().isNotEmpty) {
    buf.write(
      '<div class="modu-reader-byline" translate="no">${_escHtml(byline.trim())}</div>',
    );
  }
  for (var i = start; i < blocks.length; i++) {
    final b = blocks[i];
    switch (b.kind) {
      case BlockKind.image:
        buf.write('<figure>${b.html}</figure>');
      case BlockKind.video:
        buf.write('<div class="modu-reader-media">${b.html}</div>');
      case BlockKind.divider:
        buf.write('<hr/>');
      case BlockKind.paragraph:
      case BlockKind.heading:
      case BlockKind.quote:
      case BlockKind.code:
      case BlockKind.list:
      case BlockKind.table:
      case BlockKind.details:
        buf.write(b.html);
    }
  }
  buf.write('</div>');
  return buf.toString();
}

/// 阅读模式里把 [kMathClass] 标记交给 KaTeX 渲染（CDN 加载失败时保留 `$...$` 原文）。
const String kReaderMathBody = r'''
  window.__moduRenderMath = function(root) {
    if (!root || !root.querySelectorAll) return;
    function render() {
      if (!window.katex) return;
      var nodes = root.querySelectorAll('.modu-math');
      for (var i = 0; i < nodes.length; i++) {
        var el = nodes[i];
        var tex = el.getAttribute('data-tex') || '';
        if (!tex) continue;
        try {
          window.katex.render(tex, el, {
            displayMode: el.getAttribute('data-display') === 'true',
            throwOnError: false
          });
        } catch (_) {}
      }
    }
    if (!root.querySelectorAll('.modu-math').length) return;
    if (window.katex) { render(); return; }
    if (!document.getElementById('modu-katex-css')) {
      var link = document.createElement('link');
      link.id = 'modu-katex-css';
      link.rel = 'stylesheet';
      link.href = 'https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.css';
      (document.head || document.documentElement).appendChild(link);
    }
    var s = document.getElementById('modu-katex-js');
    if (s) {
      s.addEventListener('load', render);
      if (window.katex) render();
      return;
    }
    s = document.createElement('script');
    s.id = 'modu-katex-js';
    s.src = 'https://cdn.jsdelivr.net/npm/katex@0.16.11/dist/katex.min.js';
    s.onload = render;
    (document.head || document.documentElement).appendChild(s);
  };
''';

/// 暂停页面里所有音视频（应用退后台 / 收进托盘 / 离开页面时调用）。
/// 跨域嵌入 iframe 没法直接 pause，只能先把 src 卸掉，下次恢复窗口时再装回去。
String buildPauseMediaJs() => r'''
(function(){
  var n = 0;
  try {
    var media = document.querySelectorAll('audio, video');
    for (var i = 0; i < media.length; i++) {
      try { media[i].pause(); n++; } catch (_) {}
    }
    var frames = document.querySelectorAll('iframe[src]');
    for (var j = 0; j < frames.length; j++) {
      var f = frames[j];
      var src = f.getAttribute('src') || '';
      if (!src || src === 'about:blank') continue;
      if (!/youtube|youtu\\.be|vimeo|bilibili|soundcloud|spotify|player|embed|video|audio/i.test(src)) continue;
      if (!f.hasAttribute('data-modu-paused-src')) f.setAttribute('data-modu-paused-src', src);
      try { f.setAttribute('src', 'about:blank'); } catch (_) {}
      n++;
    }
  } catch (_) {}
  return n;
})();
''';

/// 恢复被 [buildPauseMediaJs] 卸掉 src 的 iframe（不会自动播放）
String buildResumePausedMediaJs() => r'''
(function(){
  var frames = document.querySelectorAll('iframe[data-modu-paused-src]');
  for (var i = 0; i < frames.length; i++) {
    var f = frames[i];
    var src = f.getAttribute('data-modu-paused-src');
    if (src) f.setAttribute('src', src);
    f.removeAttribute('data-modu-paused-src');
  }
  return frames.length;
})();
''';

/// 阅读模式取文章 HTML 前先在页面里剪掉体积大又没用的节点。
///
/// 关键点：
/// 1. `outerHTML` 整页传回 Dart 时，`<script>/<style>/<link>` 往往占掉大半体积；
/// 2. MathJax v3 渲染后把原始 `$...$` 文本换成了 `<mjx-container>`，TeX 源只在
///    `MathJax.startup.document.math` 里，所以先把它映射回 `data-tex`/`data-display`；
/// 3. 已经注入的译文（`.modu-tr` / `.modu-table-tr` / `.modu-src` / `.modu-f-copy`）
///    必须在序列化前剥掉，否则阅读模式会把译文当成原文、公式也会被翻译副本污染。
String buildReaderSnapshotJs() => r"""
(function(){
  // MathJax v3：把原始 TeX 源临时写到对应的输出节点上，clone 之后立刻还原
  var marked = [];
  try {
    var mj = window.MathJax;
    var list = mj && mj.startup && mj.startup.document && mj.startup.document.math;
    if (list) {
      for (var item of list) {
        var root = item && item.typesetRoot;
        if (!root || !item.math) continue;
        if (root.hasAttribute('data-tex')) continue;
        root.setAttribute('data-tex', item.math);
        root.setAttribute('data-display', item.display ? 'true' : 'false');
        marked.push(root);
      }
    }
  } catch (_) {}
  var html;
  try {
    var clone = document.documentElement.cloneNode(true);
    // 去掉本页翻译留下的包装与译文副本，只留原文
    var trash = clone.querySelectorAll(
      '.modu-tr,.modu-table-tr,[data-modu-tbl-for],.modu-f-copy');
    for (var i = 0; i < trash.length; i++) {
      if (trash[i] && trash[i].parentNode) trash[i].parentNode.removeChild(trash[i]);
    }
    var srcSpans = clone.querySelectorAll('.modu-src');
    for (var j = 0; j < srcSpans.length; j++) {
      var sp = srcSpans[j];
      if (sp && sp.parentNode) {
        sp.parentNode.replaceChild(document.createTextNode(sp.textContent || ''), sp);
      }
    }
    var markedNodes = clone.querySelectorAll(
      '[data-modu-id],[data-modu-tr],[data-modu-tbl-src],.modu-f-src');
    for (var k = 0; k < markedNodes.length; k++) {
      var mn = markedNodes[k];
      if (!mn) continue;
      mn.removeAttribute('data-modu-id');
      mn.removeAttribute('data-modu-tr');
      mn.removeAttribute('data-modu-tbl-src');
      if (mn.classList) mn.classList.remove('modu-f-src');
    }
    // 去掉大块无用节点；但保留 <script type="math/tex">（MathJax v2 的公式源）
    var junk = clone.querySelectorAll('style,noscript,link,canvas,template,object,embed');
    for (var m = 0; m < junk.length; m++) {
      if (junk[m] && junk[m].parentNode) junk[m].parentNode.removeChild(junk[m]);
    }
    var scripts = clone.querySelectorAll('script');
    for (var n = 0; n < scripts.length; n++) {
      var sc = scripts[n];
      var type = (sc.getAttribute('type') || '').toLowerCase();
      if (type.indexOf('math/tex') >= 0) continue;
      if (type.indexOf('application/ld+json') >= 0) continue;
      if (sc.parentNode) sc.parentNode.removeChild(sc);
    }
    html = clone.outerHTML;
  } catch (e) {
    html = document.documentElement.outerHTML;
  } finally {
    for (var r = 0; r < marked.length; r++) {
      marked[r].removeAttribute('data-tex');
      marked[r].removeAttribute('data-display');
    }
  }
  return html;
})();
""";

/// 进入阅读模式：盖一层全屏阅读层，原 DOM 留着不动（关掉能原样回去）
/// [fontSize] 为正文基准字号（px），跟随「正文字号」设置缩放。
String buildReaderOnJs(
  String articleHtml, {
  double fontSize = 18,
  String? fontFamily,
  double width = 680,
  bool widthAuto = false,
}) =>
    '''
(function(){
  // 进阅读模式前，先把原页面里正在播放的音视频停掉；
  // 原页面只是被 CSS 藏起来（没被卸载），不暂停的话声音会一直响还没法关。
  try {
    var media = document.querySelectorAll('audio, video');
    for (var mi = 0; mi < media.length; mi++) {
      var m = media[mi];
      if (m.closest && m.closest('#modu-reader')) continue;
      try { m.pause(); } catch (_) {}
    }
    // 可能正在出声的嵌入 iframe（YouTube/音频播放器）先卸载 src，退出阅读模式再恢复
    var frames = document.querySelectorAll('iframe[src]');
    for (var fi = 0; fi < frames.length; fi++) {
      var f = frames[fi];
      if (f.closest && f.closest('#modu-reader')) continue;
      var src = f.getAttribute('src') || '';
      if (!src || src === 'about:blank') continue;
      if (!/youtube|youtu\\.be|vimeo|bilibili|soundcloud|spotify|player|embed|video|audio/i.test(src)) continue;
      f.setAttribute('data-modu-src', src);
      try { f.setAttribute('src', 'about:blank'); } catch (_) {}
    }
  } catch (_) {}
  var st = document.getElementById('modu-reader-css');
  if (st) { st.textContent = ${jsonEncode(kReaderCss)}; }
  else {
    st = document.createElement('style');
    st.id = 'modu-reader-css';
    st.textContent = ${jsonEncode(kReaderCss)};
    (document.head || document.documentElement).appendChild(st);
  }
  var root = document.getElementById('modu-reader');
  if (!root) {
    root = document.createElement('div');
    root.id = 'modu-reader';
    root.setAttribute('translate', 'yes');
    (document.body || document.documentElement).appendChild(root);
  }
  $kReaderMathBody
  root.innerHTML = ${jsonEncode(articleHtml)};
  root.style.fontSize = ${jsonEncode('${fontSize.toStringAsFixed(1)}px')};
  ${fontFamily == null || fontFamily.isEmpty ? '' : 'root.style.fontFamily = ${jsonEncode(fontFamily)};'}
  var inner = root.querySelector('.modu-reader-inner');
  if (inner) inner.style.maxWidth = ${jsonEncode(widthAuto ? 'none' : '${width.round()}px')};
  window.__moduRenderMath(root);
  document.documentElement.classList.add('modu-reader-on');
  root.scrollTop = 0;
  if (window.scrollTo) window.scrollTo(0, 0);
  return true;
})();
''';

/// 已打开的阅读层跟着设置里的正文字号 / 字体实时变化
String buildReaderStyleJs({
  required double fontSize,
  String? fontFamily,
  double width = 680,
  bool widthAuto = false,
}) =>
    '''
(function(){
  var root = document.getElementById('modu-reader');
  if (root) {
    root.style.fontSize = ${jsonEncode('${fontSize.toStringAsFixed(1)}px')};
    ${fontFamily == null || fontFamily.isEmpty ? '' : 'root.style.fontFamily = ${jsonEncode(fontFamily)};'}
    var inner = root.querySelector('.modu-reader-inner');
    if (inner) inner.style.maxWidth = ${jsonEncode(widthAuto ? 'none' : '${width.round()}px')};
  }
  return true;
})();
''';

/// 退出阅读模式：拿掉阅读层，原页面原样还在
String buildReaderOffJs() => '''
(function(){
  var root = document.getElementById('modu-reader');
  if (root) {
    var media = root.querySelectorAll('audio, video');
    for (var i = 0; i < media.length; i++) {
      try { media[i].pause(); } catch (_) {}
    }
  }
  if (root && root.parentNode) root.parentNode.removeChild(root);
  var st = document.getElementById('modu-reader-css');
  if (st && st.parentNode) st.parentNode.removeChild(st);
  document.documentElement.classList.remove('modu-reader-on');
  // 恢复进入阅读模式时卸掉的 iframe（不会自动播放，只是把页面还原）
  var frames = document.querySelectorAll('iframe[data-modu-src]');
  for (var j = 0; j < frames.length; j++) {
    var f = frames[j];
    var src = f.getAttribute('data-modu-src');
    if (src) f.setAttribute('src', src);
    f.removeAttribute('data-modu-src');
  }
  return true;
})();
''';
