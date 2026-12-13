      activeTextEditor.blurTimer = setTimeout(() => {
        if (activeTextEditor && activeTextEditor.el === ta) {
          commitTextEditor(true);
        }
      }, 0);
    });

    root.appendChild(ta);
    activeTextEditor = {
      el: ta,
      shape,
      isNew,
      prevText: shape.text || '',
      dirty: false,
      openedAt: performance.now(),
      blurPending: false,
      blurTimer: 0,
    };
    autoGrow();
    ta.focus({ preventScroll: true });
    ta.select();
    requestAnimationFrame(() => {
      if (!destroyed && activeTextEditor && activeTextEditor.el === ta && document.activeElement !== ta && document.hasFocus()) {
        ta.focus({ preventScroll: true });
        if (!isNew) ta.select();
      }
    });
    scheduleRender();
  }

  function measureTextBoxBounds(shape) {
    const fontSize = shape.fontSize || 16;
    const lineHeight = fontSize * 1.45;
    ctx2d.save();
    ctx2d.font = `500 ${fontSize}px ${CANVAS_FONT_SANS}`;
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

  function commitTextEditor(emitChange = true) {
    if (!activeTextEditor) return;
    const { el, shape, isNew, prevText, blurTimer } = activeTextEditor;
    if (blurTimer) clearTimeout(blurTimer);
    activeTextEditor = null;
    const text = el.value.trimEnd();
    el.remove();

    if (!text.trim()) {
      if (!isNew) {
        state.shapes = state.shapes.filter((s) => s.id !== shape.id);
        selectedIds.delete(shape.id);
        pushHistory(emitChange);
      } else if (emitChange) {
        ctx.onChange?.(getContent());
      }
      scheduleRender();
      return;
    }

    const changed = isNew || text !== prevText;
    shape.text = text;
    const measured = measureTextBoxBounds(shape);
    shape.w = measured.w;
    shape.h = measured.h;
    if (isNew) {
      state.shapes.push(shape);
      selectedIds.clear();
      selectedIds.add(shape.id);
      if (activeTool === 'text') {
        activeTool = 'select';
        root.dataset.tool = 'select';
        updateToolbarUI();
      }
    }
    if (changed) {
      pushHistory(emitChange);
    }
    scheduleRender();
  }

  function cancelTextEditor() {
    if (!activeTextEditor) return;
    const { el, shape, isNew, prevText, dirty, blurTimer } = activeTextEditor;
    if (blurTimer) clearTimeout(blurTimer);
    activeTextEditor = null;
    if (!isNew) shape.text = prevText;
    el.remove();
    if (dirty && !destroyed) {
      ctx.onChange?.(getContent());
    }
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
      try {
        canvas.setPointerCapture(e.pointerId);
      } catch {}
      return;
    }
    if (e.button !== 0) return;

    if (activeTool === 'text') {
      e.preventDefault();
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

    try {
      canvas.setPointerCapture(e.pointerId);
    } catch {}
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

    if (activeTool === 'select') {
      const { boxPad, handleTol } = getTouchTolerance(e.pointerType);
      // Check resize handle on single selected shape first (pick closest handle)
      const single = getSingleSelectedShape();
      if (single) {
        let bestHandle = null;
        let bestDist = Infinity;
        for (const h of getShapeResizeHandles(single)) {
          const d = Math.hypot(world.x - h.x, world.y - h.y);
          if (d <= handleTol && d < bestDist) {
            bestDist = d;
            bestHandle = h;
          }
        }
        if (bestHandle) {
          activePointerId = e.pointerId;
          activePointerType = e.pointerType || 'mouse';
          dragMode = 'resize';
          selectionColorStripOpen = false;
          resizeInfo = { shapeId: single.id, handle: bestHandle.id, orig: deepClone(single), moved: false };
          scheduleRender();
          return;
        }
      }

      const hitId = hitTestTopItem(world.x, world.y, e.pointerType);
      if (hitId) {
        if (e.shiftKey) {
          if (selectedIds.has(hitId)) selectedIds.delete(hitId);
          else selectedIds.add(hitId);
        } else if (!selectedIds.has(hitId)) {
          selectedIds.clear();
          selectedIds.add(hitId);
          selectionColorStripOpen = false;
        }
        activePointerId = e.pointerId;
        activePointerType = e.pointerType || 'mouse';
        startMovingSelection(sx, sy);
        scheduleRender();
        return;
      }

      // If clicking inside current multi-selection bbox, allow dragging selection
      const selBox = getSelectionBBox();
      if (selBox && pointInBBox(world.x, world.y, selBox, boxPad)) {
        activePointerId = e.pointerId;
        activePointerType = e.pointerType || 'mouse';
        startMovingSelection(sx, sy);
        scheduleRender();
        return;
      }

      // Otherwise start marquee selection
      if (!e.shiftKey) {
        selectedIds.clear();
        selectionColorStripOpen = false;
      }
      activePointerId = e.pointerId;
      activePointerType = e.pointerType || 'mouse';
      dragMode = 'marquee';
      marqueeRect = { x1: world.x, y1: world.y, x2: world.x, y2: world.y };
      scheduleRender();
    }
  });

  function startMovingSelection(sx = 0, sy = 0) {
    dragMode = 'move';
    moveStartScreen = { sx, sy };
    moveActivated = false;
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

  function handleActivePointerMove(e) {
    if (activePointerId !== null && typeof e.pointerId === 'number' && e.pointerId !== activePointerId) {
      return;
    }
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
      if (!moveActivated && moveStartScreen) {
        const { dragSlop } = getTouchTolerance(activePointerType);
        if (Math.hypot(sx - moveStartScreen.sx, sy - moveStartScreen.sy) < dragSlop) {
          return;
        }
        moveActivated = true;
      }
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
      resizeInfo.moved = true;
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
        const ow = Math.max(1, Math.abs(o.w));
        const oh = Math.max(1, Math.abs(o.h));
        let x1 = ox;
        let y1 = oy;
        let x2 = ox + ow;
        let y2 = oy + oh;
        if (resizeInfo.handle.includes('w')) x1 = world.x;
        if (resizeInfo.handle.includes('e')) x2 = world.x;
        if (resizeInfo.handle.includes('n')) y1 = world.y;
        if (resizeInfo.handle.includes('s')) y2 = world.y;
        const minW = sh.kind === 'text' ? 60 : 18;
        const minH = sh.kind === 'text' ? 24 : 18;
        sh.x = round1(Math.min(x1, x2));
        sh.y = round1(Math.min(y1, y2));
        sh.w = round1(Math.max(minW, Math.abs(x2 - x1)));
        sh.h = round1(Math.max(minH, Math.abs(y2 - y1)));
        if (sh.kind === 'text') {
          const origFs = o.fontSize || 16;
          const ratio = Math.max(0.4, Math.min(3.0, sh.h / Math.max(20, oh)));
          sh.fontSize = Math.round(clamp(origFs * ratio, 12, 48));
          const measured = measureTextBoxBounds(sh);
          sh.h = measured.h;
        }
      }
      scheduleRender();
    }
  }

  canvas.addEventListener('pointermove', handleActivePointerMove);
  const onWindowPointerMove = (e) => {
    if ((isPanning || dragMode) && e.target !== canvas) {
      handleActivePointerMove(e);
    }
  };
  const onWindowPointerUp = (e) => {
    if ((isPanning || dragMode) && (activePointerId === null || e.pointerId === activePointerId)) {
      finishPointerInteraction(e);
    }
  };
  const onWindowPointerCancel = (e) => {
    if ((isPanning || dragMode) && (activePointerId === null || e.pointerId === activePointerId)) {
      cancelPointerInteraction(e);
    }
  };
  window.addEventListener('pointermove', onWindowPointerMove);
  window.addEventListener('pointerup', onWindowPointerUp);
  window.addEventListener('pointercancel', onWindowPointerCancel);

  canvas.addEventListener('pointerleave', () => {
    eraserCursor.style.display = 'none';
  });

  function cancelPointerInteraction(e) {
    if (e && typeof e.pointerId === 'number') {
      try {
        if (!canvas.hasPointerCapture || canvas.hasPointerCapture(e.pointerId)) {
          canvas.releasePointerCapture(e.pointerId);
        }
      } catch {}
    }
    activePointerId = null;
    if (isPanning) {
      isPanning = false;
      panStart = null;
      root.dataset.panning = isSpaceDown ? 'ready' : '';
      return;
    }
    if (!dragMode) return;
    const mode = dragMode;
    dragMode = null;

    if (mode === 'draw') {
      activeDraftStroke = null;
    } else if (mode === 'erase') {
      hoveredEraseIds.clear();
    } else if (mode === 'shape') {
      activeDraftShape = null;
    } else if (mode === 'marquee') {
      marqueeRect = null;
    } else if (mode === 'move' && moveSnapshots) {
      for (const s of state.strokes) {
        const origPts = moveSnapshots.get(s.id);
        if (origPts) s.points = origPts;
      }
      for (const sh of state.shapes) {
        const orig = moveSnapshots.get(sh.id);
        if (orig) Object.assign(sh, orig);
      }
      moveSnapshots = null;
      moveStartScreen = null;
      moveActivated = false;
    } else if (mode === 'resize' && resizeInfo) {
      const sh = state.shapes.find((s) => s.id === resizeInfo.shapeId);
      if (sh) Object.assign(sh, resizeInfo.orig);
      resizeInfo = null;
    }
    dragStartWorld = null;
    lastWorldPt = null;
    scheduleRender();
  }

  function finishPointerInteraction(e) {
    if (e && typeof e.pointerId === 'number') {
      try {
        if (!canvas.hasPointerCapture || canvas.hasPointerCapture(e.pointerId)) {
          canvas.releasePointerCapture(e.pointerId);
        }
      } catch {}
    }
    activePointerId = null;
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
