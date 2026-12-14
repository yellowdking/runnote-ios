  return /^(rgba|hsla)\s*\(/i.test(String(colorStr || '').trim());
}

function drawShape(ctx2d, shape, theme, ghostAlpha = 1) {
  const color = resolveColor(shape.color, theme);
  ctx2d.save();
  ctx2d.globalAlpha = ghostAlpha;
  ctx2d.strokeStyle = color;
  ctx2d.fillStyle = color;
  ctx2d.lineWidth = shape.width || 3;
  ctx2d.lineCap = 'round';
  ctx2d.lineJoin = 'round';

  if (shape.kind === 'rect') {
    const x = Math.min(shape.x, shape.x + shape.w);
    const y = Math.min(shape.y, shape.y + shape.h);
    const w = Math.abs(shape.w);
    const h = Math.abs(shape.h);
    const r = shape.radius ?? 14;
    drawRoundedRectPath(ctx2d, x, y, w, h, r);
    if (shape.fill) {
      ctx2d.save();
      ctx2d.globalAlpha = hasExplicitAlpha(shape.fill) ? ghostAlpha : 0.12 * ghostAlpha;
      ctx2d.fillStyle = resolveColor(shape.fill, theme);
      ctx2d.fill();
      ctx2d.restore();
    }
    ctx2d.stroke();
  } else if (shape.kind === 'ellipse') {
    const x = Math.min(shape.x, shape.x + shape.w);
    const y = Math.min(shape.y, shape.y + shape.h);
    const w = Math.abs(shape.w);
    const h = Math.abs(shape.h);
    ctx2d.beginPath();
    ctx2d.ellipse(x + w / 2, y + h / 2, Math.max(0.5, w / 2), Math.max(0.5, h / 2), 0, 0, Math.PI * 2);
    if (shape.fill) {
      ctx2d.save();
      ctx2d.globalAlpha = hasExplicitAlpha(shape.fill) ? ghostAlpha : 0.12 * ghostAlpha;
      ctx2d.fillStyle = resolveColor(shape.fill, theme);
      ctx2d.fill();
      ctx2d.restore();
    }
    ctx2d.stroke();
  } else if (shape.kind === 'line' || shape.kind === 'arrow') {
    ctx2d.beginPath();
    ctx2d.moveTo(shape.x1, shape.y1);
    ctx2d.lineTo(shape.x2, shape.y2);
    ctx2d.stroke();

    if (shape.kind === 'arrow') {
      const angle = Math.atan2(shape.y2 - shape.y1, shape.x2 - shape.x1);
      const len = Math.hypot(shape.x2 - shape.x1, shape.y2 - shape.y1);
      const headLen = Math.min(Math.max(11, (shape.width || 3) * 3.4), Math.max(8, len * 0.45));
      const spread = Math.PI / 6.2;
      ctx2d.beginPath();
      ctx2d.moveTo(shape.x2 - headLen * Math.cos(angle - spread), shape.y2 - headLen * Math.sin(angle - spread));
      ctx2d.lineTo(shape.x2, shape.y2);
      ctx2d.lineTo(shape.x2 - headLen * Math.cos(angle + spread), shape.y2 - headLen * Math.sin(angle + spread));
      ctx2d.stroke();
    }
  } else if (shape.kind === 'text') {
    const fontSize = shape.fontSize || 16;
    const lineHeight = fontSize * 1.45;
    ctx2d.font = `500 ${fontSize}px ${CANVAS_FONT_SANS}`;
    ctx2d.textBaseline = 'top';
    ctx2d.fillStyle = color;
    const lines = wrapTextLines(ctx2d, shape.text || '', Math.max(60, shape.w || 240));
    for (let i = 0; i < lines.length; i++) {
      ctx2d.fillText(lines[i], shape.x + 6, shape.y + 4 + i * lineHeight);
    }
  }

  ctx2d.restore();
}

