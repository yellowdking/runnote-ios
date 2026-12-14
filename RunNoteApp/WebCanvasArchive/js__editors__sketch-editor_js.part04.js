        if (area < bestArea) {
          bestArea = area;
          bestInteriorId = sh.id;
        }
      }
    }
    for (let i = state.strokes.length - 1; i >= 0; i--) {
      const st = state.strokes[i];
      if (!isClosedStroke(st)) continue;
      const b = getStrokeBBox(st);
      if (b && pointInStrokePolygon(wx, wy, st.points)) {
        const area = Math.max(1, b.w) * Math.max(1, b.h);
        if (area < bestArea) {
          bestArea = area;
          bestInteriorId = st.id;
        }
      }
    }
    return bestInteriorId;
  }

  /* ---------- Inline Text Box Editor ---------- */

  function openTextEditor(shape, isNew) {
    commitTextEditor();
    selectionColorStripOpen = false;
    const pos = worldToScreen(shape.x, shape.y);
    const ta = document.createElement('textarea');
    ta.className = 'rn-sketch-text-editor';
    ta.value = shape.text || '';
    ta.placeholder = '输入文字...';
    const fontSize = Math.round((shape.fontSize || 16) * state.viewport.zoom);
    const boxW = Math.max(120, Math.round((shape.w || 180) * state.viewport.zoom));
    const clampedLeft = clamp(pos.x, 8, Math.max(8, viewWidth - boxW - 8));
    const clampedTop = clamp(pos.y, 8, Math.max(8, viewHeight - 96));
    ta.style.left = `${Math.round(clampedLeft)}px`;
    ta.style.top = `${Math.round(clampedTop)}px`;
    ta.style.fontSize = `${clamp(fontSize, 11, 56)}px`;
    ta.style.color = resolveColor(shape.color, theme);
    ta.style.width = `${boxW}px`;

    const autoGrow = () => {
      ta.style.height = 'auto';
      ta.style.height = `${Math.max(30, ta.scrollHeight)}px`;
    };

    const emitLiveDraft = () => {
      if (destroyed || !activeTextEditor || activeTextEditor.el !== ta) return;
      activeTextEditor.dirty = true;
      ctx.onChange?.(getContent());
    };

    ta.addEventListener('input', (e) => {
      autoGrow();
      if (!e.isComposing) emitLiveDraft();
    });
    ta.addEventListener('compositionend', () => {
      autoGrow();
      emitLiveDraft();
    });
    ta.addEventListener('keydown', (e) => {
      if (e.isComposing || e.keyCode === 229) {
        e.stopPropagation();
        return;
      }
      if ((e.ctrlKey || e.metaKey) && !e.altKey) {
        const k = e.key.toLowerCase();
        if (k === 's' || k === 'l' || k === 'k' || k === ',' || k === 'n') {
          return;
        }
      }
      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        cancelTextEditor();
        return;
      }
      if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) {
        e.preventDefault();
        e.stopPropagation();
        commitTextEditor(true);
        return;
      }
      e.stopPropagation();
    });
    ta.addEventListener('pointerdown', (ev) => ev.stopPropagation());
    ta.addEventListener('mousedown', (ev) => ev.stopPropagation());
    ta.addEventListener('blur', (ev) => {
      if (!activeTextEditor || activeTextEditor.el !== ta) return;
      if (!ev.relatedTarget && document.hasFocus() && performance.now() - activeTextEditor.openedAt < 120) {
        ta.focus({ preventScroll: true });
        return;
      }
      activeTextEditor.blurPending = true;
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

    e.preventDefault();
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
      // Check resize handle on single selected shape first (protecting inner box body for move)
      const single = getSingleSelectedShape();
      if (single) {
        const bestHandle = hitTestShapeResizeHandle(single, world.x, world.y, handleTol);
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
        const wasAlreadySelected = selectedIds.has(hitId);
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
        startMovingSelection(sx, sy, wasAlreadySelected);
        scheduleRender();
        return;
      }

      // If clicking inside current selection bbox, allow dragging selection
      const selBox = getSelectionBBox();
      if (selBox && pointInBBox(world.x, world.y, selBox, boxPad)) {
        activePointerId = e.pointerId;
        activePointerType = e.pointerType || 'mouse';
        startMovingSelection(sx, sy, true);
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

  function startMovingSelection(sx = 0, sy = 0, alreadySelected = false) {
    dragMode = 'move';
    moveStartScreen = { sx, sy };
    moveActivated = false;
    moveWasAlreadySelected = alreadySelected;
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

    if (isPanning || dragMode) {
      if (e.cancelable) e.preventDefault();
    }

    if (isPanning && panStart) {
      state.viewport.x = round1(panStart.vx + (sx - panStart.sx));
      state.viewport.y = round1(panStart.vy + (sy - panStart.sy));
      scheduleRender();
      return;
    }

    if (!dragMode) {
      if (activeTool === 'select' && e.pointerType !== 'touch') {
        const w = screenToWorld(sx, sy);
        const { boxPad, handleTol } = getTouchTolerance(e.pointerType);
        const single = getSingleSelectedShape();
        const overHandle = single ? hitTestShapeResizeHandle(single, w.x, w.y, handleTol) : null;
        if (overHandle) {
          canvas.style.cursor =
            overHandle.id === 'nw' || overHandle.id === 'se'
              ? 'nwse-resize'
              : overHandle.id === 'ne' || overHandle.id === 'sw'
                ? 'nesw-resize'
                : 'grab';
        } else {
          const selBox = getSelectionBBox();
          const overItem =
            (selBox && pointInBBox(w.x, w.y, selBox, boxPad)) || hitTestTopItem(w.x, w.y, e.pointerType);
          canvas.style.cursor = overItem ? 'move' : 'default';
        }
      }
      return;
    }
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
        const effSlop = moveWasAlreadySelected ? Math.min(dragSlop, activePointerType === 'touch' ? 4 : 1) : dragSlop;
        if (Math.hypot(sx - moveStartScreen.sx, sy - moveStartScreen.sy) < effSlop) {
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
