    }
    if (nextIds.size === 0) return;
    state.strokes.push(...newStrokes);
    state.shapes.push(...newShapes);
    selectedIds = nextIds;
    selectionColorStripOpen = false;
    pushHistory(true);
    scheduleRender();
  }

  function bringSelectionToFront() {
    if (selectedIds.size === 0) return;
    const keptStrokes = state.strokes.filter((s) => !selectedIds.has(s.id));
    const frontStrokes = state.strokes.filter((s) => selectedIds.has(s.id));
    const keptShapes = state.shapes.filter((sh) => !selectedIds.has(sh.id));
    const frontShapes = state.shapes.filter((sh) => selectedIds.has(sh.id));
    const changed =
      keptStrokes.length + frontStrokes.length === state.strokes.length &&
      (frontStrokes.some((s, i) => state.strokes[keptStrokes.length + i]?.id !== s.id) ||
        frontShapes.some((sh, i) => state.shapes[keptShapes.length + i]?.id !== sh.id));
    if (!changed) return;
    state.strokes = [...keptStrokes, ...frontStrokes];
    state.shapes = [...keptShapes, ...frontShapes];
    pushHistory(true);
    scheduleRender();
  }

  function deleteSelection() {
    if (selectedIds.size === 0) return;
    state.strokes = state.strokes.filter((s) => !selectedIds.has(s.id));
    state.shapes = state.shapes.filter((sh) => !selectedIds.has(sh.id));
    selectedIds.clear();
    selectionColorStripOpen = false;
    pushHistory(true);
    scheduleRender();
  }

  function toggleSelectionFill() {
    const single = getSingleSelectedShape();
    if (!single || (single.kind !== 'rect' && single.kind !== 'ellipse')) return;
    single.fill = single.fill ? null : single.color || activeColor;
    pushHistory(true);
    scheduleRender();
  }

  function updateSelectionPillUI() {
    const selBox = !dragMode && !activeTextEditor ? getSelectionBBox() : null;
    if (!selBox || selectedIds.size === 0 || activeTool !== 'select') {
      selPill.classList.remove('is-open');
      selColorsRow.classList.remove('is-open');
      return;
    }
    const single = getSingleSelectedShape();
    const isText = single?.kind === 'text';
    const isBoxShape = single?.kind === 'rect' || single?.kind === 'ellipse';
    selEditBtn.style.display = isText ? 'inline-flex' : 'none';
    selFillBtn.style.display = isBoxShape ? 'inline-flex' : 'none';
    selFillBtn.classList.toggle('is-active', Boolean(single?.fill));

    let sampleColor = activeColor;
    if (single) sampleColor = single.color || activeColor;
    else {
      const firstStroke = state.strokes.find((s) => selectedIds.has(s.id));
      const firstShape = state.shapes.find((sh) => selectedIds.has(sh.id));
      sampleColor = firstShape?.color || firstStroke?.color || activeColor;
    }
    selColorDot.style.background = resolveColor(sampleColor, theme);
    for (const chip of selColorsRow.querySelectorAll('.rn-sketch-color-chip')) {
      const cid = chip.dataset.colorId;
      chip.style.background = resolveColor(cid, theme);
      chip.classList.toggle('is-active', cid === sampleColor);
    }
    selColorsRow.classList.toggle('is-open', selectionColorStripOpen);
    selPill.classList.add('is-open');

    const tl = worldToScreen(selBox.x, selBox.y);
    const br = worldToScreen(selBox.x + selBox.w, selBox.y + selBox.h);
    const pillW = selPill.offsetWidth || 196;
    const pillH = selPill.offsetHeight || 42;
    const topReserve = root.classList.contains('is-narrow') ? 54 : 14;
    const bottomReserve = 74;
    const left = clamp((tl.x + br.x) * 0.5 - pillW * 0.5, 10, Math.max(10, viewWidth - pillW - 10));
    const aboveTop = tl.y - 14 - pillH;
    const belowTop = br.y + 14;
    let top;
    if (aboveTop >= topReserve) {
      top = aboveTop;
    } else if (belowTop + pillH <= viewHeight - bottomReserve) {
      top = belowTop;
    } else {
      top = topReserve;
    }
    selPill.style.left = `${Math.round(left)}px`;
    selPill.style.top = `${Math.round(top)}px`;
  }

  selEditBtn.addEventListener('click', (ev) => {
    ev.stopPropagation();
    const single = getSingleSelectedShape();
    if (single && single.kind === 'text') {
      selectionColorStripOpen = false;
      openTextEditor(single, false);
    }
  });
  selColorBtn.addEventListener('click', (ev) => {
    ev.stopPropagation();
    selectionColorStripOpen = !selectionColorStripOpen;
    updateSelectionPillUI();
  });
  selFillBtn.addEventListener('click', (ev) => {
    ev.stopPropagation();
    toggleSelectionFill();
  });
  selDupBtn.addEventListener('click', (ev) => {
    ev.stopPropagation();
    duplicateSelection();
  });
  selFrontBtn.addEventListener('click', (ev) => {
    ev.stopPropagation();
    bringSelectionToFront();
  });
  selDeleteBtn.addEventListener('click', (ev) => {
    ev.stopPropagation();
    deleteSelection();
  });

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
    updateToolbarUI();
    scheduleRender();
  }

  function zoomBy(factor) {
    zoomAround(state.viewport.zoom * factor, viewWidth / 2, viewHeight / 2);
  }

  function computeContentBounds() {
    let minX = Infinity;
    let minY = Infinity;
    let maxX = -Infinity;
    let maxY = -Infinity;
    for (const s of state.strokes) {
      const b = getStrokeBBox(s);
      if (!b) continue;
      minX = Math.min(minX, b.x);
      minY = Math.min(minY, b.y);
      maxX = Math.max(maxX, b.x + b.w);
      maxY = Math.max(maxY, b.y + b.h);
    }
    for (const sh of state.shapes) {
      const b = getShapeBBox(sh);
      if (!b) continue;
      minX = Math.min(minX, b.x);
      minY = Math.min(minY, b.y);
      maxX = Math.max(maxX, b.x + b.w);
      maxY = Math.max(maxY, b.y + b.h);
    }
    if (!Number.isFinite(minX)) return null;
    return { x: minX, y: minY, w: maxX - minX, h: maxY - minY };
  }

  function fitToContent() {
    const bounds = computeContentBounds();
    if (!bounds) {
      state.viewport.x = 0;
      state.viewport.y = 0;
      state.viewport.zoom = 1;
      updateToolbarUI();
      scheduleRender();
      return;
    }
    const pad = 72;
    const availW = Math.max(120, viewWidth - pad * 2);
    const availH = Math.max(120, viewHeight - pad * 2 - 48);
    const zoom = clamp(Math.min(availW / Math.max(1, bounds.w), availH / Math.max(1, bounds.h), 1.5), MIN_ZOOM, MAX_ZOOM);
    state.viewport.zoom = round2(zoom);
    state.viewport.x = round1(viewWidth / 2 - (bounds.x + bounds.w / 2) * state.viewport.zoom);
    state.viewport.y = round1((viewHeight - 36) / 2 - (bounds.y + bounds.h / 2) * state.viewport.zoom);
    updateToolbarUI();
    scheduleRender();
  }

  /* ---------- Selection & Resize Helpers ---------- */

  function getSelectionBBox() {
    if (selectedIds.size === 0) return null;
    let minX = Infinity;
    let minY = Infinity;
    let maxX = -Infinity;
    let maxY = -Infinity;
    for (const s of state.strokes) {
      if (!selectedIds.has(s.id)) continue;
      const b = getStrokeBBox(s);
      if (!b) continue;
      minX = Math.min(minX, b.x);
      minY = Math.min(minY, b.y);
      maxX = Math.max(maxX, b.x + b.w);
      maxY = Math.max(maxY, b.y + b.h);
    }
    for (const sh of state.shapes) {
      if (!selectedIds.has(sh.id)) continue;
      const b = getShapeBBox(sh);
      if (!b) continue;
      minX = Math.min(minX, b.x);
      minY = Math.min(minY, b.y);
      maxX = Math.max(maxX, b.x + b.w);
      maxY = Math.max(maxY, b.y + b.h);
    }
    if (!Number.isFinite(minX)) return null;
    return { x: minX, y: minY, w: maxX - minX, h: maxY - minY };
  }

  function getSingleSelectedShape() {
    if (selectedIds.size !== 1) return null;
    const onlyId = [...selectedIds][0];
    return state.shapes.find((sh) => sh.id === onlyId) || null;
  }

  function getShapeResizeHandles(shape) {
    if (!shape) return [];
    if (shape.kind === 'line' || shape.kind === 'arrow') {
      return [
        { id: 'p1', x: shape.x1, y: shape.y1 },
        { id: 'p2', x: shape.x2, y: shape.y2 },
      ];
    }
    const x = Math.min(shape.x, shape.x + shape.w);
    const y = Math.min(shape.y, shape.y + shape.h);
    const w = Math.abs(shape.w);
    const h = Math.abs(shape.h);
    return [
      { id: 'nw', x, y },
      { id: 'ne', x: x + w, y },
      { id: 'se', x: x + w, y: y + h },
      { id: 'sw', x, y: y + h },
    ];
  }

  function isClosedStroke(stroke) {
    const pts = stroke?.points;
    if (!pts || pts.length < 4) return false;
    const b = getStrokeBBox(stroke);
    if (!b || b.w < 16 || b.h < 16) return false;
    const first = pts[0];
    const last = pts[pts.length - 1];
    const closeDist = Math.hypot(first[0] - last[0], first[1] - last[1]);
    return closeDist <= Math.max(28, Math.max(b.w, b.h) * 0.38);
  }

  function pointInStrokePolygon(wx, wy, pts) {
    if (!pts || pts.length < 3) return false;
    let inside = false;
    for (let i = 0, j = pts.length - 1; i < pts.length; j = i++) {
      const xi = pts[i][0];
      const yi = pts[i][1];
      const xj = pts[j][0];
      const yj = pts[j][1];
      const intersect = (yi > wy) !== (yj > wy) && wx < ((xj - xi) * (wy - yi)) / ((yj - yi) || 1e-9) + xi;
      if (intersect) inside = !inside;
    }
    return inside;
  }

  function hitTestShapeResizeHandle(shape, wx, wy, handleTol) {
    if (!shape) return null;
    if (shape.kind === 'line' || shape.kind === 'arrow') {
      const len = Math.hypot(shape.x2 - shape.x1, shape.y2 - shape.y1);
      const midX = (shape.x1 + shape.x2) * 0.5;
      const midY = (shape.y1 + shape.y2) * 0.5;
      const distMid = Math.hypot(wx - midX, wy - midY);
      const effTol = distMid < Math.max(12, len * 0.25) ? Math.min(handleTol, len * 0.32) : handleTol;
      let bestHandle = null;
      let bestDist = Infinity;
      for (const h of getShapeResizeHandles(shape)) {
        const d = Math.hypot(wx - h.x, wy - h.y);
        if (d <= effTol && d < bestDist) {
          bestDist = d;
          bestHandle = h;
        }
      }
      return bestHandle;
    }

    const rx = Math.min(shape.x, shape.x + shape.w);
    const ry = Math.min(shape.y, shape.y + shape.h);
    const rw = Math.abs(shape.w);
    const rh = Math.abs(shape.h);
    const coreInsetX = Math.min(rw * 0.25, handleTol * 0.65);
    const coreInsetY = Math.min(rh * 0.25, handleTol * 0.65);
    if (
      wx > rx + coreInsetX &&
      wx < rx + rw - coreInsetX &&
      wy > ry + coreInsetY &&
      wy < ry + rh - coreInsetY
    ) {
      return null;
    }

    const insideBox = wx >= rx && wx <= rx + rw && wy >= ry && wy <= ry + rh;
    const effTol = insideBox
      ? Math.min(handleTol, Math.max(8 / state.viewport.zoom, Math.min(rw, rh) * 0.26))
      : handleTol;
    let bestHandle = null;
    let bestDist = Infinity;
    for (const h of getShapeResizeHandles(shape)) {
      const d = Math.hypot(wx - h.x, wy - h.y);
      if (d <= effTol && d < bestDist) {
        bestDist = d;
        bestHandle = h;
      }
    }
    return bestHandle;
  }

  function getTouchTolerance(pointerType) {
    if (pointerType === 'touch') {
      return { strokeTol: 20 / state.viewport.zoom, boxPad: 14 / state.viewport.zoom, handleTol: 24 / state.viewport.zoom, dragSlop: 6 };
    }
    if (pointerType === 'pen') {
      return { strokeTol: 14 / state.viewport.zoom, boxPad: 10 / state.viewport.zoom, handleTol: 16 / state.viewport.zoom, dragSlop: 4 };
    }
    return { strokeTol: 9 / state.viewport.zoom, boxPad: 6 / state.viewport.zoom, handleTol: 11 / state.viewport.zoom, dragSlop: 2 };
  }

  function hitTestTopItem(wx, wy, pointerType = 'mouse') {
    const { strokeTol, boxPad } = getTouchTolerance(pointerType);
    // 1. Topmost text shape (interior + boxPad)
    for (let i = state.shapes.length - 1; i >= 0; i--) {
      const sh = state.shapes[i];
      if (sh.kind === 'text' && hitTestShapeSegment(sh, wx, wy, wx, wy, boxPad, true)) return sh.id;
    }
    // 2. Topmost line/arrow or shape perimeter
    for (let i = state.shapes.length - 1; i >= 0; i--) {
      const sh = state.shapes[i];
      if (sh.kind === 'text') continue;
      if (hitTestShapeSegment(sh, wx, wy, wx, wy, strokeTol, false)) return sh.id;
    }
    // 3. Topmost stroke
    for (let i = state.strokes.length - 1; i >= 0; i--) {
      const st = state.strokes[i];
      if (hitTestStrokeSegment(st, wx, wy, wx, wy, strokeTol)) return st.id;
    }
    // 4. Hollow rect/ellipse OR closed hand-drawn stroke interior fallback (smallest area wins)
    let bestInteriorId = null;
    let bestArea = Infinity;
    for (let i = state.shapes.length - 1; i >= 0; i--) {
      const sh = state.shapes[i];
      if (sh.kind !== 'rect' && sh.kind !== 'ellipse') continue;
      if (hitTestShapeSegment(sh, wx, wy, wx, wy, boxPad, true)) {
        const area = Math.abs(sh.w) * Math.abs(sh.h);