function drawBackgroundPattern(ctx2d, width, height, viewport, mode, theme) {
  const tc = getThemeColors(theme);
  ctx2d.fillStyle = tc.paper;
  ctx2d.fillRect(0, 0, width, height);
  if (mode === 'blank') return;

  const zoom = viewport.zoom;
  let step = GRID_STEP;
  if (zoom < 0.45) step = GRID_STEP * 2;
  const screenStep = step * zoom;
  if (screenStep < 8) return;

  const startWorldX = Math.floor(-viewport.x / zoom / step) * step;
  const endWorldX = Math.ceil((width - viewport.x) / zoom / step) * step;
  const startWorldY = Math.floor(-viewport.y / zoom / step) * step;
  const endWorldY = Math.ceil((height - viewport.y) / zoom / step) * step;

  ctx2d.save();
  if (mode === 'dot') {
    ctx2d.fillStyle = tc.dot;
    const r = clamp(1.15 * Math.sqrt(zoom), 0.9, 2.0);
    for (let wx = startWorldX; wx <= endWorldX; wx += step) {
      const sx = wx * zoom + viewport.x;
      for (let wy = startWorldY; wy <= endWorldY; wy += step) {
        const sy = wy * zoom + viewport.y;
        ctx2d.beginPath();
        ctx2d.arc(sx, sy, r, 0, Math.PI * 2);
        ctx2d.fill();
      }
    }
  } else if (mode === 'grid') {
    const majorStep = step * 4;
    ctx2d.lineWidth = 1;
    for (let wx = startWorldX; wx <= endWorldX; wx += step) {
      const sx = Math.round(wx * zoom + viewport.x) + 0.5;
      const isMajor = Math.abs(wx % majorStep) < 0.001;
      ctx2d.strokeStyle = isMajor ? tc.gridMajor : tc.gridMinor;
      ctx2d.beginPath();
      ctx2d.moveTo(sx, 0);
      ctx2d.lineTo(sx, height);
      ctx2d.stroke();
    }
    for (let wy = startWorldY; wy <= endWorldY; wy += step) {
      const sy = Math.round(wy * zoom + viewport.y) + 0.5;
      const isMajor = Math.abs(wy % majorStep) < 0.001;
      ctx2d.strokeStyle = isMajor ? tc.gridMajor : tc.gridMinor;
      ctx2d.beginPath();
      ctx2d.moveTo(0, sy);
      ctx2d.lineTo(width, sy);
      ctx2d.stroke();
    }
  }
  ctx2d.restore();
}

