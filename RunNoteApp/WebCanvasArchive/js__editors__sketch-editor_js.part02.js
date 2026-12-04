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
  let resizeInfo = null; // { shapeId, handle, orig }
  let activeTextEditor = null; // { el, shape, isNew, prevText, blurTimer }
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
    }
    if (tool !== 'eraser') {
      eraserCursor.style.display = 'none';
    }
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
        changed = true;
      }
    }
    if (changed) {
      pushHistory(true);
      scheduleRender();
    }
  }

  function updateToolbarUI() {
    for (const k of ['select', 'pen', 'highlighter', 'eraser', 'shape', 'text']) {
      toolButtons[k]?.classList.toggle('is-active', activeTool === k);
    }
    toolButtons.shape.innerHTML = ICONS[activeShapeKind] || ICONS.shape;
    toolButtons.undo.disabled = historyIndex <= 0;
    toolButtons.redo.disabled = historyIndex >= history.length - 1;
    toolButtons.clear.disabled = state.strokes.length === 0 && state.shapes.length === 0;

    swatchDot.style.background = resolveColor(activeColor, theme);
    for (const chip of colorChips) {
      const id = chip.dataset.colorId;
      chip.style.background = resolveColor(id, theme);
      chip.classList.toggle('is-active', id === activeColor);
    }
    for (const btn of widthBtns) {
      btn.classList.toggle('is-active', Number(btn.dataset.width) === activeWidth);
    }
    for (const chip of shapeChips) {
      chip.classList.toggle('is-active', chip.dataset.kind === activeShapeKind);
    }

    zoomLabelBtn.textContent = `${Math.round(state.viewport.zoom * 100)}%`;
    const bgInfo = BG_MODES.find((b) => b.id === state.background) || BG_MODES[0];
    bgBtn.innerHTML = ICONS[bgInfo.id] || ICONS.dot;
    bgBtn.title = `纸面：${bgInfo.label}（点击切换）`;
  }

  // Toolbar event handlers
  toolButtons.select.addEventListener('click', () => { setTool('select'); setPopover(null); });
  toolButtons.pen.addEventListener('click', () => { setTool('pen'); setPopover(null); });
  toolButtons.highlighter.addEventListener('click', () => { setTool('highlighter'); setPopover(null); });
  toolButtons.eraser.addEventListener('click', () => { setTool('eraser'); setPopover(null); });
  toolButtons.text.addEventListener('click', () => { setTool('text'); setPopover(null); });
  toolButtons.shape.addEventListener('click', (e) => {
    e.stopPropagation();
    if (activeTool !== 'shape') {
      setTool('shape');
      openPopover = null;
      setPopover('shape');
    } else {
      setPopover('shape');
    }
  });
  swatchTrigger.addEventListener('click', (e) => {
    e.stopPropagation();
    setPopover('style');
  });
  toolButtons.undo.addEventListener('click', () => { setPopover(null); undo(); });
  toolButtons.redo.addEventListener('click', () => { setPopover(null); redo(); });

  let sketchOcrPng = '';
  let sketchOcrFmt = 'text';
  let sketchOcrCache = {};
  let sketchOcrBusy = false;

  const syncSketchOcrTabs = () => {
    ocrPopover.querySelectorAll('[data-ocr-fmt]').forEach((b) => {
      b.classList.toggle('active', b.dataset.ocrFmt === sketchOcrFmt);
      b.disabled = sketchOcrBusy;
    });
  };

  const runSketchOcrFmt = async (fmt) => {
    sketchOcrFmt = fmt === 'markdown' ? 'markdown' : 'text';
    const titleEl = ocrPopover.querySelector('[data-ocr-title]');
    const textEl = ocrPopover.querySelector('[data-ocr-text]');
    syncSketchOcrTabs();
    if (Object.prototype.hasOwnProperty.call(sketchOcrCache, sketchOcrFmt)) {
      titleEl.textContent = '识字结果';
      textEl.value = sketchOcrCache[sketchOcrFmt];
      return;
    }
    sketchOcrBusy = true;
    toolButtons.ocr.disabled = true;
    syncSketchOcrTabs();
    titleEl.textContent = '识别中…';
    textEl.value = '';
    try {
      if (!sketchOcrPng) {
        sketchOcrPng = await renderToPng(3840, false, true);
      }
      if (destroyed) return;
      const res = await ctx.api.ocr_recognize_data_url(sketchOcrPng, note.id, sketchOcrFmt === 'text', sketchOcrFmt);
      if (destroyed) return;
      if (!res?.ok) {
        titleEl.textContent = '识别失败';
        textEl.value = res?.error || '识别失败';
        ctx.onNotify?.(res?.error || '识别失败', 'error');
      } else {
        const txt = res.text || '';
        sketchOcrCache[sketchOcrFmt] = txt;
        if (sketchOcrFmt === 'markdown' && res.format === 'text' && !Object.prototype.hasOwnProperty.call(sketchOcrCache, 'text')) {
          sketchOcrCache.text = txt;
        }
        titleEl.textContent = '识字结果';
        textEl.value = txt;
        if (!txt) ctx.onNotify?.('未识别到文字', 'warn');
      }
    } catch {
      titleEl.textContent = '识别失败';
      ctx.onNotify?.('识别失败', 'error');
    } finally {
      sketchOcrBusy = false;
      toolButtons.ocr.disabled = false;
      syncSketchOcrTabs();
    }
  };

  toolButtons.ocr.addEventListener('click', async (e) => {
    e.stopPropagation();
    if (!ctx.api?.ocr_recognize_data_url) {
      ctx.onNotify?.('未配置识别服务', 'warn');
      return;
    }
    if (state.strokes.length === 0 && state.shapes.length === 0) {
      ctx.onNotify?.('画布为空', 'warn');
      return;
    }
    sketchOcrPng = '';
    sketchOcrCache = {};
    openPopover = null;
    setPopover('ocr');
    await runSketchOcrFmt('text');
  });
  ocrPopover.addEventListener('click', async (e) => {
    e.stopPropagation();
    const fmtBtn = e.target.closest?.('[data-ocr-fmt]');
    if (fmtBtn) {
      const nextFmt = fmtBtn.dataset.ocrFmt;
      if (!sketchOcrBusy && nextFmt && nextFmt !== sketchOcrFmt) {
        const textEl = ocrPopover.querySelector('[data-ocr-text]');
        if (Object.prototype.hasOwnProperty.call(sketchOcrCache, sketchOcrFmt) && textEl) {
          sketchOcrCache[sketchOcrFmt] = textEl.value;
        }
        await runSketchOcrFmt(nextFmt);
      }
      return;
    }
    const act = e.target?.dataset?.ocrAct;
    if (!act) return;
    const textVal = (ocrPopover.querySelector('[data-ocr-text]')?.value || '').trim();
    if (act === 'close') {
      setPopover(null);
    } else if (act === 'copy') {
      if (!textVal) return;
      try {
        await navigator.clipboard.writeText(textVal);
        ctx.onNotify?.('已复制', 'info');
      } catch {
        ctx.onNotify?.('复制失败', 'warn');
      }
    } else if (act === 'new-note') {
      if (!textVal) return;
      setPopover(null);
      ctx.onCreateTextFromOcr?.(`${note.title || '手写'} · 识字`, textVal, sketchOcrFmt);
    }
  });
  toolButtons.clear.addEventListener('click', (e) => {
    e.stopPropagation();
    if (state.strokes.length === 0 && state.shapes.length === 0) return;
    setPopover('clear');
  });
  clearPopover.addEventListener('click', (e) => {
    const act = e.target?.dataset?.act;
    if (act === 'cancel-clear') {
      setPopover(null);
    } else if (act === 'confirm-clear') {
      state.strokes = [];
      state.shapes = [];
      selectedIds.clear();
      setPopover(null);
      pushHistory(true);
      scheduleRender();
      ctx.onNotify?.('已清空画布', 'info');
    }
  });

  zoomOutBtn.addEventListener('click', () => zoomBy(1 / 1.2));
  zoomInBtn.addEventListener('click', () => zoomBy(1.2));
  zoomLabelBtn.addEventListener('click', () => {
    state.viewport.zoom = 1;
    state.viewport.x = 0;
    state.viewport.y = 0;
    updateToolbarUI();
    scheduleRender();
  });
  fitBtn.addEventListener('click', () => fitToContent());
  bgBtn.addEventListener('click', () => {
    const idx = BG_MODES.findIndex((b) => b.id === state.background);
    state.background = BG_MODES[(idx + 1) % BG_MODES.length].id;
    pushHistory(true);
    scheduleRender();
  });

  /* ---------- Coordinate & Viewport Helpers ---------- */

  function screenToWorld(sx, sy) {
    return {
      x: (sx - state.viewport.x) / state.viewport.zoom,
      y: (sy - state.viewport.y) / state.viewport.zoom,
    };
  }

  function worldToScreen(wx, wy) {
    return {
      x: wx * state.viewport.zoom + state.viewport.x,
      y: wy * state.viewport.zoom + state.viewport.y,
    };
  }

  function getPointerLocal(e) {
    const rect = canvas.getBoundingClientRect();
    return { sx: e.clientX - rect.left, sy: e.clientY - rect.top };
  }

  function zoomAround(newZoom, sx, sy) {
    const clamped = clamp(newZoom, MIN_ZOOM, MAX_ZOOM);
    const ratio = clamped / state.viewport.zoom;
    state.viewport.x = sx - (sx - state.viewport.x) * ratio;
    state.viewport.y = sy - (sy - state.viewport.y) * ratio;
    state.viewport.zoom = round2(clamped);
