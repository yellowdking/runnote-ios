      metrics: rootMetrics,
      totalChildren: rootChildrenAll.length,
      hiddenDescendantCount: rootNode.collapsed ? countDescendants(rootNode.id) : 0,
      visibleChildren: [],
      subtreeH: rootMetrics.h,
      x: round1(-rootMetrics.w / 2),
      y: round1(-rootMetrics.h / 2),
      cx: 0,
      cy: 0,
    };
    layoutMap.set(rootNode.id, rootInfo);

    // Split level-1 branches by layout mode
    const rightGroup = [];
    const leftGroup = [];
    const splitIdx = state.layout === 'balanced' ? Math.ceil(rootVisible.length / 2) : rootVisible.length;

    rootVisible.forEach((child, idx) => {
      const side = idx < splitIdx ? 'right' : 'left';
      const defaultColor = child.color || AUTO_BRANCH_CYCLE[idx % AUTO_BRANCH_CYCLE.length];
      const info = buildSubtree(child, 1, side, defaultColor);
      rootInfo.visibleChildren.push(info);
      if (side === 'right') rightGroup.push(info);
      else leftGroup.push(info);
    });

    function placeChildrenOf(parentInfo, group, side) {
      if (group.length === 0) return;
      const isRoot = parentInfo.depth === 0;
      const hGap = isRoot ? H_GAP_ROOT : H_GAP_DEEP;
      const vGap = isRoot ? V_GAP_TOP : V_GAP_DEEP;
      const totalH = group.reduce((acc, g) => acc + g.subtreeH, 0) + (group.length - 1) * vGap;
      let cursorY = parentInfo.cy - totalH / 2;

      for (const ch of group) {
        const cy = cursorY + ch.subtreeH / 2;
        const x =
          side === 'right'
            ? parentInfo.x + parentInfo.w + hGap
            : parentInfo.x - hGap - ch.w;
        ch.x = round1(x);
        ch.y = round1(cy - ch.h / 2);
        ch.cx = round1(ch.x + ch.w / 2);
        ch.cy = round1(cy);

        // Edge geometry (organic tapered curved cubic Bezier)
        const dir = side === 'right' ? 1 : -1;
        const x0 = isRoot ? (side === 'right' ? parentInfo.x + parentInfo.w - 4 : parentInfo.x + 4) : (side === 'right' ? parentInfo.x + parentInfo.w : parentInfo.x);
        const y0 = parentInfo.cy;
        const x3 = side === 'right' ? ch.x : ch.x + ch.w;
        const y3 = ch.cy;
        const dx = Math.abs(x3 - x0);
        const cx1 = x0 + dir * dx * 0.46;
        const cy1 = y0;
        const cx2 = x3 - dir * dx * 0.46;
        const cy2 = y3;
        const rStart = isRoot ? 2.6 : 1.65;
        const rEnd = isRoot ? 1.15 : 0.85;
        const tapered = buildTaperedBezierPath(x0, y0, cx1, cy1, cx2, cy2, x3, y3, rStart, rEnd);

        edgesList.push({
          parentId: parentInfo.id,
          childId: ch.id,
          d: tapered.d,
          poly: tapered.poly,
          colorId: ch.colorId,
          depth: parentInfo.depth,
        });

        placeChildrenOf(ch, ch.visibleChildren, side);
        cursorY += ch.subtreeH + vGap;
      }
    }

    placeChildrenOf(rootInfo, rightGroup, 'right');
    placeChildrenOf(rootInfo, leftGroup, 'left');
  }

  /* ---------- Rendering SVG + HTML ---------- */

  function applyViewportTransform() {
    const t = `translate(${round1(state.viewport.x)}, ${round1(state.viewport.y)}) scale(${state.viewport.zoom})`;
    svgTransformG.setAttribute('transform', t);
    worldLayer.style.transform = `translate(${round1(state.viewport.x)}px, ${round1(state.viewport.y)}px) scale(${state.viewport.zoom})`;
    updateToolbarUI();
  }

  function rebuildAndRender() {
    computeLayout();

    // Render SVG tapered Bezier branches
    svgBranchesG.innerHTML = '';
    for (const edge of edgesList) {
      const path = document.createElementNS('http://www.w3.org/2000/svg', 'path');
      path.setAttribute('d', edge.d);
      path.setAttribute('fill', resolveBranchColor(edge.colorId, theme));
      path.setAttribute('opacity', edge.depth === 0 ? '0.88' : '0.72');
      svgBranchesG.appendChild(path);
    }

    // Render HTML pill nodes
    worldLayer.innerHTML = '';
    for (const info of layoutMap.values()) {
      const el = document.createElement('div');
      const depthClass = info.depth === 0 ? 'is-root' : info.depth === 1 ? 'is-depth-1' : 'is-depth-2';
      el.className = `rn-mm-node ${depthClass}`;
      if (info.id === selectedId) el.classList.add('is-selected');
      el.dataset.nodeId = info.id;
      el.style.left = `${info.x}px`;
      el.style.top = `${info.y}px`;
      el.style.width = `${info.w}px`;
      el.style.height = `${info.h}px`;

      const branchColor = resolveBranchColor(info.colorId, theme);
      el.style.setProperty('--node-color', branchColor);
      if (info.depth === 0 && info.node.color) {
        el.style.background = branchColor;
      } else if (info.depth === 1) {
        el.style.setProperty('--node-border', hexToRgba(branchColor, theme === 'dark' ? 0.52 : 0.42));
      } else if (info.depth >= 2) {
        el.style.setProperty('--node-border', hexToRgba(branchColor, theme === 'dark' ? 0.34 : 0.25));
      }

      if (info.depth >= 1) {
        const dot = document.createElement('span');
        dot.className = 'rn-mm-accent-dot';
        dot.style.background = branchColor;
        el.appendChild(dot);
      }

      if (editingId === info.id) {
        const ta = document.createElement('textarea');
        ta.className = 'rn-mm-edit-input';
        ta.value = info.node.text;
        ta.rows = Math.max(1, info.metrics.lines.length);
        ta.addEventListener('pointerdown', (e) => e.stopPropagation());
        ta.addEventListener('keydown', (e) => {
          if (e.key === 'Enter' && !e.shiftKey) {
            e.preventDefault();
            e.stopPropagation();
            commitInlineEdit(ta.value);
          } else if (e.key === 'Escape') {
            e.preventDefault();
            e.stopPropagation();
            cancelInlineEdit();
          } else if (e.key === 'Tab') {
            e.preventDefault();
            e.stopPropagation();
            commitInlineEdit(ta.value);
            addChildNode(info.id);
          } else {
            e.stopPropagation();
          }
        });
        ta.addEventListener('blur', () => {
          if (editingId === info.id) {
            commitInlineEdit(ta.value);
          }
        });
        el.appendChild(ta);
        requestAnimationFrame(() => {
          ta.focus();
          ta.select();
        });
      } else {
        const label = document.createElement('span');
        label.className = 'rn-mm-label';
        label.textContent = info.node.text || '新主题';
        el.appendChild(label);
      }

      // Collapse / Expand pill badge
      if (info.totalChildren > 0 && info.depth >= 1) {
        const cBtn = document.createElement('button');
        cBtn.type = 'button';
        cBtn.className = `rn-mm-collapse-btn ${info.side === 'left' ? 'is-left' : 'is-right'} ${info.node.collapsed ? 'is-collapsed' : ''}`;
        cBtn.title = info.node.collapsed ? `展开 (${info.hiddenDescendantCount} 个节点)` : '收起分支';
        cBtn.textContent = info.node.collapsed ? `+${info.hiddenDescendantCount}` : '−';
        cBtn.addEventListener('pointerdown', (e) => e.stopPropagation());
        cBtn.addEventListener('click', (e) => {
          e.stopPropagation();
          info.node.collapsed = !info.node.collapsed;
          pushHistory(true);
          rebuildAndRender();
        });
        el.appendChild(cBtn);
      }

      // Node pointer interactions (select, double-click edit, drag-to-reparent)
      el.addEventListener('pointerdown', (e) => onNodePointerDown(e, info));
      el.addEventListener('dblclick', (e) => {
        e.stopPropagation();
        startInlineEdit(info.id);
      });

      worldLayer.appendChild(el);
    }

    applyViewportTransform();
  }

  /* ---------- Editing & Tree Mutations ---------- */

  function selectNode(id, focusStage = true) {
    if (!state.nodes[id]) return;
    selectedId = id;
    worldLayer.querySelectorAll('.rn-mm-node').forEach((el) => {
      el.classList.toggle('is-selected', el.dataset.nodeId === selectedId);
    });
    updateToolbarUI();
    if (focusStage && !editingId) {
      stage.focus({ preventScroll: true });
    }
  }

  function startInlineEdit(id) {
    if (!state.nodes[id]) return;
    selectedId = id;
    editingId = id;
    editingPrevText = state.nodes[id].text;
    setPopover(null);
    rebuildAndRender();
  }

  function commitInlineEdit(newText) {
    if (!editingId) return;
    const id = editingId;
    editingId = null;
    const node = state.nodes[id];
    if (node) {
      const cleaned = String(newText ?? '').trim();
      const finalText = cleaned || editingPrevText || '新主题';
      const changed = finalText !== editingPrevText;
      node.text = finalText;
      if (changed) pushHistory(true);
    }
    rebuildAndRender();
    stage.focus({ preventScroll: true });
  }

  function cancelInlineEdit() {
    if (!editingId) return;
    const node = state.nodes[editingId];
    if (node) node.text = editingPrevText;
    editingId = null;
    rebuildAndRender();
    stage.focus({ preventScroll: true });
  }

  function addChildNode(parentId) {
    const parent = state.nodes[parentId];
    if (!parent) return;
    parent.collapsed = false;
    const kids = getChildren(parentId);
    const id = uid('n');
    const isTop = parentId === state.rootId;
    state.nodes[id] = {
      id,
      parentId,
      text: isTop ? '新分支' : '子主题',
      color: null,
      collapsed: false,
      order: kids.length,
    };
    selectedId = id;
    pushHistory(true);
    startInlineEdit(id);
  }

  function addSiblingNode(nodeId) {
    const node = state.nodes[nodeId];
    if (!node) return;
    if (!node.parentId || nodeId === state.rootId) {
      addChildNode(state.rootId);
      return;
    }
    const parentId = node.parentId;
    const siblings = getChildren(parentId);
    const idx = siblings.findIndex((s) => s.id === nodeId);
    const id = uid('n');
    const newNode = {
      id,
      parentId,
      text: parentId === state.rootId ? '新分支' : '同级主题',
      color: null,
      collapsed: false,
      order: idx + 1,
    };
    siblings.splice(idx + 1, 0, newNode);
    siblings.forEach((s, i) => { s.order = i; });
    state.nodes[id] = newNode;
    selectedId = id;
    pushHistory(true);
    startInlineEdit(id);
  }

  function deleteSelectedSubtree() {
    if (!selectedId || selectedId === state.rootId) {
      ctx.onNotify?.('根节点不可删除', 'info');
      return;
    }
    const target = state.nodes[selectedId];
    if (!target) return;
    const parentId = target.parentId || state.rootId;
    const siblings = getChildren(parentId);
    const idx = siblings.findIndex((s) => s.id === selectedId);

    // Collect full subtree
    const toDelete = new Set();
    const stack = [selectedId];
    while (stack.length) {
      const cur = stack.pop();
      toDelete.add(cur);
      for (const n of Object.values(state.nodes)) {
        if (n.parentId === cur) stack.push(n.id);
      }
    }
    for (const id of toDelete) {
      delete state.nodes[id];
    }
    reindexChildren(parentId);

    // Pick next sensible selection
    const remaining = getChildren(parentId);
    if (remaining.length > 0) {
      selectedId = remaining[Math.min(idx, remaining.length - 1)].id;
    } else {
      selectedId = parentId;
    }

    pushHistory(true);
    rebuildAndRender();
    stage.focus({ preventScroll: true });
  }

  /* ---------- Drag-to-Reparent ---------- */

  function screenToWorld(clientX, clientY) {
    const rect = stage.getBoundingClientRect();
    return {
      x: (clientX - rect.left - state.viewport.x) / state.viewport.zoom,
      y: (clientY - rect.top - state.viewport.y) / state.viewport.zoom,
      sx: clientX - rect.left,
      sy: clientY - rect.top,
    };
  }

  function onNodePointerDown(e, info) {
    if (e.button !== 0 || editingId === info.id) return;
    e.stopPropagation();
    setPopover(null);
    selectNode(info.id, true);

    if (info.id === state.rootId) return; // Root cannot be reparented

    dragNode = {
      id: info.id,
      startClientX: e.clientX,
      startClientY: e.clientY,
      active: false,
      ghostEl: null,
      dropTargetId: null,
    };
  }

  function findDropTarget(wx, wy, draggedId) {
    let bestId = null;
    let bestDist = Infinity;
    for (const info of layoutMap.values()) {
      if (info.id === draggedId) continue;
      if (isDescendant(info.id, draggedId)) continue;
      // Hit test with generous padding around node pill
      const pad = 16;
      if (wx >= info.x - pad && wx <= info.x + info.w + pad && wy >= info.y - pad && wy <= info.y + info.h + pad) {
        const d = Math.hypot(wx - info.cx, wy - info.cy);
        if (d < bestDist) {
          bestDist = d;
          bestId = info.id;
        }
      }
    }
    return bestId;
  }

  function renderDropPreview(targetId, wx, wy) {
    svgPreviewG.innerHTML = '';
    worldLayer.querySelectorAll('.rn-mm-node.is-drop-target').forEach((el) => el.classList.remove('is-drop-target'));
    if (!targetId) return;

    const targetEl = worldLayer.querySelector(`.rn-mm-node[data-node-id="${CSS.escape(targetId)}"]`);
    if (targetEl) targetEl.classList.add('is-drop-target');

    const tInfo = layoutMap.get(targetId);
    if (!tInfo) return;
    const toRight = wx >= tInfo.cx;
    const x0 = toRight ? tInfo.x + tInfo.w : tInfo.x;
    const y0 = tInfo.cy;
    const dx = Math.max(36, Math.abs(wx - x0) * 0.5);
    const dir = toRight ? 1 : -1;
    const d = `M ${round1(x0)} ${round1(y0)} C ${round1(x0 + dir * dx)} ${round1(y0)}, ${round1(wx - dir * dx)} ${round1(wy)}, ${round1(wx)} ${round1(wy)}`;

    const accent = theme === 'dark' ? '#6BB39B' : '#4B8B78';
    const glow = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    glow.setAttribute('d', d);
    glow.setAttribute('fill', 'none');
    glow.setAttribute('stroke', accent);
    glow.setAttribute('stroke-width', '5');
    glow.setAttribute('stroke-linecap', 'round');
    glow.setAttribute('opacity', '0.24');

    const arc = document.createElementNS('http://www.w3.org/2000/svg', 'path');
    arc.setAttribute('d', d);
    arc.setAttribute('fill', 'none');
    arc.setAttribute('stroke', accent);
    arc.setAttribute('stroke-width', '2.2');
    arc.setAttribute('stroke-dasharray', '6 5');
    arc.setAttribute('stroke-linecap', 'round');

    svgPreviewG.appendChild(glow);
    svgPreviewG.appendChild(arc);
  }

  function cleanupDrag() {
    if (!dragNode) return;
    if (dragNode.ghostEl) dragNode.ghostEl.remove();
    worldLayer.querySelectorAll('.is-dragging-src, .is-drop-target').forEach((el) => {
      el.classList.remove('is-dragging-src', 'is-drop-target');
    });
    svgPreviewG.innerHTML = '';
    dragNode = null;
  }

  /* ---------- Stage Panning, Zooming & Global Pointer ---------- */

  stage.addEventListener('pointerdown', (e) => {
    if (e.button !== 0 && e.button !== 1) return;
    setPopover(null);
    if (editingId) {
      const input = worldLayer.querySelector('.rn-mm-edit-input');
      commitInlineEdit(input ? input.value : editingPrevText);
    }
    stage.focus({ preventScroll: true });
    isPanning = true;
    stage.classList.add('is-panning');
    panStart = {
      x: e.clientX,
      y: e.clientY,
      vx: state.viewport.x,
      vy: state.viewport.y,
    };
  });

  const onWindowPointerMove = (e) => {
    if (isPanning && panStart) {
      state.viewport.x = round1(panStart.vx + (e.clientX - panStart.x));
      state.viewport.y = round1(panStart.vy + (e.clientY - panStart.y));
      applyViewportTransform();
      return;
    }

    if (dragNode) {
      const dist = Math.hypot(e.clientX - dragNode.startClientX, e.clientY - dragNode.startClientY);
      if (!dragNode.active && dist >= 7) {
        dragNode.active = true;
        const srcEl = worldLayer.querySelector(`.rn-mm-node[data-node-id="${CSS.escape(dragNode.id)}"]`);
        if (srcEl) srcEl.classList.add('is-dragging-src');
        const ghost = document.createElement('div');
        ghost.className = 'rn-mm-drag-ghost';
        ghost.textContent = state.nodes[dragNode.id]?.text || '';
        root.appendChild(ghost);
        dragNode.ghostEl = ghost;
      }

      if (dragNode.active) {
        const pt = screenToWorld(e.clientX, e.clientY);
        dragNode.ghostEl.style.left = `${pt.sx}px`;
        dragNode.ghostEl.style.top = `${pt.sy}px`;
        const targetId = findDropTarget(pt.x, pt.y, dragNode.id);
        dragNode.dropTargetId = targetId;
        renderDropPreview(targetId, pt.x, pt.y);
      }
    }
  };

  const onWindowPointerUp = () => {
    if (isPanning) {
      isPanning = false;
      panStart = null;
      stage.classList.remove('is-panning');
    }

    if (dragNode) {
      const { id, active, dropTargetId } = dragNode;
      cleanupDrag();
      if (active && dropTargetId && state.nodes[id] && state.nodes[dropTargetId]) {
        const node = state.nodes[id];
        if (node.parentId !== dropTargetId && !isDescendant(dropTargetId, id)) {
          const oldParent = node.parentId;
          node.parentId = dropTargetId;
          state.nodes[dropTargetId].collapsed = false;
          node.order = getChildren(dropTargetId).length;
          if (oldParent) reindexChildren(oldParent);
          reindexChildren(dropTargetId);
          selectedId = id;
          pushHistory(true);
          rebuildAndRender();
        }
      }
    }
  };

  window.addEventListener('pointermove', onWindowPointerMove);
  window.addEventListener('pointerup', onWindowPointerUp);

  // Smooth Wheel pan & Ctrl+wheel zoom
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

