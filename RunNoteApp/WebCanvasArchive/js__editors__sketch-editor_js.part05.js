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
        selectedIds.clear();
        selectedIds.add(sh.id);
        activeTool = 'select';
        root.dataset.tool = 'select';
        updateToolbarUI();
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
      const didMove = moveActivated;
      moveSnapshots = null;
      moveStartScreen = null;
      moveActivated = false;
      if (didMove) pushHistory(true);
    } else if (mode === 'resize') {
      const didResize = Boolean(resizeInfo?.moved);
      resizeInfo = null;
      if (didResize) pushHistory(true);
    }

    dragStartWorld = null;
    lastWorldPt = null;
    scheduleRender();
  }

  const onWindowBlur = () => {
    isSpaceDown = false;
    eraserCursor.style.display = 'none';
    if (isPanning || dragMode) {
      finishPointerInteraction(null);
    } else {
      root.dataset.panning = '';
    }
  };

  canvas.addEventListener('pointerup', finishPointerInteraction);
  canvas.addEventListener('pointercancel', cancelPointerInteraction);
  window.addEventListener('blur', onWindowBlur);

  // Double-click text shape to re-edit inline
  canvas.addEventListener('dblclick', (e) => {
    const { sx, sy } = getPointerLocal(e);
    const world = screenToWorld(sx, sy);
    const tol = (e.pointerType === 'touch' ? 20 : 12) / state.viewport.zoom;
    for (let i = state.shapes.length - 1; i >= 0; i--) {
      const sh = state.shapes[i];
      if (sh.kind === 'text' && hitTestShapeSegment(sh, world.x, world.y, world.x, world.y, tol, true)) {
        e.preventDefault();
        openTextEditor(sh, false);
        return;
      }
    }
  });

  // Wheel zoom (Ctrl+wheel) & pan (plain wheel)
  canvas.addEventListener(
    'wheel',
    (e) => {
      e.preventDefault();
      const { sx, sy } = getPointerLocal(e);
      if (e.ctrlKey || e.metaKey) {
        const factor = Math.exp(-e.deltaY * 0.0018);
        zoomAround(state.viewport.zoom * factor, sx, sy);
      } else {
        state.viewport.x = round1(state.viewport.x - e.deltaX);
        state.viewport.y = round1(state.viewport.y - e.deltaY);
        scheduleRender();
      }
    },
    { passive: false }
  );

  // Click outside popovers closes them
  const onDocClick = (e) => {
    if (!root.contains(e.target)) return;
    if (
      !toolbar.contains(e.target) &&
      !stylePopover.contains(e.target) &&
      !shapePopover.contains(e.target) &&
      !clearPopover.contains(e.target) &&
      !ocrPopover.contains(e.target)
    ) {
      setPopover(null);
    }
  };
  document.addEventListener('click', onDocClick);

  /* ---------- Keyboard Shortcuts ---------- */

  function isTypingOutside() {
    const el = document.activeElement;
    if (!el) return false;
    if (activeTextEditor && el === activeTextEditor.el) return true;
    const tag = el.tagName;
    return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || el.isContentEditable;
  }

  const onKeyDown = (e) => {
    if (!container.isConnected || destroyed) return;
    if (e.isComposing || e.keyCode === 229) return;
    if (document.querySelector('#modal-root .modal-backdrop, .lightbox-backdrop')) return;
    if (isTypingOutside()) return;

    if (e.code === 'Space' && !e.repeat) {
      e.preventDefault();
      isSpaceDown = true;
      if (!isPanning) root.dataset.panning = 'ready';
      return;
    }

    const ctrl = e.ctrlKey || e.metaKey;
    if (ctrl && e.key.toLowerCase() === 'z') {
      e.preventDefault();
      if (e.shiftKey) redo();
      else undo();
      return;
    }
    if (ctrl && e.key.toLowerCase() === 'y') {
      e.preventDefault();
      redo();
      return;
    }
    if (ctrl && e.key === '0') {
      e.preventDefault();
      fitToContent();
      return;
    }

    if (ctrl && e.key.toLowerCase() === 'd' && selectedIds.size > 0) {
      e.preventDefault();
      duplicateSelection();
      return;
    }

    if ((e.key === 'Delete' || e.key === 'Backspace') && selectedIds.size > 0) {
      e.preventDefault();
      deleteSelection();
      return;
    }

    if (e.key === 'Escape') {
      selectedIds.clear();
      setPopover(null);
      scheduleRender();
      return;
    }

    if (!ctrl && !e.altKey) {
      const k = e.key.toLowerCase();
      if (k === 'v') setTool('select');
      else if (k === 'p') setTool('pen');
      else if (k === 'h') setTool('highlighter');
      else if (k === 'e') setTool('eraser');
      else if (k === 's') setTool('shape');
      else if (k === 't') setTool('text');
    }
  };

  const onKeyUp = (e) => {
    if (e.code === 'Space') {
      isSpaceDown = false;
      if (!isPanning) root.dataset.panning = '';
    }
  };

  window.addEventListener('keydown', onKeyDown);
  window.addEventListener('keyup', onKeyUp);

  /* ---------- Rendering ---------- */

  function resizeCanvas() {
    const rect = root.getBoundingClientRect();
    if (rect.width < 2 || rect.height < 2) return;
    viewWidth = rect.width;
    viewHeight = rect.height;
    root.classList.toggle('is-compact', viewWidth < 940);
    root.classList.toggle('is-narrow', viewWidth < 680);
    dpr = window.devicePixelRatio || 1;
    canvas.width = Math.round(viewWidth * dpr);
    canvas.height = Math.round(viewHeight * dpr);
    scheduleRender();
  }

  const resizeObserver = new ResizeObserver(() => resizeCanvas());
  resizeObserver.observe(root);
  window.addEventListener('resize', resizeCanvas);

  function scheduleRender() {
    if (destroyed || rafId) return;
    rafId = requestAnimationFrame(() => {
      rafId = 0;
      if (!destroyed) render();
    });
  }

  function render() {
    const curDpr = window.devicePixelRatio || 1;
    if (curDpr !== dpr && viewWidth >= 2 && viewHeight >= 2) {
      dpr = curDpr;
      canvas.width = Math.round(viewWidth * dpr);
      canvas.height = Math.round(viewHeight * dpr);
    }
    ctx2d.save();
    ctx2d.setTransform(dpr, 0, 0, dpr, 0, 0);

    drawBackgroundPattern(ctx2d, viewWidth, viewHeight, state.viewport, state.background, theme);

    // World space
    ctx2d.translate(state.viewport.x, state.viewport.y);
    ctx2d.scale(state.viewport.zoom, state.viewport.zoom);

    for (const st of state.strokes) {
      const ghost = hoveredEraseIds.has(st.id) ? 0.22 : 1;
      drawStroke(ctx2d, st, theme, ghost);
    }
    if (activeDraftStroke) {
      drawStroke(ctx2d, activeDraftStroke, theme, 1);
    }

    for (const sh of state.shapes) {
      if (activeTextEditor && activeTextEditor.shape.id === sh.id) continue;
      const ghost = hoveredEraseIds.has(sh.id) ? 0.22 : 1;
      drawShape(ctx2d, sh, theme, ghost);
    }
    if (activeDraftShape) {
      drawShape(ctx2d, activeDraftShape, theme, 0.9);
    }

    const tc = getThemeColors(theme);

    // Selection overlay
    const selBox = getSelectionBBox();
    if (selBox) {
      const pad = 6 / state.viewport.zoom;
      ctx2d.save();
      ctx2d.strokeStyle = tc.accent;
      ctx2d.lineWidth = 1.5 / state.viewport.zoom;
      ctx2d.setLineDash([6 / state.viewport.zoom, 4 / state.viewport.zoom]);
      drawRoundedRectPath(ctx2d, selBox.x - pad, selBox.y - pad, selBox.w + pad * 2, selBox.h + pad * 2, 8 / state.viewport.zoom);
      ctx2d.stroke();
      ctx2d.setLineDash([]);

      // Resize handles when single shape selected
      const single = getSingleSelectedShape();
      if (single) {
        const isCoarse = window.matchMedia?.('(pointer: coarse)')?.matches || activePointerType === 'touch';
        const baseR = (isCoarse ? 7 : 5.5) / state.viewport.zoom;
        const activeHandleId = dragMode === 'resize' ? resizeInfo?.handle : null;
        for (const h of getShapeResizeHandles(single)) {
          const isActiveH = activeHandleId === h.id;
          const hr = isActiveH ? (baseR * 1.28) : baseR;
          ctx2d.beginPath();
          ctx2d.arc(h.x, h.y, hr, 0, Math.PI * 2);
          ctx2d.fillStyle = isActiveH ? tc.accent : tc.paper;
          ctx2d.shadowColor = 'rgba(16, 46, 52, 0.20)';
          ctx2d.shadowBlur = 4 / state.viewport.zoom;
          ctx2d.fill();
          ctx2d.shadowBlur = 0;
          ctx2d.lineWidth = (isActiveH ? 2 : 1.8) / state.viewport.zoom;
          ctx2d.strokeStyle = isActiveH ? '#FFFFFF' : tc.accent;
          ctx2d.stroke();
        }
        if (dragMode === 'resize' && resizeInfo?.moved) {
          let label = '';
          if (single.kind === 'line' || single.kind === 'arrow') {
            label = `${Math.round(Math.hypot(single.x2 - single.x1, single.y2 - single.y1))}`;
          } else if (single.kind === 'text') {
            label = `${Math.round(single.fontSize || 16)}pt`;
          } else {
            label = `${Math.round(Math.abs(single.w))} × ${Math.round(Math.abs(single.h))}`;
          }
          ctx2d.save();
          const bFont = 11 / state.viewport.zoom;
          ctx2d.font = `600 ${bFont}px ${CANVAS_FONT_SANS}`;
          const tw = ctx2d.measureText(label).width;
          const bw = tw + 12 / state.viewport.zoom;
          const bh = 20 / state.viewport.zoom;
          const bx = selBox.x + selBox.w * 0.5 - bw * 0.5;
          const by = selBox.y + selBox.h + 10 / state.viewport.zoom;
          drawRoundedRectPath(ctx2d, bx, by, bw, bh, 999 / state.viewport.zoom);
          ctx2d.fillStyle = 'rgba(22, 42, 46, 0.82)';
          ctx2d.fill();
          ctx2d.fillStyle = '#FFFFFF';
          ctx2d.textAlign = 'center';
          ctx2d.textBaseline = 'middle';
          ctx2d.fillText(label, bx + bw * 0.5, by + bh * 0.5);
          ctx2d.restore();
        }
      }
      ctx2d.restore();
    }

    // Marquee overlay
    if (marqueeRect) {
      const mx = Math.min(marqueeRect.x1, marqueeRect.x2);
      const my = Math.min(marqueeRect.y1, marqueeRect.y2);
      const mw = Math.abs(marqueeRect.x2 - marqueeRect.x1);
      const mh = Math.abs(marqueeRect.y2 - marqueeRect.y1);
      ctx2d.save();
      drawRoundedRectPath(ctx2d, mx, my, mw, mh, 8 / state.viewport.zoom);
      ctx2d.fillStyle = tc.accentFill;
      ctx2d.fill();
      ctx2d.strokeStyle = tc.accent;
      ctx2d.lineWidth = 1.25 / state.viewport.zoom;
      ctx2d.stroke();
      ctx2d.restore();
    }

    ctx2d.restore();
    updateSelectionPillUI();
  }

  /* ---------- Export PNG / SVG / Snapshot ---------- */

  function getExportFrame() {
    const bounds = computeContentBounds();
    const pad = 44;
    if (!bounds) {
      return { x: 0, y: 0, w: 640, h: 400, empty: true };
    }
    const w = Math.max(320, Math.ceil(bounds.w + pad * 2));
    const h = Math.max(220, Math.ceil(bounds.h + pad * 2));
    const cx = bounds.x + bounds.w / 2;
    const cy = bounds.y + bounds.h / 2;
    return { x: cx - w / 2, y: cy - h / 2, w, h, empty: false };
  }

  async function renderToPng(maxDim = 2400, rounded = false, forceLight = false) {
    commitTextEditor();
    const renderTheme = forceLight ? 'light' : theme;
    const frame = getExportFrame();
    let scale = 2;
    if (Math.max(frame.w, frame.h) * scale > maxDim) {
      scale = maxDim / Math.max(frame.w, frame.h);
    }
    const off = document.createElement('canvas');
    off.width = Math.max(1, Math.round(frame.w * scale));
    off.height = Math.max(1, Math.round(frame.h * scale));
    const octx = off.getContext('2d');
    const tc = getThemeColors(renderTheme);

    octx.save();
    octx.scale(scale, scale);

    if (rounded) {
      drawRoundedRectPath(octx, 0.5, 0.5, frame.w - 1, frame.h - 1, 18);
      octx.save();
      octx.clip();
    }

    drawBackgroundPattern(octx, frame.w, frame.h, { x: -frame.x, y: -frame.y, zoom: 1 }, forceLight ? 'blank' : state.background, renderTheme);

    octx.translate(-frame.x, -frame.y);
    for (const st of state.strokes) drawStroke(octx, st, renderTheme, 1);
    for (const sh of state.shapes) drawShape(octx, sh, renderTheme, 1);

    if (frame.empty) {
      octx.fillStyle = tc.textMuted;
      octx.font = `15px ${CANVAS_FONT_SANS}`;
      octx.textAlign = 'center';
      octx.textBaseline = 'middle';
      octx.fillText('空白涂鸦画板', frame.x + frame.w / 2, frame.y + frame.h / 2);
    }

    if (rounded) {
      octx.restore();
      drawRoundedRectPath(octx, 0.5, 0.5, frame.w - 1, frame.h - 1, 18);
      octx.strokeStyle = tc.border;
      octx.lineWidth = 1;
      octx.stroke();
    }

    octx.restore();
    return off.toDataURL('image/png');
  }

  async function exportPNG() {
    return renderToPng(2400, false);
  }

  async function captureSnapshot() {
    return renderToPng(1200, true);
  }

  async function exportSVG() {
    commitTextEditor();
    const frame = getExportFrame();
    const tc = getThemeColors(theme);
    const parts = [];
    parts.push(
      `<svg xmlns="http://www.w3.org/2000/svg" width="${Math.round(frame.w)}" height="${Math.round(frame.h)}" viewBox="0 0 ${round1(frame.w)} ${round1(frame.h)}">`
    );
    parts.push('<defs>');
    if (state.background === 'dot') {
      parts.push(
        `<pattern id="rnDot" width="${GRID_STEP}" height="${GRID_STEP}" patternUnits="userSpaceOnUse"><circle cx="${GRID_STEP / 2}" cy="${GRID_STEP / 2}" r="1.15" fill="${tc.dot}"/></pattern>`
      );
    } else if (state.background === 'grid') {
      parts.push(
        `<pattern id="rnGrid" width="${GRID_STEP}" height="${GRID_STEP}" patternUnits="userSpaceOnUse"><path d="M ${GRID_STEP} 0 L 0 0 0 ${GRID_STEP}" fill="none" stroke="${tc.gridMinor}" stroke-width="1"/></pattern>`
      );
    }
    parts.push('</defs>');

    // Warm rounded background
    parts.push(`<rect x="0" y="0" width="${round1(frame.w)}" height="${round1(frame.h)}" rx="18" fill="${tc.paper}"/>`);
    if (state.background === 'dot') {
      parts.push(`<rect x="0" y="0" width="${round1(frame.w)}" height="${round1(frame.h)}" rx="18" fill="url(#rnDot)"/>`);
    } else if (state.background === 'grid') {
      parts.push(`<rect x="0" y="0" width="${round1(frame.w)}" height="${round1(frame.h)}" rx="18" fill="url(#rnGrid)"/>`);
    }

    parts.push(`<g transform="translate(${round1(-frame.x)}, ${round1(-frame.y)})">`);

    for (const st of state.strokes) {
      const color = resolveColor(st.color, theme);
      const pts = st.points;
      if (!pts.length) continue;
      if (st.tool === 'highlighter') {
