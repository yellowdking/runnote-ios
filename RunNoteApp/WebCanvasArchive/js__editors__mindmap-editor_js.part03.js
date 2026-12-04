  stage.addEventListener(
    'wheel',
    (e) => {
      e.preventDefault();
      const rect = stage.getBoundingClientRect();
      const sx = e.clientX - rect.left;
      const sy = e.clientY - rect.top;
      if (e.ctrlKey || e.metaKey) {
        const factor = Math.exp(-e.deltaY * 0.0018);
        zoomAround(state.viewport.zoom * factor, sx, sy);
      } else {
        state.viewport.x = round1(state.viewport.x - e.deltaX);
        state.viewport.y = round1(state.viewport.y - e.deltaY);
        applyViewportTransform();
      }
    },
    { passive: false }
  );

  function zoomAround(newZoom, sx, sy) {
    const clamped = clamp(newZoom, MIN_ZOOM, MAX_ZOOM);
    const ratio = clamped / state.viewport.zoom;
    state.viewport.x = round1(sx - (sx - state.viewport.x) * ratio);
    state.viewport.y = round1(sy - (sy - state.viewport.y) * ratio);
    state.viewport.zoom = round2(clamped);
    applyViewportTransform();
  }

  function zoomBy(factor) {
    const rect = stage.getBoundingClientRect();
    zoomAround(state.viewport.zoom * factor, rect.width / 2, rect.height / 2);
  }

  function centerOnRoot() {
    const rect = stage.getBoundingClientRect();
    state.viewport.x = round1(rect.width / 2);
    state.viewport.y = round1((rect.height - 40) / 2);
    applyViewportTransform();
  }

  function computeGraphBounds() {
    let minX = Infinity;
    let minY = Infinity;
    let maxX = -Infinity;
    let maxY = -Infinity;
    for (const info of layoutMap.values()) {
      minX = Math.min(minX, info.x);
      minY = Math.min(minY, info.y);
      maxX = Math.max(maxX, info.x + info.w);
      maxY = Math.max(maxY, info.y + info.h);
    }
    if (!Number.isFinite(minX)) return { x: -100, y: -60, w: 200, h: 120 };
    return { x: minX, y: minY, w: maxX - minX, h: maxY - minY };
  }

  function fitToView() {
    const rect = stage.getBoundingClientRect();
    if (rect.width < 10 || rect.height < 10) return;
    const bounds = computeGraphBounds();
    const padX = 64;
    const padY = 72;
    const availW = Math.max(120, rect.width - padX * 2);
    const availH = Math.max(120, rect.height - padY * 2 - 40);
    const zoom = clamp(Math.min(availW / Math.max(1, bounds.w), availH / Math.max(1, bounds.h), 1.15), MIN_ZOOM, MAX_ZOOM);
    state.viewport.zoom = round2(zoom);
    state.viewport.x = round1(rect.width / 2 - (bounds.x + bounds.w / 2) * state.viewport.zoom);
    state.viewport.y = round1((rect.height - 32) / 2 - (bounds.y + bounds.h / 2) * state.viewport.zoom);
    applyViewportTransform();
  }

  /* ---------- Fast Keyboard Flow ---------- */

  function navigateArrow(key) {
    const cur = layoutMap.get(selectedId);
    if (!cur) return;

    if (key === 'ArrowUp' || key === 'ArrowDown') {
      const dir = key === 'ArrowUp' ? -1 : 1;
      if (cur.depth === 0) return;
      const parent = layoutMap.get(cur.node.parentId);
      if (!parent) return;
      const sameSideSiblings = parent.visibleChildren.filter((c) => c.side === cur.side);
      const idx = sameSideSiblings.findIndex((c) => c.id === cur.id);
      if (idx >= 0 && idx + dir >= 0 && idx + dir < sameSideSiblings.length) {
        selectNode(sameSideSiblings[idx + dir].id);
        return;
      }
      // Fallback: nearest visible node on same side above/below
      let best = null;
      let bestScore = Infinity;
      for (const cand of layoutMap.values()) {
        if (cand.id === cur.id || cand.depth === 0 || cand.side !== cur.side) continue;
        const dy = (cand.cy - cur.cy) * dir;
        if (dy <= 4) continue;
        const score = dy + Math.abs(cand.cx - cur.cx) * 1.4;
        if (score < bestScore) {
          bestScore = score;
          best = cand;
        }
      }
      if (best) selectNode(best.id);
      return;
    }

    if (key === 'ArrowRight' || key === 'ArrowLeft') {
      const goRight = key === 'ArrowRight';
      if (cur.depth === 0) {
        const targetSide = goRight ? 'right' : 'left';
        const candidates = cur.visibleChildren.filter((c) => c.side === targetSide);
        if (candidates.length > 0) {
          selectNode(candidates[Math.floor(candidates.length / 2)].id);
        }
        return;
      }

      const towardChildren = (cur.side === 'right' && goRight) || (cur.side === 'left' && !goRight);
      if (towardChildren) {
        if (cur.node.collapsed && cur.totalChildren > 0) {
          cur.node.collapsed = false;
          pushHistory(true);
          rebuildAndRender();
          const refreshed = layoutMap.get(cur.id);
          if (refreshed?.visibleChildren.length) selectNode(refreshed.visibleChildren[0].id);
        } else if (cur.visibleChildren.length > 0) {
          selectNode(cur.visibleChildren[0].id);
        }
      } else if (cur.node.parentId) {
        selectNode(cur.node.parentId);
      }
    }
  }

  function isExternalInputFocused() {
    const el = document.activeElement;
    if (!el || el === stage || el === document.body) return false;
    if (root.contains(el) && el.classList.contains('rn-mm-edit-input')) return true;
    const tag = el.tagName;
    return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || el.isContentEditable;
  }

  const onKeyDown = (e) => {
    if (!container.isConnected || destroyed) return;
    if (e.isComposing || e.keyCode === 229) return;
    if (document.querySelector('#modal-root .modal-backdrop, .lightbox-backdrop')) return;
    if (editingId) return;
    if (isExternalInputFocused()) return;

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
      fitToView();
      return;
    }

    // Only intercept non-modifier mindmap keys when focus is inside editor or body
    const focusInEditor = document.activeElement === document.body || root.contains(document.activeElement);
    if (!focusInEditor) return;

    if (e.key === 'Tab') {
      e.preventDefault();
      addChildNode(selectedId);
    } else if (e.key === 'Enter') {
      e.preventDefault();
      addSiblingNode(selectedId);
    } else if (e.key === ' ' || e.key === 'F2') {
      e.preventDefault();
      startInlineEdit(selectedId);
    } else if (e.key === 'Delete' || e.key === 'Backspace') {
      e.preventDefault();
      deleteSelectedSubtree();
    } else if (e.key === 'ArrowUp' || e.key === 'ArrowDown' || e.key === 'ArrowLeft' || e.key === 'ArrowRight') {
      e.preventDefault();
      navigateArrow(e.key);
    } else if (e.key === 'Escape') {
      setPopover(null);
    }
  };

  window.addEventListener('keydown', onKeyDown);

  const onDocClick = (e) => {
    if (!root.contains(e.target)) return;
    if (
      !toolbar.contains(e.target) &&
      !colorPopover.contains(e.target) &&
      !helpPopover.contains(e.target) &&
      !vpPill.contains(e.target)
    ) {
      setPopover(null);
    }
  };
  document.addEventListener('click', onDocClick);

  /* ---------- Exports: SVG, PNG, Markdown, Snapshot ---------- */

  function getExportFrame() {
    computeLayout();
    const bounds = computeGraphBounds();
    const pad = 52;
    const w = Math.max(420, Math.ceil(bounds.w + pad * 2));
    const h = Math.max(280, Math.ceil(bounds.h + pad * 2));
    const cx = bounds.x + bounds.w / 2;
    const cy = bounds.y + bounds.h / 2;
    return { x: cx - w / 2, y: cy - h / 2, w, h };
  }

  async function exportSVG() {
    if (editingId) {
      const input = worldLayer.querySelector('.rn-mm-edit-input');
      commitInlineEdit(input ? input.value : editingPrevText);
    }
    const frame = getExportFrame();
    const isDark = theme === 'dark';
    const paper = isDark ? '#212A26' : '#FCFBF8';
    const card1 = isDark ? '#27322D' : '#FCFBF8';
    const card2 = isDark ? '#26302C' : '#FCFBF8';
    const textPrimary = isDark ? '#E7EFEA' : '#232B27';
    const dotColor = isDark ? 'rgba(220,236,228,0.085)' : 'rgba(45,58,52,0.09)';

    const parts = [];
    parts.push(
      `<svg xmlns="http://www.w3.org/2000/svg" width="${Math.round(frame.w)}" height="${Math.round(frame.h)}" viewBox="0 0 ${round1(frame.w)} ${round1(frame.h)}">`
    );
    parts.push(`<defs>
      <pattern id="mmDot" width="24" height="24" patternUnits="userSpaceOnUse"><circle cx="12" cy="12" r="1" fill="${dotColor}"/></pattern>
      <filter id="mmShadow" x="-15%" y="-15%" width="130%" height="140%"><feDropShadow dx="0" dy="4" stdDeviation="6" flood-color="${isDark ? '#000000' : '#232B27'}" flood-opacity="${isDark ? '0.32' : '0.09'}"/></filter>
    </defs>`);
    parts.push(`<rect x="0" y="0" width="${round1(frame.w)}" height="${round1(frame.h)}" rx="18" fill="${paper}"/>`);
    parts.push(`<rect x="0" y="0" width="${round1(frame.w)}" height="${round1(frame.h)}" rx="18" fill="url(#mmDot)"/>`);
    parts.push(`<g transform="translate(${round1(-frame.x)}, ${round1(-frame.y)})">`);

    // Branches
    for (const edge of edgesList) {
      const col = resolveBranchColor(edge.colorId, theme);
      parts.push(`<path d="${edge.d}" fill="${col}" opacity="${edge.depth === 0 ? '0.88' : '0.72'}"/>`);
    }

    // Nodes
    for (const info of layoutMap.values()) {
      const col = resolveBranchColor(info.colorId, theme);
      const r = info.metrics.radius;
      if (info.depth === 0) {
        const bg = info.node.color ? col : '#4B8B78';
        parts.push(
          `<rect x="${info.x}" y="${info.y}" width="${info.w}" height="${info.h}" rx="${r}" fill="${bg}" filter="url(#mmShadow)"/>`
        );
      } else {
        const bg = info.depth === 1 ? card1 : card2;
        const strokeOp = info.depth === 1 ? (isDark ? 0.55 : 0.45) : (isDark ? 0.35 : 0.25);
        parts.push(
          `<rect x="${info.x}" y="${info.y}" width="${info.w}" height="${info.h}" rx="${r}" fill="${bg}" stroke="${col}" stroke-opacity="${strokeOp}" stroke-width="${info.depth === 1 ? 1.5 : 1}" filter="url(#mmShadow)"/>`
        );
        // Accent dot
        const dotX = info.x + (info.depth === 1 ? 16 : 13);
        parts.push(`<circle cx="${dotX}" cy="${info.cy}" r="3.5" fill="${col}"/>`);
      }

      // Text lines
      const lines = info.metrics.lines;
      const totalTextH = lines.length * info.metrics.lh;
      const startY = info.cy - totalTextH / 2 + info.metrics.fontSize * 0.85;
      const textFill = info.depth === 0 ? '#FCFBF8' : textPrimary;
      const fw = info.depth === 0 ? 600 : info.depth === 1 ? 500 : 400;
      const anchor = info.depth === 0 ? 'middle' : 'start';
      const tx = info.depth === 0 ? info.cx : info.x + (info.depth === 1 ? 26 : 22);
      const tspans = lines
        .map((ln, idx) => `<tspan x="${round1(tx)}" y="${round1(startY + idx * info.metrics.lh)}">${escapeXml(ln)}</tspan>`)
        .join('');
      parts.push(
        `<text fill="${textFill}" font-size="${info.metrics.fontSize}" font-weight="${fw}" text-anchor="${anchor}" font-family="${SVG_FONT_SANS}">${tspans}</text>`
      );

      // Collapsed badge
      if (info.node.collapsed && info.hiddenDescendantCount > 0 && info.depth >= 1) {
        const bx = info.side === 'left' ? info.x - 12 : info.x + info.w - 12;
        const by = info.cy - 10;
        parts.push(`<rect x="${round1(bx)}" y="${round1(by)}" width="24" height="20" rx="10" fill="${col}"/>`);
        parts.push(
          `<text x="${round1(bx + 12)}" y="${round1(info.cy + 4)}" fill="#FCFBF8" font-size="11" font-weight="600" text-anchor="middle" font-family="${SVG_FONT_SANS}">+${info.hiddenDescendantCount}</text>`
        );
      }
    }

    parts.push('</g></svg>');
    return parts.join('');
  }

  async function renderToPng(maxDim = 2400, rounded = false) {
    if (editingId) {
      const input = worldLayer.querySelector('.rn-mm-edit-input');
      commitInlineEdit(input ? input.value : editingPrevText);
    }
    const frame = getExportFrame();
    let scale = 2;
    if (Math.max(frame.w, frame.h) * scale > maxDim) {
      scale = maxDim / Math.max(frame.w, frame.h);
    }

    const off = document.createElement('canvas');
    off.width = Math.max(1, Math.round(frame.w * scale));
    off.height = Math.max(1, Math.round(frame.h * scale));
    const c = off.getContext('2d');
    const isDark = theme === 'dark';
    const paper = isDark ? '#212A26' : '#FCFBF8';
    const card1 = isDark ? '#27322D' : '#FCFBF8';
    const card2 = isDark ? '#26302C' : '#FCFBF8';
    const textPrimary = isDark ? '#E7EFEA' : '#232B27';
    const dotColor = isDark ? 'rgba(220,236,228,0.09)' : 'rgba(45,58,52,0.095)';
    const borderCol = isDark ? 'rgba(220,236,228,0.12)' : 'rgba(45,58,52,0.10)';

    c.save();
    c.scale(scale, scale);

    if (rounded) {
      drawRoundedRectCanvas(c, 0.5, 0.5, frame.w - 1, frame.h - 1, 18);
      c.save();
      c.clip();
    }

    // Background & subtle dots
    c.fillStyle = paper;
    c.fillRect(0, 0, frame.w, frame.h);
    c.fillStyle = dotColor;
    for (let x = 12; x < frame.w; x += 24) {
      for (let y = 12; y < frame.h; y += 24) {
        c.beginPath();
        c.arc(x, y, 1, 0, Math.PI * 2);
        c.fill();
      }
    }

    c.translate(-frame.x, -frame.y);

    // Draw tapered Bezier branches
    for (const edge of edgesList) {
      const col = resolveBranchColor(edge.colorId, theme);
      c.save();
      c.fillStyle = col;
      c.globalAlpha = edge.depth === 0 ? 0.88 : 0.72;
      c.beginPath();
      c.moveTo(edge.poly[0][0], edge.poly[0][1]);
      for (let i = 1; i < edge.poly.length; i++) {
        c.lineTo(edge.poly[i][0], edge.poly[i][1]);
      }
      c.closePath();
      c.fill();
      c.restore();
    }

    // Draw pill nodes
    for (const info of layoutMap.values()) {
      const col = resolveBranchColor(info.colorId, theme);
      c.save();
      c.shadowColor = isDark ? 'rgba(0,0,0,0.34)' : 'rgba(35,43,39,0.09)';
      c.shadowBlur = 12;
      c.shadowOffsetY = 4;

      drawRoundedRectCanvas(c, info.x, info.y, info.w, info.h, info.metrics.radius);
      if (info.depth === 0) {
        c.fillStyle = info.node.color ? col : '#4B8B78';
        c.fill();
      } else {
        c.fillStyle = info.depth === 1 ? card1 : card2;
        c.fill();
        c.shadowColor = 'transparent';
        c.lineWidth = info.depth === 1 ? 1.5 : 1;
        c.strokeStyle = hexToRgba(col, info.depth === 1 ? (isDark ? 0.55 : 0.45) : (isDark ? 0.35 : 0.25));
        c.stroke();
      }
      c.restore();

      if (info.depth >= 1) {
        const dotX = info.x + (info.depth === 1 ? 16 : 13);
        c.beginPath();
        c.arc(dotX, info.cy, 3.5, 0, Math.PI * 2);
        c.fillStyle = col;
        c.fill();
      }

      // Text
      c.save();
      c.font = info.metrics.font;
      c.fillStyle = info.depth === 0 ? '#FCFBF8' : textPrimary;
      c.textBaseline = 'middle';
      c.textAlign = info.depth === 0 ? 'center' : 'left';
      const lines = info.metrics.lines;
      const totalH = lines.length * info.metrics.lh;
      const firstY = info.cy - totalH / 2 + info.metrics.lh / 2;
      const tx = info.depth === 0 ? info.cx : info.x + (info.depth === 1 ? 26 : 22);
      for (let i = 0; i < lines.length; i++) {
        c.fillText(lines[i], tx, firstY + i * info.metrics.lh);
      }
      c.restore();

      // Collapsed count pill
      if (info.node.collapsed && info.hiddenDescendantCount > 0 && info.depth >= 1) {
        const bx = info.side === 'left' ? info.x - 12 : info.x + info.w - 12;
        const by = info.cy - 10;
        drawRoundedRectCanvas(c, bx, by, 24, 20, 10);
        c.fillStyle = col;
        c.fill();
        c.fillStyle = '#FCFBF8';
        c.font = `600 11px ${CANVAS_FONT_SANS}`;
        c.textAlign = 'center';
        c.textBaseline = 'middle';
        c.fillText(`+${info.hiddenDescendantCount}`, bx + 12, info.cy + 0.5);
      }
    }

    if (rounded) {
      c.restore();
      drawRoundedRectCanvas(c, 0.5, 0.5, frame.w - 1, frame.h - 1, 18);
      c.strokeStyle = borderCol;
      c.lineWidth = 1;
      c.stroke();
    }

    c.restore();
    return off.toDataURL('image/png');
  }

  async function exportPNG() {
    return renderToPng(2400, false);
  }

  async function captureSnapshot() {
    return renderToPng(1200, true);
  }

  async function exportMarkdown() {
    if (editingId) {
      const input = worldLayer.querySelector('.rn-mm-edit-input');
      commitInlineEdit(input ? input.value : editingPrevText);
    }
    const lines = [];
    const visited = new Set();

    function walk(nodeId, depth) {
      if (visited.has(nodeId)) return;
      visited.add(nodeId);
      const node = state.nodes[nodeId];
      if (!node) return;
      const cleanText = String(node.text || '').replace(/\r?\n/g, ' ').trim() || '未命名节点';
      if (depth === 0) {
        lines.push(`# ${cleanText}`);
        lines.push('');
      } else if (depth === 1) {
        lines.push(`## ${cleanText}`);
      } else {
        const indent = '  '.repeat(depth - 2);
        lines.push(`${indent}- ${cleanText}`);
      }
      const kids = getChildren(nodeId);
      for (const k of kids) walk(k.id, depth + 1);
      if (depth === 1) lines.push('');
    }

    walk(state.rootId, 0);
    return lines.join('\n').trimEnd() + '\n';
  }

  /* ---------- Public Contract Methods ---------- */

  function getContent() {
    const nodesOut = deepClone(state.nodes);
    if (editingId && nodesOut[editingId]) {
      const liveVal = editingInputEl ? editingInputEl.value : state.nodes[editingId]?.text;
      const cleaned = String(liveVal ?? '').trim();
      nodesOut[editingId].text = cleaned || editingPrevText || '新主题';
    }
    return {
      layout: state.layout,
      viewport: {
        x: round1(state.viewport.x),
        y: round1(state.viewport.y),
        zoom: round2(state.viewport.zoom),
      },
      rootId: state.rootId,
      nodes: nodesOut,
    };
  }

  function setTheme(nextTheme) {
    theme = nextTheme === 'dark' ? 'dark' : 'light';
    root.dataset.theme = theme;
    rebuildAndRender();
  }

  function undo() {
    if (editingId) cancelInlineEdit();
    if (historyIndex > 0) restoreHistory(historyIndex - 1);
  }

  function redo() {
    if (editingId) cancelInlineEdit();
    if (historyIndex < history.length - 1) restoreHistory(historyIndex + 1);
  }

  function destroy() {
    if (editingId) {
      commitInlineEdit(editingInputEl ? editingInputEl.value : editingPrevText, false, false);
    }
    destroyed = true;
    cleanupDrag();
    resizeObserver.disconnect();
    window.removeEventListener('pointermove', onWindowPointerMove);
    window.removeEventListener('pointerup', onWindowPointerUp);
    window.removeEventListener('pointercancel', onWindowPointerCancel);
    window.removeEventListener('blur', onWindowPointerCancel);
    window.removeEventListener('keydown', onKeyDown);
    document.removeEventListener('click', onDocClick);
    container.innerHTML = '';
  }

  const updateCompactLayout = () => {
    const w = root.clientWidth || 0;
    if (w > 0) root.classList.toggle('is-compact', w < 900);
  };

  const resizeObserver = new ResizeObserver(() => {
    updateCompactLayout();
    if (state.viewport.x === 0 && state.viewport.y === 0) {
      fitToView();
    }
  });
  resizeObserver.observe(root);

  // Initialize
  pushHistory(false);
  rebuildAndRender();
  updateCompactLayout();
  requestAnimationFrame(() => {
    if (destroyed) return;
    updateCompactLayout();
    if (state.viewport.x === 0 && state.viewport.y === 0 && state.viewport.zoom === 1) {
      fitToView();
    } else {
      applyViewportTransform();
    }
  });

  return {
    getContent,
    setTheme,
    exportPNG,
    exportSVG,
    exportMarkdown,
    captureSnapshot,
    undo,
    redo,
    destroy,
  };
}
