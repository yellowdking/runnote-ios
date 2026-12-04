    const d = `M ${p1.x.toFixed(1)} ${p1.y.toFixed(1)} C ${c1.x.toFixed(1)} ${c1.y.toFixed(1)} ${c2.x.toFixed(1)} ${c2.y.toFixed(1)} ${p2.x.toFixed(1)} ${p2.y.toFixed(1)}`;
    // Cubic Bezier midpoint at t = 0.5
    const mid = {
      x: 0.125 * p1.x + 0.375 * c1.x + 0.375 * c2.x + 0.125 * p2.x,
      y: 0.125 * p1.y + 0.375 * c1.y + 0.375 * c2.y + 0.125 * p2.y,
    };
    return { d, mid, p1, p2 };
  }
  const pts = buildOrthogonalWaypoints(p1, fp, p2, tp);
  const d = polylineToRoundedPath(pts, CORNER_RADIUS);
  const mid = polylineMidpoint(pts);
  return { d, mid, p1, p2 };
}

function extractSvgInner(svgMarkup) {
  const str = String(svgMarkup || '');
  const vbMatch = str.match(/viewBox\s*=\s*["']([^"']+)["']/i);
  const viewBox = vbMatch ? vbMatch[1] : '0 0 24 24';
  const openEnd = str.indexOf('>');
  const closeStart = str.lastIndexOf('</svg>');
  const inner = openEnd >= 0 && closeStart > openEnd ? str.slice(openEnd + 1, closeStart) : '';
  return { viewBox, inner };
}

