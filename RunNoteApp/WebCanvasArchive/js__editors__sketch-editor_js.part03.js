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

  function hitTestTopItem(wx, wy) {
    const tol = 10 / state.viewport.zoom;
    // Shapes on top (reverse order)
    for (let i = state.shapes.length - 1; i >= 0; i--) {
      const sh = state.shapes[i];
      if (hitTestShapeSegment(sh, wx, wy, wx, wy, tol)) return sh.id;
    }
    for (let i = state.strokes.length - 1; i >= 0; i--) {
      const st = state.strokes[i];
      if (hitTestStrokeSegment(st, wx, wy, wx, wy, tol)) return st.id;
    }
    return null;
  }

  /* ---------- Inline Text Box Editor ---------- */

  function openTextEditor(shape, isNew) {
    commitTextEditor();
    const pos = worldToScreen(shape.x, shape.y);
    const ta = document.createElement('textarea');
    ta.className = 'rn-sketch-text-editor';
    ta.value = shape.text || '';
    ta.placeholder = '输入文字...';
    const fontSize = Math.round((shape.fontSize || 16) * state.viewport.zoom);
    ta.style.left = `${pos.x}px`;
    ta.style.top = `${pos.y}px`;
    ta.style.fontSize = `${clamp(fontSize, 11, 56)}px`;
    ta.style.color = resolveColor(shape.color, theme);
    ta.style.width = `${Math.max(120, Math.round((shape.w || 180) * state.viewport.zoom))}px`;

    const autoGrow = () => {
      ta.style.height = 'auto';
      ta.style.height = `${Math.max(30, ta.scrollHeight)}px`;
    };

    ta.addEventListener('input', autoGrow);
    ta.addEventListener('keydown', (e) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        cancelTextEditor();
      } else if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) {
        e.preventDefault();
        commitTextEditor();
      }
      e.stopPropagation();
    });
    ta.addEventListener('blur', () => {
      // Defer slightly to avoid racing with Escape cancel
      setTimeout(() => {
        if (activeTextEditor && activeTextEditor.el === ta) {
          commitTextEditor();
        }
      }, 0);
    });

    root.appendChild(ta);
    activeTextEditor = { el: ta, shape, isNew };
    autoGrow();
    ta.focus();
    ta.select();
    scheduleRender();
  }

  function measureTextBoxBounds(shape) {
    const fontSize = shape.fontSize || 16;
    const lineHeight = fontSize * 1.45;
    ctx2d.save();
    ctx2d.font = `500 ${fontSize}px "Microsoft YaHei UI", "Segoe UI Variable", "Segoe UI", sans-serif`;
    const lines = wrapTextLines(ctx2d, shape.text || '', Math.max(120, shape.w || 220));
    let maxW = 48;
    for (const line of lines) {
      maxW = Math.max(maxW, ctx2d.measureText(line).width + 16);
    }
    ctx2d.restore();
    return {
      w: round1(Math.max(maxW, 60)),
      h: round1(Math.max(lineHeight + 10, lines.length * lineHeight + 10)),
    };
  }

  function commitTextEditor() {
    if (!activeTextEditor) return;
    const { el, shape, isNew } = activeTextEditor;
    activeTextEditor = null;
    const text = el.value.trimEnd();
    el.remove();

    if (!text.trim()) {
      if (!isNew) {
        state.shapes = state.shapes.filter((s) => s.id !== shape.id);
        selectedIds.delete(shape.id);
        pushHistory(true);
      }
      scheduleRender();
      return;
    }

    shape.text = text;
    const measured = measureTextBoxBounds(shape);
    shape.w = measured.w;
    shape.h = measured.h;
    if (isNew) {
      state.shapes.push(shape);
      selectedIds.clear();
      selectedIds.add(shape.id);
    }
    pushHistory(true);
    scheduleRender();
  }

  function cancelTextEditor() {
    if (!activeTextEditor) return;
    const { el } = activeTextEditor;
    activeTextEditor = null;
    el.remove();
    scheduleRender();
  }

  /* ---------- Pointer & Wheel Interaction ---------- */

  canvas.addEventListener('pointerdown', (e) => {
    setPopover(null);
    if (activeTextEditor) {
      commitTextEditor();
      return;
    }

    const { sx, sy } = getPointerLocal(e);
    const world = screenToWorld(sx, sy);

    // Middle mouse or Spacebar -> Pan
    if (e.button === 1 || (e.button === 0 && isSpaceDown)) {
      isPanning = true;
      root.dataset.panning = 'active';
      panStart = { sx, sy, vx: state.viewport.x, vy: state.viewport.y };
      canvas.setPointerCapture(e.pointerId);
      return;
    }
    if (e.button !== 0) return;

    canvas.setPointerCapture(e.pointerId);
    dragStartWorld = world;
    lastWorldPt = world;

    if (activeTool === 'pen' || activeTool === 'highlighter') {
      dragMode = 'draw';
      lastStrokeTime = performance.now();
      smoothPressure = e.pointerType === 'pen' && e.pressure > 0 ? clamp(0.55 + e.pressure * 0.75, 0.45, 1.35) : 1;
      activeDraftStroke = {
        id: uid('st'),
        tool: activeTool,
        color: activeColor,
        width: activeTool === 'highlighter' ? Math.max(14, Math.round(activeWidth * 3.2)) : activeWidth,
        opacity: activeTool === 'highlighter' ? (theme === 'dark' ? 0.38 : 0.32) : 1,
        points: [[round1(world.x), round1(world.y), round2(smoothPressure)]],
      };
      scheduleRender();
      return;
    }

    if (activeTool === 'eraser') {
      dragMode = 'erase';
      hoveredEraseIds.clear();
      markEraseHit(world.x, world.y, world.x, world.y);
      scheduleRender();
      return;
    }

    if (activeTool === 'shape') {
      dragMode = 'shape';
      if (activeShapeKind === 'line' || activeShapeKind === 'arrow') {
        activeDraftShape = {
          id: uid('sh'),
          kind: activeShapeKind,
          x1: round1(world.x),
          y1: round1(world.y),
          x2: round1(world.x),
          y2: round1(world.y),
          color: activeColor,
          width: activeWidth,
        };
      } else {
        activeDraftShape = {
          id: uid('sh'),
          kind: activeShapeKind,
          x: round1(world.x),
          y: round1(world.y),
          w: 0,
          h: 0,
          radius: 14,
          color: activeColor,
          width: activeWidth,
          fill: null,
        };
      }
      scheduleRender();
      return;
    }

    if (activeTool === 'text') {
      const fontSize = activeWidth <= 2 ? 14 : activeWidth <= 4 ? 17 : activeWidth <= 7 ? 21 : 26;
      const newShape = {
        id: uid('sh'),
        kind: 'text',
        x: round1(world.x),
        y: round1(world.y - fontSize * 0.5),
        w: 180,
        h: 34,
        text: '',
        fontSize,
        color: activeColor,
        width: activeWidth,
      };
      openTextEditor(newShape, true);
      return;
    }

    if (activeTool === 'select') {
      // Check resize handle on single selected shape first
      const single = getSingleSelectedShape();
      if (single) {
        const handleTol = 10 / state.viewport.zoom;
        for (const h of getShapeResizeHandles(single)) {
          if (Math.hypot(world.x - h.x, world.y - h.y) <= handleTol) {
            dragMode = 'resize';
            resizeInfo = { shapeId: single.id, handle: h.id, orig: deepClone(single) };
            return;
          }
        }
      }

      const hitId = hitTestTopItem(world.x, world.y);
      if (hitId) {
        if (e.shiftKey) {
          if (selectedIds.has(hitId)) selectedIds.delete(hitId);
          else selectedIds.add(hitId);
        } else if (!selectedIds.has(hitId)) {
          selectedIds.clear();
          selectedIds.add(hitId);
        }
        startMovingSelection();
        scheduleRender();
        return;
      }

      // If clicking inside current multi-selection bbox, allow dragging selection
      const selBox = getSelectionBBox();
      if (selBox && pointInBBox(world.x, world.y, selBox, 6 / state.viewport.zoom)) {
        startMovingSelection();
        return;
      }

      // Otherwise start marquee selection
      if (!e.shiftKey) selectedIds.clear();
      dragMode = 'marquee';
      marqueeRect = { x1: world.x, y1: world.y, x2: world.x, y2: world.y };
      scheduleRender();
    }
  });

  function startMovingSelection() {
    dragMode = 'move';
    moveSnapshots = new Map();
    for (const s of state.strokes) {
      if (selectedIds.has(s.id)) moveSnapshots.set(s.id, deepClone(s.points));
    }
    for (const sh of state.shapes) {
      if (selectedIds.has(sh.id)) moveSnapshots.set(sh.id, deepClone(sh));
    }
  }

  function markEraseHit(ax, ay, bx, by) {
    const tol = 11 / state.viewport.zoom;
    for (const s of state.strokes) {
      if (!hoveredEraseIds.has(s.id) && hitTestStrokeSegment(s, ax, ay, bx, by, tol)) {
        hoveredEraseIds.add(s.id);
      }
    }
    for (const sh of state.shapes) {
      if (!hoveredEraseIds.has(sh.id) && hitTestShapeSegment(sh, ax, ay, bx, by, tol)) {
        hoveredEraseIds.add(sh.id);
      }
    }
  }

  canvas.addEventListener('pointermove', (e) => {
    const { sx, sy } = getPointerLocal(e);

    if (activeTool === 'eraser' && !isPanning && !isSpaceDown) {
      eraserCursor.style.display = 'block';
      eraserCursor.style.left = `${sx}px`;
      eraserCursor.style.top = `${sy}px`;
    } else {
      eraserCursor.style.display = 'none';
    }

    if (isPanning && panStart) {
      state.viewport.x = round1(panStart.vx + (sx - panStart.sx));
      state.viewport.y = round1(panStart.vy + (sy - panStart.sy));
      scheduleRender();
      return;
    }

    if (!dragMode) return;
    const world = screenToWorld(sx, sy);

    if (dragMode === 'draw' && activeDraftStroke) {
      const pts = activeDraftStroke.points;
      const prev = pts[pts.length - 1];
      const dist = Math.hypot(world.x - prev[0], world.y - prev[1]);
      if (dist < 1.5 / state.viewport.zoom) return;

      const now = performance.now();
      const dt = Math.max(4, now - lastStrokeTime);
      lastStrokeTime = now;
      const velocity = dist / dt; // world px per ms

      let targetP;
      if (e.pointerType === 'pen' && e.pressure > 0 && e.pressure !== 0.5) {
        targetP = clamp(0.45 + e.pressure * 0.9, 0.45, 1.35);
      } else {
        // Slower -> fuller (1.16), faster -> sleeker (0.68)
        targetP = clamp(1.18 - velocity * 0.28, 0.66, 1.18);
      }
      smoothPressure = smoothPressure * 0.68 + targetP * 0.32;
      pts.push([round1(world.x), round1(world.y), round2(smoothPressure)]);
      scheduleRender();
      return;
    }

    if (dragMode === 'erase') {
      markEraseHit(lastWorldPt.x, lastWorldPt.y, world.x, world.y);
      lastWorldPt = world;
      scheduleRender();
      return;
    }

    if (dragMode === 'shape' && activeDraftShape) {
      if (activeDraftShape.kind === 'line' || activeDraftShape.kind === 'arrow') {
        let x2 = world.x;
        let y2 = world.y;
        if (e.shiftKey) {
          const dx = x2 - activeDraftShape.x1;
          const dy = y2 - activeDraftShape.y1;
          const len = Math.hypot(dx, dy);
          const snapped = Math.round(Math.atan2(dy, dx) / (Math.PI / 12)) * (Math.PI / 12);
          x2 = activeDraftShape.x1 + Math.cos(snapped) * len;
          y2 = activeDraftShape.y1 + Math.sin(snapped) * len;
        }
        activeDraftShape.x2 = round1(x2);
        activeDraftShape.y2 = round1(y2);
      } else {
        let w = world.x - dragStartWorld.x;
        let h = world.y - dragStartWorld.y;
        if (e.shiftKey) {
          const s = Math.max(Math.abs(w), Math.abs(h));
          w = Math.sign(w || 1) * s;
          h = Math.sign(h || 1) * s;
        }
        activeDraftShape.x = round1(dragStartWorld.x);
        activeDraftShape.y = round1(dragStartWorld.y);
        activeDraftShape.w = round1(w);
        activeDraftShape.h = round1(h);
      }
      scheduleRender();
      return;
    }

    if (dragMode === 'marquee' && marqueeRect) {
      marqueeRect.x2 = world.x;
      marqueeRect.y2 = world.y;
      scheduleRender();
      return;
    }

    if (dragMode === 'move' && moveSnapshots && dragStartWorld) {
      const dx = world.x - dragStartWorld.x;
      const dy = world.y - dragStartWorld.y;
      for (const s of state.strokes) {
        const origPts = moveSnapshots.get(s.id);
        if (!origPts) continue;
        s.points = origPts.map((pt) => [round1(pt[0] + dx), round1(pt[1] + dy), pt[2]]);
      }
      for (const sh of state.shapes) {
        const orig = moveSnapshots.get(sh.id);
        if (!orig) continue;
        if (sh.kind === 'line' || sh.kind === 'arrow') {
          sh.x1 = round1(orig.x1 + dx);
          sh.y1 = round1(orig.y1 + dy);
          sh.x2 = round1(orig.x2 + dx);
          sh.y2 = round1(orig.y2 + dy);
        } else {
          sh.x = round1(orig.x + dx);
          sh.y = round1(orig.y + dy);
        }
      }
      scheduleRender();
      return;
    }

    if (dragMode === 'resize' && resizeInfo) {
      const sh = state.shapes.find((s) => s.id === resizeInfo.shapeId);
      if (!sh) return;
      const o = resizeInfo.orig;
      if (sh.kind === 'line' || sh.kind === 'arrow') {
        if (resizeInfo.handle === 'p1') {
          sh.x1 = round1(world.x);
          sh.y1 = round1(world.y);
        } else {
          sh.x2 = round1(world.x);
          sh.y2 = round1(world.y);
        }
      } else {
        const ox = Math.min(o.x, o.x + o.w);
        const oy = Math.min(o.y, o.y + o.h);
        const ow = Math.abs(o.w);
        const oh = Math.abs(o.h);
        let x1 = ox;
        let y1 = oy;
        let x2 = ox + ow;
        let y2 = oy + oh;
        if (resizeInfo.handle.includes('w')) x1 = world.x;
        if (resizeInfo.handle.includes('e')) x2 = world.x;
        if (resizeInfo.handle.includes('n')) y1 = world.y;
        if (resizeInfo.handle.includes('s')) y2 = world.y;
        sh.x = round1(Math.min(x1, x2));
        sh.y = round1(Math.min(y1, y2));
        sh.w = round1(Math.max(16, Math.abs(x2 - x1)));
        sh.h = round1(Math.max(16, Math.abs(y2 - y1)));
      }
      scheduleRender();
    }
  });

  canvas.addEventListener('pointerleave', () => {
    eraserCursor.style.display = 'none';
  });

  function finishPointerInteraction(e) {
    if (isPanning) {
      isPanning = false;
      panStart = null;
      root.dataset.panning = isSpaceDown ? 'ready' : '';
      return;
    }

    if (!dragMode) return;
    const mode = dragMode;
    dragMode = null;

    if (mode === 'draw' && activeDraftStroke) {
      const stroke = activeDraftStroke;
      activeDraftStroke = null;
      state.strokes.push(stroke);
      pushHistory(true);
    } else if (mode === 'erase') {
      if (hoveredEraseIds.size > 0) {
        state.strokes = state.strokes.filter((s) => !hoveredEraseIds.has(s.id));
        state.shapes = state.shapes.filter((sh) => !hoveredEraseIds.has(sh.id));
        for (const id of hoveredEraseIds) selectedIds.delete(id);
        hoveredEraseIds.clear();
        pushHistory(true);
      }
    } else if (mode === 'shape' && activeDraftShape) {
      const sh = activeDraftShape;
      activeDraftShape = null;
      const valid =
        sh.kind === 'line' || sh.kind === 'arrow'
          ? Math.hypot(sh.x2 - sh.x1, sh.y2 - sh.y1) >= 6
          : Math.abs(sh.w) >= 6 || Math.abs(sh.h) >= 6;
      if (valid) {
        if (sh.kind === 'rect' || sh.kind === 'ellipse') {
          const x = Math.min(sh.x, sh.x + sh.w);
          const y = Math.min(sh.y, sh.y + sh.h);
          sh.x = round1(x);
          sh.y = round1(y);
          sh.w = round1(Math.abs(sh.w));
          sh.h = round1(Math.abs(sh.h));
        }
        state.shapes.push(sh);
        pushHistory(true);
      }
    } else if (mode === 'marquee' && marqueeRect) {
      const mBox = {
        x: Math.min(marqueeRect.x1, marqueeRect.x2),
        y: Math.min(marqueeRect.y1, marqueeRect.y2),
        w: Math.abs(marqueeRect.x2 - marqueeRect.x1),
        h: Math.abs(marqueeRect.y2 - marqueeRect.y1),
      };
      marqueeRect = null;
      if (mBox.w > 4 || mBox.h > 4) {
        for (const s of state.strokes) {
          const b = getStrokeBBox(s);
          if (b && bboxIntersects(b, mBox)) selectedIds.add(s.id);
        }
        for (const sh of state.shapes) {
          const b = getShapeBBox(sh);
          if (b && bboxIntersects(b, mBox)) selectedIds.add(sh.id);
        }
      }
    } else if (mode === 'move') {
      const moved =
        dragStartWorld &&
        e &&
        Math.hypot(screenToWorld(getPointerLocal(e).sx, getPointerLocal(e).sy).x - dragStartWorld.x,
          screenToWorld(getPointerLocal(e).sx, getPointerLocal(e).sy).y - dragStartWorld.y) > 0.5;
      moveSnapshots = null;
      if (moved) pushHistory(true);
    } else if (mode === 'resize') {
      resizeInfo = null;
      pushHistory(true);
    }

    dragStartWorld = null;
    lastWorldPt = null;
    scheduleRender();
  }

  canvas.addEventListener('pointerup', finishPointerInteraction);
  canvas.addEventListener('pointercancel', finishPointerInteraction);