function escapeXml(str) {
  return String(str ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&#39;');
}

/* ---------- Main Editor Factory ---------- */

export function createEditor(container, note, ctx = {}) {
  injectStyles();

  let theme = ctx.theme === 'dark' ? 'dark' : 'light';
  const state = normalizeContent(note?.content);

  // Tool & interaction state
  let activeTool = 'pen'; // 'select' | 'pen' | 'highlighter' | 'eraser' | 'shape' | 'text'
  let activeShapeKind = 'rect'; // 'rect' | 'ellipse' | 'line' | 'arrow'
  let activeColor = 'ink';
  let activeWidth = 4;
  let openPopover = null; // null | 'style' | 'shape' | 'clear'

  let selectedIds = new Set();
  let hoveredEraseIds = new Set();
  let activeDraftStroke = null;
  let activeDraftShape = null;
  let marqueeRect = null; // { x1, y1, x2, y2 } in world coords

  let isSpaceDown = false;
  let isPanning = false;
  let panStart = null; // { sx, sy, vx, vy }
  let dragMode = null; // 'draw' | 'shape' | 'erase' | 'marquee' | 'move' | 'resize'
  let dragStartWorld = null;
  let lastWorldPt = null;
  let lastStrokeTime = 0;
  let smoothPressure = 1;
  let moveSnapshots = null; // Map of id -> original geometry
  let moveStartScreen = null; // { sx, sy }
  let moveActivated = false;
  let moveWasAlreadySelected = false;
  let activePointerId = null;
  let activePointerType = 'mouse';
  let resizeInfo = null; // { shapeId, handle, orig, moved }
  let activeTextEditor = null; // { el, shape, isNew, prevText, blurTimer }
  let selectionColorStripOpen = false;
  let destroyed = false;

  // Undo / Redo history
  const history = [];
  let historyIndex = -1;

  function snapshotPayload() {
    return {
      background: state.background,
      strokes: deepClone(state.strokes),
      shapes: deepClone(state.shapes),
    };
  }

  function pushHistory(emitChange = true) {
    if (historyIndex < history.length - 1) {
      history.splice(historyIndex + 1);
    }
    history.push(snapshotPayload());
    if (history.length > MAX_HISTORY) {
      history.shift();
    }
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
    state.background = snap.background;
    state.strokes = snap.strokes;
    state.shapes = snap.shapes;
    selectedIds.clear();
    updateToolbarUI();
    scheduleRender();
    if (typeof ctx.onChange === 'function') {
      ctx.onChange(getContent());
    }
  }

  // Build DOM
  container.innerHTML = '';
  const root = document.createElement('div');
  root.className = 'rn-sketch-root';
  root.dataset.theme = theme;
  root.dataset.tool = activeTool;

  const canvas = document.createElement('canvas');
  canvas.className = 'rn-sketch-canvas';
  root.appendChild(canvas);

  const eraserCursor = document.createElement('div');
  eraserCursor.className = 'rn-sketch-eraser-cursor';
  root.appendChild(eraserCursor);

  // Bottom-center floating toolbar
  const toolbar = document.createElement('div');
  toolbar.className = 'rn-sketch-pill rn-sketch-toolbar';
  root.appendChild(toolbar);

  // Popovers (Style, Shape, Clear Confirm)
  const stylePopover = document.createElement('div');
  stylePopover.className = 'rn-sketch-popover';
  root.appendChild(stylePopover);

  const shapePopover = document.createElement('div');
  shapePopover.className = 'rn-sketch-popover';
  root.appendChild(shapePopover);

  const clearPopover = document.createElement('div');
  clearPopover.className = 'rn-sketch-popover';
  clearPopover.innerHTML = `
    <div class="rn-sketch-popover-row">
      <span class="rn-sketch-confirm-text">清空画布？</span>
      <button type="button" class="rn-sketch-confirm-btn rn-sketch-confirm-cancel" data-act="cancel-clear">取消</button>
      <button type="button" class="rn-sketch-confirm-btn rn-sketch-confirm-ok" data-act="confirm-clear">清空</button>
    </div>
  `;
  root.appendChild(clearPopover);

  const ocrPopover = document.createElement('div');
  ocrPopover.className = 'rn-sketch-popover';
  ocrPopover.style.width = '340px';
  ocrPopover.style.maxWidth = 'calc(100% - 32px)';
  ocrPopover.innerHTML = `
    <div style="display:flex;align-items:center;justify-content:space-between;gap:8px;width:100%;">
      <span style="font-size:13px;font-weight:600;" data-ocr-title>识字结果</span>
      <div style="display:flex;align-items:center;gap:6px;">
        <div class="ocr-fmt-tabs">
          <button type="button" class="ocr-fmt-btn active" data-ocr-fmt="text">文本</button>
          <button type="button" class="ocr-fmt-btn" data-ocr-fmt="markdown">表格</button>
        </div>
        <button type="button" class="rn-sketch-confirm-btn rn-sketch-confirm-cancel" style="padding:2px 8px;" data-ocr-act="close">×</button>
      </div>
    </div>
    <textarea data-ocr-text style="width:100%;min-height:96px;max-height:200px;padding:8px 10px;border-radius:12px;border:1px solid var(--border-soft,rgba(45,58,52,0.12));background:var(--bg-surface,#FCFBF8);color:var(--text-primary,#232B27);font-family:inherit;font-size:13px;line-height:1.6;resize:vertical;outline:none;box-sizing:border-box;user-select:text;-webkit-user-select:text;"></textarea>
    <div style="display:flex;align-items:center;justify-content:flex-end;gap:6px;width:100%;">
      <button type="button" class="rn-sketch-confirm-btn rn-sketch-confirm-cancel" data-ocr-act="copy">复制</button>
      <button type="button" class="rn-sketch-confirm-btn" style="background:var(--accent,#4B8B78);color:#fff;" data-ocr-act="new-note">新建图文</button>
    </div>
  `;
  root.appendChild(ocrPopover);

  // Bottom-right viewport pill
  const vpPill = document.createElement('div');
  vpPill.className = 'rn-sketch-pill rn-sketch-viewport-pill';
  root.appendChild(vpPill);

  // Contextual Floating Selection Action Pill (touch & desktop)
  const selPill = document.createElement('div');
  selPill.className = 'rn-sketch-selection-pill';
  selPill.innerHTML = `
    <div class="rn-sketch-sel-colors" data-sel-colors></div>
    <div class="rn-sketch-sel-bar">
      <button type="button" class="rn-sketch-sel-btn" data-sel-act="edit" title="编辑">${ICONS.pen}</button>
      <button type="button" class="rn-sketch-sel-btn" data-sel-act="color" title="颜色"><span class="rn-sketch-sel-color-dot" data-sel-color-dot></span></button>
      <button type="button" class="rn-sketch-sel-btn" data-sel-act="fill" title="填充">${ICONS.fill}</button>
      <button type="button" class="rn-sketch-sel-btn" data-sel-act="duplicate" title="复制">${ICONS.copy}</button>
      <button type="button" class="rn-sketch-sel-btn" data-sel-act="front" title="置顶">${ICONS.bringFront}</button>
      <button type="button" class="rn-sketch-sel-btn is-danger" data-sel-act="delete" title="删除">${ICONS.trash}</button>
    </div>
  `;
  selPill.addEventListener('pointerdown', (ev) => ev.stopPropagation());
  selPill.addEventListener('mousedown', (ev) => ev.stopPropagation());
  root.appendChild(selPill);

  const selColorsRow = selPill.querySelector('[data-sel-colors]');
  const selEditBtn = selPill.querySelector('[data-sel-act="edit"]');
  const selColorBtn = selPill.querySelector('[data-sel-act="color"]');
  const selColorDot = selPill.querySelector('[data-sel-color-dot]');
  const selFillBtn = selPill.querySelector('[data-sel-act="fill"]');
  const selDupBtn = selPill.querySelector('[data-sel-act="duplicate"]');
  const selFrontBtn = selPill.querySelector('[data-sel-act="front"]');
  const selDeleteBtn = selPill.querySelector('[data-sel-act="delete"]');

  for (const item of MORANDI_PALETTE) {
    const dot = document.createElement('button');
    dot.type = 'button';
    dot.className = 'rn-sketch-color-chip';
    dot.title = item.name;
    dot.dataset.colorId = item.id;
    dot.addEventListener('click', (ev) => {
      ev.stopPropagation();
      activeColor = item.id;
      applyColorToSelection(item.id);
      selectionColorStripOpen = false;
      updateToolbarUI();
    });
    selColorsRow.appendChild(dot);
  }

  container.appendChild(root);

  const ctx2d = canvas.getContext('2d');
  let viewWidth = 800;
  let viewHeight = 600;
  let dpr = window.devicePixelRatio || 1;
  let rafId = 0;

  /* ---------- Build Toolbar & Popovers ---------- */

  const toolButtons = {};
  function makeToolBtn(key, iconSvg, title, extraClass = '') {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = `rn-sketch-btn ${extraClass}`.trim();
    btn.dataset.action = key;
    btn.title = title;
    btn.innerHTML = iconSvg;
    toolButtons[key] = btn;
    return btn;
  }

  const sep = () => {
    const el = document.createElement('span');
    el.className = 'rn-sketch-sep';
    return el;
  };

  toolbar.appendChild(makeToolBtn('select', ICONS.select, '选择 / 移动 (V)'));
  toolbar.appendChild(makeToolBtn('pen', ICONS.pen, '钢笔 (P)'));
  toolbar.appendChild(makeToolBtn('highlighter', ICONS.highlighter, '荧光笔 (H)'));
  toolbar.appendChild(makeToolBtn('eraser', ICONS.eraser, '整笔橡皮擦 (E)'));
  toolbar.appendChild(makeToolBtn('shape', ICONS.rect, '圆角图形 / 箭头 (S)'));
  toolbar.appendChild(makeToolBtn('text', ICONS.text, '文字框 (T)'));
  toolbar.appendChild(sep());

  const swatchTrigger = document.createElement('button');
  swatchTrigger.type = 'button';
  swatchTrigger.className = 'rn-sketch-swatch-trigger';
  swatchTrigger.title = '配色与粗细';
  const swatchDot = document.createElement('span');
  swatchDot.className = 'rn-sketch-swatch-dot';
  swatchTrigger.appendChild(swatchDot);
  toolbar.appendChild(swatchTrigger);

  toolbar.appendChild(sep());
  toolbar.appendChild(makeToolBtn('ocr', ICONS.scan, '识字'));
  toolbar.appendChild(makeToolBtn('undo', ICONS.undo, IS_MAC ? '撤销 (⌘Z)' : '撤销 (Ctrl+Z)'));
  toolbar.appendChild(makeToolBtn('redo', ICONS.redo, IS_MAC ? '重做 (⇧⌘Z)' : '重做 (Ctrl+Y)'));
  toolbar.appendChild(makeToolBtn('clear', ICONS.trash, '清空画布', 'is-danger'));

  // Style popover contents
  const colorRow = document.createElement('div');
  colorRow.className = 'rn-sketch-popover-row';
  const colorChips = [];
  for (const item of MORANDI_PALETTE) {
    const chip = document.createElement('button');
    chip.type = 'button';
    chip.className = 'rn-sketch-color-chip';
    chip.title = item.name;
    chip.dataset.colorId = item.id;
    chip.addEventListener('click', (e) => {
      e.stopPropagation();
      activeColor = item.id;
      applyColorToSelection(item.id);
      updateToolbarUI();
    });
    colorRow.appendChild(chip);
    colorChips.push(chip);
  }
  stylePopover.appendChild(colorRow);

  const widthRow = document.createElement('div');
  widthRow.className = 'rn-sketch-popover-row';
  const widthBtns = [];
  for (const w of STROKE_WIDTHS) {
    const btn = document.createElement('button');
    btn.type = 'button';
    btn.className = 'rn-sketch-width-btn';
    btn.title = w.label;
    btn.dataset.width = String(w.value);
    const dot = document.createElement('span');
    dot.className = 'rn-sketch-width-dot';
    const dSize = clamp(w.value + 3, 5, 14);
    dot.style.width = `${dSize}px`;
    dot.style.height = `${dSize}px`;
    btn.appendChild(dot);
    btn.addEventListener('click', (e) => {
      e.stopPropagation();
      activeWidth = w.value;
      applyWidthToSelection(w.value);
      updateToolbarUI();
    });
    widthRow.appendChild(btn);
    widthBtns.push(btn);
  }
  stylePopover.appendChild(widthRow);

  // Shape popover contents
  const shapeRow = document.createElement('div');
  shapeRow.className = 'rn-sketch-popover-row';
  const shapeChips = [];
  for (const sk of SHAPE_KINDS) {
    const chip = document.createElement('button');
    chip.type = 'button';
    chip.className = 'rn-sketch-shape-chip';
    chip.dataset.kind = sk.id;
    chip.innerHTML = `${ICONS[sk.id]}<span>${sk.label}</span>`;
    chip.addEventListener('click', (e) => {
      e.stopPropagation();
      activeShapeKind = sk.id;
      setTool('shape');
      setPopover(null);
    });
    shapeRow.appendChild(chip);
    shapeChips.push(chip);
  }
  shapePopover.appendChild(shapeRow);

  // Viewport pill contents
  const zoomOutBtn = makeToolBtn('zoomOut', ICONS.minus, '缩小');
  const zoomLabelBtn = document.createElement('button');
  zoomLabelBtn.type = 'button';
  zoomLabelBtn.className = 'rn-sketch-zoom-label';
  zoomLabelBtn.title = '重置为 100%';
  zoomLabelBtn.textContent = '100%';
  const zoomInBtn = makeToolBtn('zoomIn', ICONS.plus, '放大');
  const fitBtn = makeToolBtn('fit', ICONS.fit, '居中适配内容');
  const bgBtn = makeToolBtn('bg', ICONS.dot, '切换纸面：点阵 / 网格 / 空白');

  vpPill.appendChild(zoomOutBtn);
  vpPill.appendChild(zoomLabelBtn);
  vpPill.appendChild(zoomInBtn);
  vpPill.appendChild(sep());
  vpPill.appendChild(fitBtn);
  vpPill.appendChild(bgBtn);

  function setPopover(name) {
    openPopover = openPopover === name ? null : name;
    stylePopover.classList.toggle('is-open', openPopover === 'style');
    shapePopover.classList.toggle('is-open', openPopover === 'shape');
    clearPopover.classList.toggle('is-open', openPopover === 'clear');
    ocrPopover.classList.toggle('is-open', openPopover === 'ocr');
  }

  function setTool(tool) {
    commitTextEditor();
    activeTool = tool;
    root.dataset.tool = tool;
    if (tool !== 'select') {
      selectedIds.clear();
      selectionColorStripOpen = false;
    }
    if (tool !== 'eraser') {
      eraserCursor.style.display = 'none';
    }
    canvas.style.cursor = '';
    updateToolbarUI();
    scheduleRender();
  }

  function applyColorToSelection(colorId) {
    if (selectedIds.size === 0) return;
    let changed = false;
    for (const s of state.strokes) {
      if (selectedIds.has(s.id)) {
        s.color = colorId;
        changed = true;
      }
    }
    for (const sh of state.shapes) {
      if (selectedIds.has(sh.id)) {
        sh.color = colorId;
        if (sh.fill) sh.fill = colorId;
        changed = true;
      }
    }
    if (changed) {
      pushHistory(true);
      scheduleRender();
    }
  }

  function applyWidthToSelection(widthVal) {
    if (selectedIds.size === 0) return;
    let changed = false;
    for (const s of state.strokes) {
      if (selectedIds.has(s.id)) {
        s.width = s.tool === 'highlighter' ? Math.max(14, Math.round(widthVal * 3.2)) : widthVal;
        changed = true;
      }
    }
    for (const sh of state.shapes) {
      if (selectedIds.has(sh.id)) {
        sh.width = widthVal;
        if (sh.kind === 'text') {
          sh.fontSize = widthVal <= 2 ? 14 : widthVal <= 4 ? 17 : widthVal <= 7 ? 21 : 26;
          const m = measureTextBoxBounds(sh);
          sh.w = m.w;
          sh.h = m.h;
        }
        changed = true;
      }
    }
    if (changed) {
      pushHistory(true);
      scheduleRender();
    }
  }

  function duplicateSelection() {
    if (selectedIds.size === 0) return;
    const nextIds = new Set();
    const newStrokes = [];
    const newShapes = [];
    for (const s of state.strokes) {
      if (!selectedIds.has(s.id)) continue;
      const copy = deepClone(s);
      copy.id = uid('st');
      copy.points = copy.points.map((pt) => [round1(pt[0] + 16), round1(pt[1] + 16), ...pt.slice(2)]);
      newStrokes.push(copy);
      nextIds.add(copy.id);
    }
    for (const sh of state.shapes) {
      if (!selectedIds.has(sh.id)) continue;
      const copy = deepClone(sh);
      copy.id = uid('sh');
      if (copy.kind === 'line' || copy.kind === 'arrow') {
        copy.x1 = round1(copy.x1 + 16);
        copy.y1 = round1(copy.y1 + 16);
        copy.x2 = round1(copy.x2 + 16);
        copy.y2 = round1(copy.y2 + 16);
      } else {
        copy.x = round1(copy.x + 16);
        copy.y = round1(copy.y + 16);
      }
      newShapes.push(copy);
      nextIds.add(copy.id);