// Main Editor Factory
export function createEditor(container, note, ctx = {}) {
  injectStyles();

  let theme = ctx.theme === 'dark' ? 'dark' : 'light';
  const state = normalizeContent(note?.content);
  const initialVpWasDefault =
    (!note?.content?.viewport ||
      (state.viewport.x === 0 && state.viewport.y === 0 && state.viewport.zoom === 1)) &&
    (state.nodes.length > 0 || state.groups.length > 0);

  let tool = 'select'; // 'select' | 'connect'
  let defaultLinkStyle = 'orthogonal'; // 'orthogonal' | 'curved'
  let dockCollapsed = false;
  let selection = null; // null | { kind: 'node'|'link'|'group', id: string }
  let pendingConnectFrom = null; // nodeId when clicking in Connect mode
  let spacePressed = false;
  let hasAutoFitted = false;
  let placeCascade = 0;
  let destroyed = false;

  // LAN Discovery Popover State
  const scanState = {
    open: false,
    scanning: false,
    cidrInput: '',
    error: '',
    pendingResult: null, // { cidr, gateway, deviceCount, topology }
  };

  function getRadarSvg() {
    try {
      const fromCtx = ctx?.icons?.ui?.('radar', 16);
      if (typeof fromCtx === 'string' && fromCtx.includes('<svg')) return fromCtx;
    } catch (_) {
      // fallback
    }
    return UI_SVGS.radar;
  }

  // Undo / Redo stacks storing serialized snapshots of { groups, nodes, links }
  const undoStack = [];
  const redoStack = [];
  let inspectorDirtyTimer = null;

  function getDeviceSvg(deviceType) {
    try {
      const fromCtx = ctx?.icons?.device?.(deviceType);
      if (typeof fromCtx === 'string' && fromCtx.includes('<svg')) return fromCtx;
    } catch (_) {
      // Fall back safely
    }
    return FALLBACK_DEVICE_SVGS[deviceType] || FALLBACK_DEVICE_SVGS.router;
  }

  function snapshotModel() {
    return JSON.stringify({
      groups: state.groups,
      nodes: state.nodes,
      links: state.links,
    });
  }

  function pushUndo(prevSnapshot) {
    const snap = prevSnapshot !== undefined ? prevSnapshot : snapshotModel();
    if (undoStack.length && undoStack[undoStack.length - 1] === snap) return;
    undoStack.push(snap);
    if (undoStack.length > MAX_HISTORY) undoStack.shift();
    redoStack.length = 0;
    updateToolbarUI();
  }

  function emitChange() {
    if (typeof ctx.onChange === 'function') {
      ctx.onChange(getContent());
    }
  }

  function getContent() {
    return deepClone({
      gridSnap: state.gridSnap,
      showGrid: state.showGrid,
      viewport: {
        x: Math.round(state.viewport.x * 100) / 100,
        y: Math.round(state.viewport.y * 100) / 100,
        zoom: Math.round(state.viewport.zoom * 1000) / 1000,
      },
      groups: state.groups,
      nodes: state.nodes,
      links: state.links,
    });
  }

  // Build Root DOM
  container.innerHTML = '';
  const root = document.createElement('div');
  root.className = 'rn-topo-root';
  root.dataset.theme = theme;
  root.tabIndex = 0;

  root.innerHTML = `
    <div class="rn-topo-stage ${state.showGrid ? 'is-grid' : ''}">
      <div class="rn-topo-world">
        <div class="rn-topo-groups-layer"></div>
        <svg class="rn-topo-links-svg" xmlns="http://www.w3.org/2000/svg">
          <g class="rn-topo-links-group"></g>
          <g class="rn-topo-guides-group"></g>
          <path class="rn-topo-link-preview" d="" style="display:none"></path>
        </svg>
        <div class="rn-topo-labels-layer"></div>
        <div class="rn-topo-nodes-layer"></div>
      </div>
      <div class="rn-topo-empty" style="display:none">
        <div class="rn-topo-empty-title">开始绘制设备与网络拓扑</div>
      </div>
    </div>

    <aside class="rn-topo-dock" aria-label="设备与子网工具坞">
      <button type="button" class="rn-topo-dock-toggle" title="收折/展开设备坞">${UI_SVGS.chevronLeft}</button>
      <div class="rn-topo-dock-sep"></div>
      <div class="rn-topo-dock-list"></div>
    </aside>

    <div class="rn-topo-toolbar" role="toolbar" aria-label="拓扑画布工具栏">
      <button type="button" class="rn-topo-tool-btn" data-tool="select" title="选择与移动 (V)">${UI_SVGS.select}</button>
      <button type="button" class="rn-topo-tool-btn" data-tool="connect" title="连线模式 (C)">${UI_SVGS.connect}</button>
      <button type="button" class="rn-topo-tool-btn" data-action="add-group" title="添加子网分组框 (G)">${UI_SVGS.subnet}</button>
      <div class="rn-topo-tool-sep"></div>
      <button type="button" class="rn-topo-tool-btn" data-action="toggle-style" title="切换连线样式：折线 / 曲线">${UI_SVGS.ortho}<span>折线</span></button>
      <button type="button" class="rn-topo-tool-btn" data-action="toggle-snap" title="网格吸附">${UI_SVGS.snap}</button>
      <button type="button" class="rn-topo-tool-btn" data-action="auto-tidy" title="自动整理对齐并居中">${UI_SVGS.tidy}</button>
      <button type="button" class="rn-topo-tool-btn" data-action="lan-scan" title="局域网扫描">${getRadarSvg()}<span>局域网扫描</span></button>
      <div class="rn-topo-tool-sep"></div>
      <button type="button" class="rn-topo-tool-btn" data-action="undo" title="${IS_MAC ? '撤销 (⌘Z)' : '撤销 (Ctrl+Z)'}">${UI_SVGS.undo}</button>
      <button type="button" class="rn-topo-tool-btn" data-action="redo" title="${IS_MAC ? '重做 (⇧⌘Z)' : '重做 (Ctrl+Y)'}">${UI_SVGS.redo}</button>
      <button type="button" class="rn-topo-tool-btn is-danger" data-action="delete" title="${IS_MAC ? '删除选中项 (⌫)' : '删除选中项 (Delete)'}">${UI_SVGS.trash}</button>
    </div>

    <div class="rn-topo-viewport-pill" aria-label="画布视图控制">
      <button type="button" class="rn-topo-vp-btn" data-vp="zoom-out" title="缩小">−</button>
      <button type="button" class="rn-topo-vp-btn rn-topo-vp-zoom" data-vp="zoom-reset" title="重置为 100%">100%</button>
      <button type="button" class="rn-topo-vp-btn" data-vp="zoom-in" title="放大">+</button>
      <button type="button" class="rn-topo-vp-btn" data-vp="fit" title="居中适配画布">${UI_SVGS.fit}</button>
      <button type="button" class="rn-topo-vp-btn" data-vp="grid" title="显示/隐藏点阵网格">${UI_SVGS.grid}</button>
    </div>

    <div class="rn-topo-scan-popover" aria-label="局域网扫描"></div>

    <aside class="rn-topo-inspector" aria-label="属性检查器"></aside>
  `;
  container.appendChild(root);

  const stageEl = root.querySelector('.rn-topo-stage');
  const worldEl = root.querySelector('.rn-topo-world');
  const groupsLayerEl = root.querySelector('.rn-topo-groups-layer');
  const linksGroupEl = root.querySelector('.rn-topo-links-group');
  const guidesGroupEl = root.querySelector('.rn-topo-guides-group');
  const previewPathEl = root.querySelector('.rn-topo-link-preview');
  const labelsLayerEl = root.querySelector('.rn-topo-labels-layer');
  const nodesLayerEl = root.querySelector('.rn-topo-nodes-layer');
  const emptyEl = root.querySelector('.rn-topo-empty');
  const dockEl = root.querySelector('.rn-topo-dock');
  const dockToggleEl = root.querySelector('.rn-topo-dock-toggle');
  const dockListEl = root.querySelector('.rn-topo-dock-list');
  const toolbarEl = root.querySelector('.rn-topo-toolbar');
  const vpPillEl = root.querySelector('.rn-topo-viewport-pill');
  const scanPopoverEl = root.querySelector('.rn-topo-scan-popover');
  const inspectorEl = root.querySelector('.rn-topo-inspector');

  // Populate left device dock
  function buildDock() {
    dockListEl.innerHTML = '';
    for (const dev of DEVICE_TYPES) {
      const btn = document.createElement('button');
      btn.type = 'button';
      btn.className = 'rn-topo-dock-item';
      btn.dataset.kind = 'device';
      btn.dataset.deviceType = dev.type;
      btn.title = `${dev.label} · 点击或拖拽添加`;
      btn.innerHTML = getDeviceSvg(dev.type);
      dockListEl.appendChild(btn);
    }
    const sep = document.createElement('div');
    sep.className = 'rn-topo-dock-sep';
    dockListEl.appendChild(sep);

    const grpBtn = document.createElement('button');
    grpBtn.type = 'button';
    grpBtn.className = 'rn-topo-dock-item';
    grpBtn.dataset.kind = 'group';
    grpBtn.title = '子网分组框 · 点击或拖拽添加';
    grpBtn.innerHTML = UI_SVGS.subnet;
    dockListEl.appendChild(grpBtn);
  }
  buildDock();

  // Viewport transform
  function applyViewport() {
    const { x, y, zoom } = state.viewport;
    worldEl.style.transform = `translate3d(${x}px, ${y}px, 0) scale(${zoom})`;
    stageEl.classList.toggle('is-grid', state.showGrid);
    if (state.showGrid) {
      const step = GRID_SIZE * zoom;
      const visualStep = step < 8 ? step * 2 : step;
      stageEl.style.backgroundSize = `${visualStep}px ${visualStep}px`;
      stageEl.style.backgroundPosition = `${x}px ${y}px`;
    }
    const zoomBtn = vpPillEl.querySelector('[data-vp="zoom-reset"]');
    if (zoomBtn) zoomBtn.textContent = `${Math.round(zoom * 100)}%`;
    const gridBtn = vpPillEl.querySelector('[data-vp="grid"]');
    if (gridBtn) gridBtn.classList.toggle('is-active', state.showGrid);
  }

  function screenToWorld(clientX, clientY) {
    const rect = stageEl.getBoundingClientRect();
    return {
      x: (clientX - rect.left - state.viewport.x) / state.viewport.zoom,
      y: (clientY - rect.top - state.viewport.y) / state.viewport.zoom,
    };
  }

  function getViewportCenterWorld() {
    const rect = stageEl.getBoundingClientRect();
    const cx = (rect.width / 2 - state.viewport.x) / state.viewport.zoom;
    const cy = (rect.height / 2 - state.viewport.y) / state.viewport.zoom;
    return { x: cx, y: cy };
  }

  // Rendering helpers
  function getNodeById(id) {
    return state.nodes.find((n) => n.id === id) || null;
  }
  function getGroupById(id) {
    return state.groups.find((g) => g.id === id) || null;
  }
  function getLinkById(id) {
    return state.links.find((l) => l.id === id) || null;
  }

  function renderGroups() {
    const isDark = theme === 'dark';
    groupsLayerEl.innerHTML = '';
    for (const g of state.groups) {
      const el = document.createElement('div');
      el.className = 'rn-topo-group';
      if (selection?.kind === 'group' && selection.id === g.id) {
        el.classList.add('is-selected');
      }
      el.dataset.groupId = g.id;
      const col = adaptColor(g.color || '#4B8B78', isDark);
      el.style.left = `${g.x}px`;
      el.style.top = `${g.y}px`;
      el.style.width = `${g.w}px`;
      el.style.height = `${g.h}px`;
      el.style.setProperty('--group-color', col);
      el.style.setProperty('--group-border', hexToRgba(col, isDark ? 0.52 : 0.45));
      el.style.setProperty('--group-bg', hexToRgba(col, isDark ? 0.11 : 0.065));
      el.style.setProperty('--group-ring', hexToRgba(col, 0.18));

      el.innerHTML = `
        <div class="rn-topo-group-header">
          <span class="rn-topo-group-title">${escapeHtml(g.title || '子网分组')}</span>
          ${g.subnet ? `<span class="rn-topo-group-cidr">${escapeHtml(g.subnet)}</span>` : ''}
        </div>
        <div class="rn-topo-group-resize" title="拖拽调整大小"></div>
      `;
      groupsLayerEl.appendChild(el);
    }
  }

  function renderNodes() {
    const isDark = theme === 'dark';
    nodesLayerEl.innerHTML = '';
    for (const n of state.nodes) {
      const el = document.createElement('div');
      el.className = 'rn-topo-node';
      if (selection?.kind === 'node' && selection.id === n.id) el.classList.add('is-selected');
      if (pendingConnectFrom === n.id) el.classList.add('is-connect-source');
      el.dataset.nodeId = n.id;
      el.style.left = `${n.x}px`;
      el.style.top = `${n.y}px`;

      const col = adaptColor(n.color || DEVICE_MAP[n.deviceType]?.defaultColor || '#4B8B78', isDark);
      el.style.setProperty('--node-color', col);
      el.style.setProperty('--node-tint', hexToRgba(col, isDark ? 0.18 : 0.12));

      const statusCol = getStatusColor(n.status, isDark);
      const subtitle = n.ip?.trim() ? n.ip.trim() : (n.role?.trim() || DEVICE_MAP[n.deviceType]?.label || '');
      const isRoleSub = !n.ip?.trim();

      el.innerHTML = `
        <div class="rn-topo-node-icon">${getDeviceSvg(n.deviceType)}</div>
        <div class="rn-topo-node-info">
          <div class="rn-topo-node-name" title="${escapeHtml(n.name)}">${escapeHtml(n.name || '未命名设备')}</div>
          <div class="rn-topo-node-sub ${isRoleSub ? 'is-role' : ''}" title="${escapeHtml(subtitle)}">${escapeHtml(subtitle)}</div>
        </div>
        ${statusCol ? `<span class="rn-topo-node-status" style="background:${statusCol}" title="${STATUS_OPTIONS.find((s) => s.value === n.status)?.label || ''}"></span>` : ''}
        <div class="rn-topo-port" data-port="top" data-node-id="${n.id}" title="拖拽连线"></div>
        <div class="rn-topo-port" data-port="right" data-node-id="${n.id}" title="拖拽连线"></div>
        <div class="rn-topo-port" data-port="bottom" data-node-id="${n.id}" title="拖拽连线"></div>
        <div class="rn-topo-port" data-port="left" data-node-id="${n.id}" title="拖拽连线"></div>
      `;
      nodesLayerEl.appendChild(el);
    }
  }

  function renderLinks() {
    const isDark = theme === 'dark';
    const svgNS = 'http://www.w3.org/2000/svg';
    linksGroupEl.innerHTML = '';
    labelsLayerEl.innerHTML = '';

    const defaultStroke = isDark ? '#7B9489' : '#7B8F86';
    const accentStroke = isDark ? '#6BB39B' : '#4B8B78';
    const rawBadges = [];

    for (const l of state.links) {
      const fromNode = getNodeById(l.from);
      const toNode = getNodeById(l.to);
      if (!fromNode || !toNode) continue;

      const { fp, tp } = resolveAutoPorts(fromNode, l.fromPort, toNode, l.toPort);
      const p1 = getPortPoint(fromNode, fp);
      const p2 = getPortPoint(toNode, tp);
      const geom = computeLinkGeometry(p1, fp, p2, tp, l.style);

      const isSelected = selection?.kind === 'link' && selection.id === l.id;
      const strokeColor = l.color
        ? adaptColor(l.color, isDark)
        : (isSelected ? accentStroke : defaultStroke);

      const g = document.createElementNS(svgNS, 'g');
      g.setAttribute('class', `rn-topo-link-group${isSelected ? ' is-selected' : ''}`);
      g.dataset.linkId = l.id;

      const glow = document.createElementNS(svgNS, 'path');
      glow.setAttribute('class', 'rn-topo-link-glow');
      glow.setAttribute('d', geom.d);
      glow.setAttribute('stroke', strokeColor);

      const hit = document.createElementNS(svgNS, 'path');
      hit.setAttribute('class', 'rn-topo-link-hit');
      hit.setAttribute('d', geom.d);
      hit.dataset.linkId = l.id;

      const path = document.createElementNS(svgNS, 'path');
      path.setAttribute('class', 'rn-topo-link-path');
      path.setAttribute('d', geom.d);
      path.setAttribute('stroke', strokeColor);
      if (l.dashed) {
        path.setAttribute('stroke-dasharray', '6 5');
      }

      const c1 = document.createElementNS(svgNS, 'circle');
      c1.setAttribute('cx', p1.x.toFixed(1));
      c1.setAttribute('cy', p1.y.toFixed(1));
      c1.setAttribute('r', '3.2');
      c1.setAttribute('fill', strokeColor);

      const c2 = document.createElementNS(svgNS, 'circle');
      c2.setAttribute('cx', p2.x.toFixed(1));
      c2.setAttribute('cy', p2.y.toFixed(1));
      c2.setAttribute('r', '3.2');
      c2.setAttribute('fill', strokeColor);

      g.appendChild(glow);
      g.appendChild(hit);
      g.appendChild(path);
      g.appendChild(c1);
      g.appendChild(c2);
      linksGroupEl.appendChild(g);

      const labelText = formatLinkLabel(l);
      if (labelText) {
        rawBadges.push({ id: l.id, text: labelText, mid: geom.mid, isSelected });
      }
    }

    const placedBadges = resolveBadgePlacements(rawBadges, state.nodes);
    for (const b of placedBadges) {
      const badge = document.createElement('div');
      badge.className = `rn-topo-link-badge${b.isSelected ? ' is-selected' : ''}`;
      badge.dataset.linkId = b.id;
      badge.style.left = `${b.x}px`;
      badge.style.top = `${b.y}px`;
      badge.textContent = b.text;
      badge.title = b.text;
      labelsLayerEl.appendChild(badge);
    }
  }

  function renderEmptyState() {
    emptyEl.style.display = state.nodes.length === 0 && state.groups.length === 0 ? 'block' : 'none';
  }

  function updateToolbarUI() {
    toolbarEl.querySelectorAll('[data-tool]').forEach((btn) => {
      btn.classList.toggle('is-active', btn.dataset.tool === tool);
    });
    stageEl.classList.toggle('is-connect-mode', tool === 'connect');

    const styleBtn = toolbarEl.querySelector('[data-action="toggle-style"]');
    if (styleBtn) {
      const selLink = selection?.kind === 'link' ? getLinkById(selection.id) : null;
      const activeStyle = selLink ? selLink.style : defaultLinkStyle;
      styleBtn.innerHTML = activeStyle === 'curved'
        ? `${UI_SVGS.curved}<span>曲线</span>`
        : `${UI_SVGS.ortho}<span>折线</span>`;
      styleBtn.classList.toggle('is-active', activeStyle === 'curved');
    }

    const snapBtn = toolbarEl.querySelector('[data-action="toggle-snap"]');
    if (snapBtn) snapBtn.classList.toggle('is-active', state.gridSnap);

    const undoBtn = toolbarEl.querySelector('[data-action="undo"]');
    if (undoBtn) undoBtn.disabled = undoStack.length === 0;

    const redoBtn = toolbarEl.querySelector('[data-action="redo"]');
    if (redoBtn) redoBtn.disabled = redoStack.length === 0;

    const delBtn = toolbarEl.querySelector('[data-action="delete"]');
    if (delBtn) delBtn.disabled = !selection;

    const scanBtn = toolbarEl.querySelector('[data-action="lan-scan"]');
    if (scanBtn) {
      scanBtn.classList.toggle('is-active', scanState.open || scanState.scanning);
      scanBtn.innerHTML = scanState.scanning
        ? `<span class="rn-topo-pulse-dot"></span><span>扫描中…</span>`
        : `${getRadarSvg()}<span>局域网扫描</span>`;
    }
  }

  function renderAll() {
    renderGroups();
    renderLinks();
    renderNodes();
    renderEmptyState();
    applyViewport();
    updateToolbarUI();
  }

  // Alignment Guides
  function clearGuides() {
    guidesGroupEl.innerHTML = '';
  }

  function computeSnapAndGuides(draggedNode, rawX, rawY) {
    let x = snapVal(rawX, state.gridSnap);
    let y = snapVal(rawY, state.gridSnap);
    const guides = [];
    const threshold = 7;

    const cx = x + NODE_W / 2;
    const cy = y + NODE_H / 2;
    let bestDx = threshold + 1;
    let bestDy = threshold + 1;
    let snapTargetX = null;
    let snapTargetY = null;

    for (const other of state.nodes) {
      if (other.id === draggedNode.id) continue;
      const ocx = other.x + NODE_W / 2;
      const ocy = other.y + NODE_H / 2;

      const dcx = Math.abs(cx - ocx);
      if (dcx <= threshold && dcx < bestDx) {
        bestDx = dcx;
        snapTargetX = { target: ocx, other };
      }
      const dcy = Math.abs(cy - ocy);
      if (dcy <= threshold && dcy < bestDy) {
        bestDy = dcy;
        snapTargetY = { target: ocy, other };
      }
    }

    if (snapTargetX) {
      x = snapTargetX.target - NODE_W / 2;
      const minY = Math.min(y, snapTargetX.other.y) - 24;
      const maxY = Math.max(y + NODE_H, snapTargetX.other.y + NODE_H) + 24;
      guides.push({ x1: snapTargetX.target, y1: minY, x2: snapTargetX.target, y2: maxY });
    }
    if (snapTargetY) {
      y = snapTargetY.target - NODE_H / 2;
      const minX = Math.min(x, snapTargetY.other.x) - 24;
      const maxX = Math.max(x + NODE_W, snapTargetY.other.x + NODE_W) + 24;
      guides.push({ x1: minX, y1: snapTargetY.target, x2: maxX, y2: snapTargetY.target });
    }

    const svgNS = 'http://www.w3.org/2000/svg';
    guidesGroupEl.innerHTML = '';
    for (const gd of guides) {
      const line = document.createElementNS(svgNS, 'line');
      line.setAttribute('class', 'rn-topo-guide-line');
      line.setAttribute('x1', gd.x1);
      line.setAttribute('y1', gd.y1);
      line.setAttribute('x2', gd.x2);
      line.setAttribute('y2', gd.y2);
      guidesGroupEl.appendChild(line);
    }

    return { x, y };
  }

  // Right Slide-Out Property Inspector
  function setSelection(nextSel, focusFirstInput = false) {
    selection = nextSel;
    if (!nextSel) pendingConnectFrom = null;
    renderGroups();
    renderLinks();
    renderNodes();
    updateToolbarUI();
    renderInspector(focusFirstInput);
  }

  function renderInspector(focusFirstInput = false) {
    if (!selection) {
      inspectorEl.classList.remove('is-open');
      return;
    }

    const isDark = theme === 'dark';

    if (selection.kind === 'node') {
      const node = getNodeById(selection.id);
      if (!node) {
        selection = null;
        inspectorEl.classList.remove('is-open');
        return;
      }

      const typeOptionsHtml = DEVICE_TYPES.map(
        (d) => `<option value="${d.type}" ${d.type === node.deviceType ? 'selected' : ''}>${escapeHtml(d.label)}</option>`
      ).join('');

