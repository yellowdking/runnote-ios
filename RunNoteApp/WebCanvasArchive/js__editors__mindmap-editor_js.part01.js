function round1(n) {
  return Math.round(n * 10) / 10;
}

function round2(n) {
  return Math.round(n * 100) / 100;
}

function deepClone(obj) {
  return JSON.parse(JSON.stringify(obj));
}

function resolveBranchColor(color, theme) {
  const isDark = theme === 'dark';
  if (!color || color === 'ink') {
    return isDark ? '#C8D6CF' : '#2B3530';
  }
  const lower = String(color).toLowerCase();
  const found = MORANDI_BRANCH_COLORS.find((c) => c.id.toLowerCase() === lower);
  if (found) return isDark ? found.dark : found.light;
  return color;
}

function hexToRgba(hex, alpha) {
  const clean = String(hex || '#4B8B78').replace('#', '');
  if (clean.length !== 6) return `rgba(75, 139, 120, ${alpha})`;
  const r = parseInt(clean.slice(0, 2), 16);
  const g = parseInt(clean.slice(2, 4), 16);
  const b = parseInt(clean.slice(4, 6), 16);
  return `rgba(${r}, ${g}, ${b}, ${alpha})`;
}

function escapeXml(str) {
  return String(str ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

function normalizeContent(raw, fallbackTitle = '中心主题') {
  const src = raw && typeof raw === 'object' ? raw : {};
  const layout = src.layout === 'right' ? 'right' : 'balanced';
  const vp = src.viewport && typeof src.viewport === 'object' ? src.viewport : {};
  const viewport = {
    x: Number.isFinite(Number(vp.x)) ? Number(vp.x) : 0,
    y: Number.isFinite(Number(vp.y)) ? Number(vp.y) : 0,
    zoom: Number.isFinite(Number(vp.zoom)) ? clamp(Number(vp.zoom), MIN_ZOOM, MAX_ZOOM) : 1,
  };

  const nodes = {};
  const rawNodes = src.nodes && typeof src.nodes === 'object' ? src.nodes : {};
  let rootId = typeof src.rootId === 'string' && rawNodes[src.rootId] ? src.rootId : null;

  for (const [key, item] of Object.entries(rawNodes)) {
    if (!item || typeof item !== 'object') continue;
    const id = String(item.id || key);
    nodes[id] = {
      id,
      parentId: item.parentId == null ? null : String(item.parentId),
      text: String(item.text ?? '新节点'),
      color: item.color ? String(item.color) : null,
      collapsed: Boolean(item.collapsed),
      order: Number.isFinite(Number(item.order)) ? Number(item.order) : 0,
    };
    if (!rootId && nodes[id].parentId === null) {
      rootId = id;
    }
  }

  if (!rootId || !nodes[rootId]) {
    rootId = 'root';
    nodes[rootId] = {
      id: rootId,
      parentId: null,
      text: fallbackTitle || '中心主题',
      color: null,
      collapsed: false,
      order: 0,
    };
  }
  nodes[rootId].parentId = null;

  // Break any broken parent links or cycles
  for (const node of Object.values(nodes)) {
    if (node.id === rootId) continue;
    if (!node.parentId || !nodes[node.parentId] || node.parentId === node.id) {
      node.parentId = rootId;
    }
    // Cycle check
    const seen = new Set([node.id]);
    let cur = node.parentId;
    while (cur && nodes[cur]) {
      if (seen.has(cur)) {
        node.parentId = rootId;
        break;
      }
      seen.add(cur);
      cur = nodes[cur].parentId;
    }
  }

  return { layout, viewport, rootId, nodes };
}

/* ---------- Text Measurement & Deterministic Tree Layout ---------- */

let _measureCtx = null;
function getMeasureCtx() {
  if (!_measureCtx) {
    const c = document.createElement('canvas');
    _measureCtx = c.getContext('2d');
  }
  return _measureCtx;
}

function wrapText(text, font, maxTextWidth) {
  const mctx = getMeasureCtx();
  mctx.font = font;
  const paragraphs = String(text || ' ').split('\n');
  const lines = [];
  let longest = 0;

  for (const para of paragraphs) {
    if (!para) {
      lines.push('');
      continue;
    }
    let cur = '';
    for (const ch of para) {
      const next = cur + ch;
      const w = mctx.measureText(next).width;
      if (w > maxTextWidth && cur.length > 0) {
        lines.push(cur);
        longest = Math.max(longest, mctx.measureText(cur).width);
        cur = ch;
      } else {
        cur = next;
      }
    }
    lines.push(cur);
    longest = Math.max(longest, mctx.measureText(cur).width);
  }
  return { lines, maxLineWidth: longest };
}

function measureNodeBox(text, depth) {
  const cfg =
    depth === 0
      ? { font: '600 16.5px "Microsoft YaHei UI", "Segoe UI Variable", "Segoe UI", sans-serif', fontSize: 16.5, lh: 23.5, padX: 46, padY: 26, minW: 126, maxTextW: 214, extraDot: 0, radius: 16 }
      : depth === 1
      ? { font: '500 14.5px "Microsoft YaHei UI", "Segoe UI Variable", "Segoe UI", sans-serif', fontSize: 14.5, lh: 21, padX: 34, padY: 18, minW: 92, maxTextW: 184, extraDot: 15, radius: 13 }
      : { font: '400 13.5px "Microsoft YaHei UI", "Segoe UI Variable", "Segoe UI", sans-serif', fontSize: 13.5, lh: 19.6, padX: 28, padY: 13, minW: 72, maxTextW: 176, extraDot: 14, radius: 12 };

  const { lines, maxLineWidth } = wrapText(text || '新主题', cfg.font, cfg.maxTextW);
  const w = Math.ceil(Math.max(cfg.minW, maxLineWidth + cfg.padX + cfg.extraDot));
  const h = Math.ceil(Math.max(cfg.lh + cfg.padY, lines.length * cfg.lh + cfg.padY));
  return { w, h, lines, ...cfg };
}

/**
 * Build organic tapered curved cubic Bezier polygon path from (x0, y0) to (x3, y3).
 */
function buildTaperedBezierPath(x0, y0, cx1, cy1, cx2, cy2, x3, y3, rStart, rEnd) {
  const steps = 20;
  const pts = [];
  const tangents = [];
  for (let i = 0; i <= steps; i++) {
    const t = i / steps;
    const u = 1 - t;
    const x = u * u * u * x0 + 3 * u * u * t * cx1 + 3 * u * t * t * cx2 + t * t * t * x3;
    const y = u * u * u * y0 + 3 * u * u * t * cy1 + 3 * u * t * t * cy2 + t * t * t * y3;
    const dx = 3 * u * u * (cx1 - x0) + 6 * u * t * (cx2 - cx1) + 3 * t * t * (x3 - cx2);
    const dy = 3 * u * u * (cy1 - y0) + 6 * u * t * (cy2 - cy1) + 3 * t * t * (y3 - cy2);
    const len = Math.hypot(dx, dy) || 1;
    pts.push([x, y]);
    tangents.push([dx / len, dy / len]);
  }

  const upper = [];
  const lower = [];
  for (let i = 0; i <= steps; i++) {
    const t = i / steps;
    const r = rStart + (rEnd - rStart) * t;
    const nx = -tangents[i][1];
    const ny = tangents[i][0];
    upper.push([pts[i][0] + nx * r, pts[i][1] + ny * r]);
    lower.push([pts[i][0] - nx * r, pts[i][1] - ny * r]);
  }

  const poly = [...upper, ...lower.reverse()];
  const d =
    'M ' +
    poly.map((p) => `${round1(p[0])} ${round1(p[1])}`).join(' L ') +
    ' Z';
  return { d, poly };
}

function drawRoundedRectCanvas(c, x, y, w, h, r) {
  const rad = Math.max(0, Math.min(r, w / 2, h / 2));
  c.beginPath();
  c.moveTo(x + rad, y);
  c.lineTo(x + w - rad, y);
  c.quadraticCurveTo(x + w, y, x + w, y + rad);
  c.lineTo(x + w, y + h - rad);
  c.quadraticCurveTo(x + w, y + h, x + w - rad, y + h);
  c.lineTo(x + rad, y + h);
  c.quadraticCurveTo(x, y + h, x, y + h - rad);
  c.lineTo(x, y + rad);
  c.quadraticCurveTo(x, y, x + rad, y);
  c.closePath();
}

/* ---------- Main Editor Factory ---------- */

export function createEditor(container, note, ctx = {}) {
  injectStyles();

  let theme = ctx.theme === 'dark' ? 'dark' : 'light';
  const state = normalizeContent(note?.content, note?.title || '中心主题');

  let selectedId = state.rootId;
  let editingId = null;
  let editingPrevText = '';
  let openPopover = null; // null | 'color' | 'help'

  // Layout cache
  let layoutMap = new Map(); // id -> { id, node, x, y, w, h, cx, cy, depth, side, colorId, visibleChildren, totalChildren, hiddenDescendantCount, metrics }
  let edgesList = []; // { parentId, childId, d, poly, colorId, depth }

  // Drag-to-reparent & panning state
  let isPanning = false;
  let panStart = null;
  let dragNode = null; // { id, startX, startY, active, ghostEl, dropTargetId, pointerWorld }

  // Undo / Redo history
  const history = [];
  let historyIndex = -1;

  function snapshotPayload() {
    return {
      layout: state.layout,
      rootId: state.rootId,
      nodes: deepClone(state.nodes),
    };
  }

  function pushHistory(emitChange = true) {
    if (historyIndex < history.length - 1) {
      history.splice(historyIndex + 1);
    }
    history.push(snapshotPayload());
    if (history.length > MAX_HISTORY) history.shift();
    historyIndex = history.length - 1;
    updateToolbarUI();
    if (emitChange && typeof ctx.onChange === 'function') {
      ctx.onChange(getContent());
    }
  }

  function restoreHistory(idx) {
    if (idx < 0 || idx >= history.length) return;
    historyIndex = idx;
    const snap = deepClone(history[idx]);
    state.layout = snap.layout;
    state.rootId = snap.rootId;
    state.nodes = snap.nodes;
    if (!state.nodes[selectedId]) selectedId = state.rootId;
    editingId = null;
    rebuildAndRender();
    if (typeof ctx.onChange === 'function') {
      ctx.onChange(getContent());
    }
  }

  /* ---------- Build DOM ---------- */

  container.innerHTML = '';
  const root = document.createElement('div');
  root.className = 'rn-mm-root';
  root.dataset.theme = theme;

  const stage = document.createElement('div');
  stage.className = 'rn-mm-stage';
  stage.tabIndex = 0;

  const svg = document.createElementNS('http://www.w3.org/2000/svg', 'svg');
  svg.setAttribute('class', 'rn-mm-svg');
  const svgTransformG = document.createElementNS('http://www.w3.org/2000/svg', 'g');
  const svgBranchesG = document.createElementNS('http://www.w3.org/2000/svg', 'g');
  const svgPreviewG = document.createElementNS('http://www.w3.org/2000/svg', 'g');
  svgTransformG.appendChild(svgBranchesG);
  svgTransformG.appendChild(svgPreviewG);
  svg.appendChild(svgTransformG);

  const worldLayer = document.createElement('div');
  worldLayer.className = 'rn-mm-world';

  stage.appendChild(svg);
  stage.appendChild(worldLayer);
  root.appendChild(stage);

  // Bottom-center unified floating pill toolbar
  const toolbar = document.createElement('div');
  toolbar.className = 'rn-mm-pill rn-mm-toolbar';
  root.appendChild(toolbar);

  // Color popover
  const colorPopover = document.createElement('div');
  colorPopover.className = 'rn-mm-popover';
  root.appendChild(colorPopover);

  // Help popover
  const helpPopover = document.createElement('div');
  helpPopover.className = 'rn-mm-popover is-right';
  helpPopover.innerHTML = `
    <div><span class="rn-mm-kbd">Tab</span>添加子节点</div>
    <div><span class="rn-mm-kbd">Enter</span>添加同级节点</div>
    <div><span class="rn-mm-kbd">Space</span>或双击编辑文字</div>
    <div><span class="rn-mm-kbd">方向键</span>在节点间导航</div>
    <div><span class="rn-mm-kbd">Del</span>删除选中分支</div>
    <div><span class="rn-mm-kbd">拖拽节点</span>重挂父节点</div>
  `;
  root.appendChild(helpPopover);

  // Bottom-right viewport pill
  const vpPill = document.createElement('div');
  vpPill.className = 'rn-mm-pill rn-mm-viewport-pill';
  root.appendChild(vpPill);

  container.appendChild(root);

  /* ---------- Build Toolbar Controls ---------- */

  const btns = {};
  function makeBtn(key, icon, text, title, extraClass = '') {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = `rn-mm-btn ${text ? '' : 'is-icon-only'} ${extraClass}`.trim();
    btn.title = title;
    btn.innerHTML = text ? `${icon}<span class="rn-mm-btn-text">${text}</span>` : icon;
    btns[key] = btn;
    return btn;
  }
  const sep = () => {
    const s = document.createElement('span');
    s.className = 'rn-mm-sep';
    return s;
  };

  toolbar.appendChild(makeBtn('addChild', ICONS.addChild, '子节点', '添加子节点 (Tab)'));
  toolbar.appendChild(makeBtn('addSibling', ICONS.addSibling, '同级', '添加同级节点 (Enter)'));
  toolbar.appendChild(sep());
  toolbar.appendChild(makeBtn('color', ICONS.palette, '配色', '分支配色'));
  toolbar.appendChild(makeBtn('layout', ICONS.layoutBalanced, '左右均衡', '切换排版：左右均衡 / 向右树'));
  toolbar.appendChild(makeBtn('fit', ICONS.fit, '', '居中适配视图 (Ctrl+0)'));
  toolbar.appendChild(sep());
  toolbar.appendChild(makeBtn('undo', ICONS.undo, '', '撤销 (Ctrl+Z)'));
  toolbar.appendChild(makeBtn('redo', ICONS.redo, '', '重做 (Ctrl+Y)'));
  toolbar.appendChild(makeBtn('delete', ICONS.trash, '', '删除选中分支 (Del)', 'is-danger'));

  // Color popover chips
  const colorChips = [];
  for (const c of MORANDI_BRANCH_COLORS) {
    const chip = document.createElement('button');
    chip.type = 'button';
    chip.className = 'rn-mm-color-chip';
    chip.title = c.name;
    chip.dataset.colorId = c.id;
    chip.addEventListener('click', (e) => {
      e.stopPropagation();
      const node = state.nodes[selectedId];
      if (!node) return;
      node.color = c.id;
      pushHistory(true);
      rebuildAndRender();
      setPopover(null);
    });
    colorPopover.appendChild(chip);
    colorChips.push(chip);
  }
  const resetColorBtn = document.createElement('button');
  resetColorBtn.type = 'button';
  resetColorBtn.className = 'rn-mm-color-reset';
  resetColorBtn.textContent = '默认';
  resetColorBtn.title = '继承上级分支颜色';
  resetColorBtn.addEventListener('click', (e) => {
    e.stopPropagation();
    const node = state.nodes[selectedId];
    if (!node) return;
    node.color = null;
    pushHistory(true);
    rebuildAndRender();
    setPopover(null);
  });
  colorPopover.appendChild(resetColorBtn);

  // Viewport pill
  const zoomOutBtn = makeBtn('zoomOut', ICONS.minus, '', '缩小');
  const zoomLabelBtn = document.createElement('button');
  zoomLabelBtn.type = 'button';
  zoomLabelBtn.className = 'rn-mm-zoom-label';
  zoomLabelBtn.title = '重置为 100%';
  zoomLabelBtn.textContent = '100%';
  const zoomInBtn = makeBtn('zoomIn', ICONS.plus, '', '放大');
  const vpFitBtn = makeBtn('vpFit', ICONS.fit, '', '居中适配');
  const helpBtn = makeBtn('help', ICONS.help, '', '快捷键提示');

  vpPill.appendChild(zoomOutBtn);
  vpPill.appendChild(zoomLabelBtn);
  vpPill.appendChild(zoomInBtn);
  vpPill.appendChild(sep());
  vpPill.appendChild(vpFitBtn);
  vpPill.appendChild(helpBtn);

  function setPopover(name) {
    openPopover = openPopover === name ? null : name;
    colorPopover.classList.toggle('is-open', openPopover === 'color');
    helpPopover.classList.toggle('is-open', openPopover === 'help');
    btns.color.classList.toggle('is-active', openPopover === 'color');
    btns.help.classList.toggle('is-active', openPopover === 'help');
  }

  function updateToolbarUI() {
    const isRootSelected = selectedId === state.rootId;
    btns.addSibling.disabled = isRootSelected;
    btns.delete.disabled = isRootSelected;
    btns.undo.disabled = historyIndex <= 0;
    btns.redo.disabled = historyIndex >= history.length - 1;

    const isBalanced = state.layout === 'balanced';
    btns.layout.innerHTML = `${isBalanced ? ICONS.layoutBalanced : ICONS.layoutRight}<span class="rn-mm-btn-text">${isBalanced ? '左右均衡' : '向右树'}</span>`;

    const selNode = state.nodes[selectedId];
    for (const chip of colorChips) {
      const id = chip.dataset.colorId;
      chip.style.background = resolveBranchColor(id, theme);
      chip.classList.toggle('is-active', selNode?.color === id);
    }

    zoomLabelBtn.textContent = `${Math.round(state.viewport.zoom * 100)}%`;
  }

  // Toolbar click handlers
  btns.addChild.addEventListener('click', () => { setPopover(null); addChildNode(selectedId); });
  btns.addSibling.addEventListener('click', () => { setPopover(null); addSiblingNode(selectedId); });
  btns.color.addEventListener('click', (e) => { e.stopPropagation(); setPopover('color'); });
  btns.layout.addEventListener('click', () => {
    setPopover(null);
    state.layout = state.layout === 'balanced' ? 'right' : 'balanced';
    pushHistory(true);
    rebuildAndRender();
    fitToView();
  });
  btns.fit.addEventListener('click', () => { setPopover(null); fitToView(); });
  btns.undo.addEventListener('click', () => { setPopover(null); undo(); });
  btns.redo.addEventListener('click', () => { setPopover(null); redo(); });
  btns.delete.addEventListener('click', () => { setPopover(null); deleteSelectedSubtree(); });

  zoomOutBtn.addEventListener('click', () => zoomBy(1 / 1.2));
  zoomInBtn.addEventListener('click', () => zoomBy(1.2));
  zoomLabelBtn.addEventListener('click', () => {
    state.viewport.zoom = 1;
    centerOnRoot();
  });
  vpFitBtn.addEventListener('click', () => fitToView());
  helpBtn.addEventListener('click', (e) => { e.stopPropagation(); setPopover('help'); });

  /* ---------- Tree Helpers ---------- */

  function getChildren(parentId) {
    return Object.values(state.nodes)
      .filter((n) => n.parentId === parentId)
      .sort((a, b) => (a.order - b.order) || a.id.localeCompare(b.id));
  }

  function countDescendants(nodeId) {
    const kids = getChildren(nodeId);
    let count = kids.length;
    for (const k of kids) count += countDescendants(k.id);
    return count;
  }

  function isDescendant(candidateId, ancestorId) {
    let cur = state.nodes[candidateId];
    const guard = new Set();
    while (cur && cur.parentId && !guard.has(cur.id)) {
      if (cur.parentId === ancestorId) return true;
      guard.add(cur.id);
      cur = state.nodes[cur.parentId];
    }
    return false;
  }

  function reindexChildren(parentId) {
    const kids = getChildren(parentId);
    kids.forEach((k, idx) => {
      k.order = idx;
    });
  }

  /* ---------- Deterministic Auto-Layout ---------- */

  function computeLayout() {
    layoutMap = new Map();
    edgesList = [];

    const rootNode = state.nodes[state.rootId];
    if (!rootNode) return;

    const H_GAP_ROOT = 74;
    const H_GAP_DEEP = 54;
    const V_GAP_TOP = 24;
    const V_GAP_DEEP = 15;

    // Build layout info recursively and compute subtree heights
    function buildSubtree(node, depth, side, inheritedColor) {
      const allChildren = getChildren(node.id);
      const visibleChildren = node.collapsed ? [] : allChildren;
      const metrics = measureNodeBox(node.text, depth);
      const colorId = node.color || inheritedColor;

      const info = {
        id: node.id,
        node,
        depth,
        side,
        colorId,
        w: metrics.w,
        h: metrics.h,
        metrics,
        totalChildren: allChildren.length,
        hiddenDescendantCount: node.collapsed ? countDescendants(node.id) : 0,
        visibleChildren: [],
        subtreeH: metrics.h,
        x: 0,
        y: 0,
        cx: 0,
        cy: 0,
      };

      const vGap = depth === 0 ? V_GAP_TOP : V_GAP_DEEP;
      if (visibleChildren.length > 0) {
        let sumH = 0;
        for (const ch of visibleChildren) {
          const chInfo = buildSubtree(ch, depth + 1, side, colorId);
          info.visibleChildren.push(chInfo);
          sumH += chInfo.subtreeH;
        }
        sumH += (visibleChildren.length - 1) * vGap;
        info.subtreeH = Math.max(info.h, sumH);
      }

      layoutMap.set(node.id, info);
      return info;
    }

    const rootMetrics = measureNodeBox(rootNode.text, 0);
    const rootChildrenAll = getChildren(rootNode.id);
    const rootVisible = rootNode.collapsed ? [] : rootChildrenAll;

    const rootInfo = {
      id: rootNode.id,
      node: rootNode,
      depth: 0,
      side: 'center',
      colorId: rootNode.color || '#4B8B78',
      w: rootMetrics.w,
      h: rootMetrics.h,
