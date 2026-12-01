  function findSnapPort(worldPt, excludeNodeId) {
    let best = null;
    let bestDist = 36;
    const ports = ['top', 'right', 'bottom', 'left'];
    for (const n of state.nodes) {
      if (n.id === excludeNodeId) continue;
      // Check if cursor is inside or near node card
      const nearCard =
        worldPt.x >= n.x - 22 &&
        worldPt.x <= n.x + NODE_W + 22 &&
        worldPt.y >= n.y - 22 &&
        worldPt.y <= n.y + NODE_H + 22;
      if (!nearCard) continue;
      for (const p of ports) {
        const pt = getPortPoint(n, p);
        const d = Math.hypot(worldPt.x - pt.x, worldPt.y - pt.y);
        if (d < bestDist || (nearCard && !best)) {
          bestDist = d;
          best = { node: n, port: p, pt };
        }
      }
    }
    return best;
  }

  function clearSnapHighlight() {
    nodesLayerEl.querySelectorAll('.is-snap-target').forEach((el) => el.classList.remove('is-snap-target'));
    nodesLayerEl.querySelectorAll('.is-connect-target').forEach((el) => el.classList.remove('is-connect-target'));
  }

  function updateNodeDOMPosition(node) {
    const el = nodesLayerEl.querySelector(`.rn-topo-node[data-node-id="${CSS.escape(node.id)}"]`);
    if (el) {
      el.style.left = `${node.x}px`;
      el.style.top = `${node.y}px`;
    }
  }

  function updateGroupDOMRect(grp) {
    const el = groupsLayerEl.querySelector(`.rn-topo-group[data-group-id="${CSS.escape(grp.id)}"]`);
    if (el) {
      el.style.left = `${grp.x}px`;
      el.style.top = `${grp.y}px`;
      el.style.width = `${grp.w}px`;
      el.style.height = `${grp.h}px`;
    }
  }

  // Pointer Down on Stage
  function onStagePointerDown(e) {
    if (e.button === 1 || (e.button === 0 && spacePressed)) {
      e.preventDefault();
      interaction = {
        kind: 'pan',
        startClientX: e.clientX,
        startClientY: e.clientY,
        startVx: state.viewport.x,
        startVy: state.viewport.y,
      };
      stageEl.classList.add('is-panning');
      return;
    }
    if (e.button !== 0) return;

    root.focus({ preventScroll: true });

    // 1. Port handle -> drag to connect
    const portEl = e.target.closest('.rn-topo-port');
    if (portEl) {
      e.stopPropagation();
      e.preventDefault();
      const fromId = portEl.dataset.nodeId;
      const fromPort = portEl.dataset.port;
      const fromNode = getNodeById(fromId);
      if (!fromNode) return;
      root.classList.add('is-connecting');
      previewPathEl.style.display = '';
      interaction = {
        kind: 'connect',
        fromId,
        fromPort,
        fromPt: getPortPoint(fromNode, fromPort),
        snapTarget: null,
      };
      return;
    }

    // 2. Link hit path or badge
    const linkTarget = e.target.closest('[data-link-id]');
    if (linkTarget) {
      e.stopPropagation();
      const linkId = linkTarget.dataset.linkId;
      setSelection({ kind: 'link', id: linkId }, false);
      return;
    }

    // 3. Device node card
    const nodeEl = e.target.closest('.rn-topo-node');
    if (nodeEl) {
      e.stopPropagation();
      const nodeId = nodeEl.dataset.nodeId;
      const node = getNodeById(nodeId);
      if (!node) return;

      if (tool === 'connect') {
        if (!pendingConnectFrom) {
          pendingConnectFrom = nodeId;
          renderNodes();
          // Also allow dragging directly in connect mode
          const wp = screenToWorld(e.clientX, e.clientY);
          const ports = ['top', 'right', 'bottom', 'left'];
          let bestP = 'right';
          let bestD = Infinity;
          for (const p of ports) {
            const pt = getPortPoint(node, p);
            const d = Math.hypot(wp.x - pt.x, wp.y - pt.y);
            if (d < bestD) { bestD = d; bestP = p; }
          }
          interaction = {
            kind: 'connect-maybe-drag',
            fromId: nodeId,
            fromPort: bestP,
            fromPt: getPortPoint(node, bestP),
            startClientX: e.clientX,
            startClientY: e.clientY,
            snapTarget: null,
          };
        } else if (pendingConnectFrom === nodeId) {
          pendingConnectFrom = null;
          renderNodes();
        } else {
          addLink(pendingConnectFrom, 'auto', nodeId, 'auto');
          pendingConnectFrom = null;
          renderNodes();
        }
        return;
      }

      if (selection?.kind !== 'node' || selection.id !== nodeId) {
        setSelection({ kind: 'node', id: nodeId }, false);
      }
      const wp = screenToWorld(e.clientX, e.clientY);
      interaction = {
        kind: 'drag-node',
        node,
        nodeEl: nodesLayerEl.querySelector(`.rn-topo-node[data-node-id="${CSS.escape(node.id)}"]`),
        offsetX: wp.x - node.x,
        offsetY: wp.y - node.y,
        origX: node.x,
        origY: node.y,
        beforeSnap: snapshotModel(),
        moved: false,
      };
      return;
    }

    // 4. Subnet Group resize handle or drag
    const resizeEl = e.target.closest('.rn-topo-group-resize');
    if (resizeEl) {
      e.stopPropagation();
      const grpEl = resizeEl.closest('.rn-topo-group');
      const grp = grpEl ? getGroupById(grpEl.dataset.groupId) : null;
      if (!grp) return;
      if (selection?.kind !== 'group' || selection.id !== grp.id) {
        setSelection({ kind: 'group', id: grp.id }, false);
      }
      const wp = screenToWorld(e.clientX, e.clientY);
      interaction = {
        kind: 'resize-group',
        grp,
        startWpX: wp.x,
        startWpY: wp.y,
        origW: grp.w,
        origH: grp.h,
        beforeSnap: snapshotModel(),
        moved: false,
      };
      return;
    }

    const grpEl = e.target.closest('.rn-topo-group');
    if (grpEl) {
      e.stopPropagation();
      const grp = getGroupById(grpEl.dataset.groupId);
      if (!grp) return;
      if (selection?.kind !== 'group' || selection.id !== grp.id) {
        setSelection({ kind: 'group', id: grp.id }, false);
      }
      const wp = screenToWorld(e.clientX, e.clientY);
      // Collect nodes whose center lies inside this subnet group (unless Alt held)
      const contained = e.altKey
        ? []
        : state.nodes
            .filter((n) => {
              const cx = n.x + NODE_W / 2;
              const cy = n.y + NODE_H / 2;
              return cx >= grp.x && cx <= grp.x + grp.w && cy >= grp.y && cy <= grp.y + grp.h;
            })
            .map((n) => ({ node: n, origX: n.x, origY: n.y }));

      interaction = {
        kind: 'drag-group',
        grp,
        contained,
        startWpX: wp.x,
        startWpY: wp.y,
        origX: grp.x,
        origY: grp.y,
        beforeSnap: snapshotModel(),
        moved: false,
      };
      return;
    }

    // 5. Empty canvas background -> clear selection & start pan
    if (selection || pendingConnectFrom) {
      pendingConnectFrom = null;
      setSelection(null);
    }
    interaction = {
      kind: 'pan',
      startClientX: e.clientX,
      startClientY: e.clientY,
      startVx: state.viewport.x,
      startVy: state.viewport.y,
    };
    stageEl.classList.add('is-panning');
  }

  // Double-click to focus inspector edit
  function onStageDblClick(e) {
    const nodeEl = e.target.closest('.rn-topo-node');
    if (nodeEl) {
      e.stopPropagation();
      setSelection({ kind: 'node', id: nodeEl.dataset.nodeId }, true);
      return;
    }
    const linkTarget = e.target.closest('[data-link-id]');
    if (linkTarget) {
      e.stopPropagation();
      setSelection({ kind: 'link', id: linkTarget.dataset.linkId }, true);
      return;
    }
    const grpEl = e.target.closest('.rn-topo-group');
    if (grpEl) {
      e.stopPropagation();
      setSelection({ kind: 'group', id: grpEl.dataset.groupId }, true);
    }
  }

  // Dock Pointer Down (Click OR Drag-and-Drop onto canvas!)
  function onDockPointerDown(e) {
    if (e.button !== 0) return;
    const item = e.target.closest('.rn-topo-dock-item');
    if (!item) return;
    e.preventDefault();
    interaction = {
      kind: 'dock-drag',
      itemKind: item.dataset.kind,
      deviceType: item.dataset.deviceType || null,
      startClientX: e.clientX,
      startClientY: e.clientY,
      dragging: false,
    };
  }

  function onWindowPointerMove(e) {
    if (!interaction) return;

    if (interaction.kind === 'pan') {
      state.viewport.x = interaction.startVx + (e.clientX - interaction.startClientX);
      state.viewport.y = interaction.startVy + (e.clientY - interaction.startClientY);
      applyViewport();
      return;
    }

    if (interaction.kind === 'drag-node') {
      const wp = screenToWorld(e.clientX, e.clientY);
      const rawX = wp.x - interaction.offsetX;
      const rawY = wp.y - interaction.offsetY;
      const { x, y } = computeSnapAndGuides(interaction.node, rawX, rawY);
      if (x !== interaction.node.x || y !== interaction.node.y) {
        interaction.moved = true;
        interaction.node.x = x;
        interaction.node.y = y;
        interaction.nodeEl?.classList.add('is-dragging');
        updateNodeDOMPosition(interaction.node);
        renderLinks();
      }
      return;
    }

    if (interaction.kind === 'drag-group') {
      const wp = screenToWorld(e.clientX, e.clientY);
      const nx = snapVal(interaction.origX + (wp.x - interaction.startWpX), state.gridSnap);
      const ny = snapVal(interaction.origY + (wp.y - interaction.startWpY), state.gridSnap);
      const dx = nx - interaction.origX;
      const dy = ny - interaction.origY;
      if (nx !== interaction.grp.x || ny !== interaction.grp.y) {
        interaction.moved = true;
        interaction.grp.x = nx;
        interaction.grp.y = ny;
        updateGroupDOMRect(interaction.grp);
        for (const item of interaction.contained) {
          item.node.x = item.origX + dx;
          item.node.y = item.origY + dy;
          updateNodeDOMPosition(item.node);
        }
        if (interaction.contained.length) renderLinks();
      }
      return;
    }

    if (interaction.kind === 'resize-group') {
      const wp = screenToWorld(e.clientX, e.clientY);
      const nw = Math.max(192, snapVal(interaction.origW + (wp.x - interaction.startWpX), state.gridSnap));
      const nh = Math.max(128, snapVal(interaction.origH + (wp.y - interaction.startWpY), state.gridSnap));
      if (nw !== interaction.grp.w || nh !== interaction.grp.h) {
        interaction.moved = true;
        interaction.grp.w = nw;
        interaction.grp.h = nh;
        updateGroupDOMRect(interaction.grp);
      }
      return;
    }

    if (interaction.kind === 'connect-maybe-drag') {
      const dist = Math.hypot(e.clientX - interaction.startClientX, e.clientY - interaction.startClientY);
      if (dist > 8) {
        interaction.kind = 'connect';
        pendingConnectFrom = null;
        root.classList.add('is-connecting');
        previewPathEl.style.display = '';
      } else {
        return;
      }
    }

    if (interaction.kind === 'connect') {
      const wp = screenToWorld(e.clientX, e.clientY);
      const snap = findSnapPort(wp, interaction.fromId);
      interaction.snapTarget = snap;
      clearSnapHighlight();
      let endPt = wp;
      let toPort = 'left';
      if (snap) {
        endPt = snap.pt;
        toPort = snap.port;
        const targetNodeEl = nodesLayerEl.querySelector(`.rn-topo-node[data-node-id="${CSS.escape(snap.node.id)}"]`);
        targetNodeEl?.classList.add('is-connect-target');
        const targetPortEl = targetNodeEl?.querySelector(`.rn-topo-port[data-port="${snap.port}"]`);
        targetPortEl?.classList.add('is-snap-target');
      } else {
        const dx = wp.x - interaction.fromPt.x;
        const dy = wp.y - interaction.fromPt.y;
        toPort = Math.abs(dx) >= Math.abs(dy) ? (dx >= 0 ? 'left' : 'right') : (dy >= 0 ? 'top' : 'bottom');
      }
      const geom = computeLinkGeometry(interaction.fromPt, interaction.fromPort, endPt, toPort, defaultLinkStyle);
      previewPathEl.setAttribute('d', geom.d);
      return;
    }

    if (interaction.kind === 'dock-drag') {
      const dist = Math.hypot(e.clientX - interaction.startClientX, e.clientY - interaction.startClientY);
      if (!interaction.dragging && dist > 6) {
        interaction.dragging = true;
        dragGhostEl = document.createElement('div');
        dragGhostEl.className = 'rn-topo-drag-ghost';
        if (interaction.itemKind === 'group') {
          dragGhostEl.innerHTML = `${UI_SVGS.subnet}<span>子网分组框</span>`;
        } else {
          const meta = DEVICE_MAP[interaction.deviceType] || DEVICE_TYPES[0];
          dragGhostEl.innerHTML = `${getDeviceSvg(meta.type)}<span>${escapeHtml(meta.label)}</span>`;
        }
        document.body.appendChild(dragGhostEl);
      }
      if (interaction.dragging && dragGhostEl) {
        dragGhostEl.style.left = `${e.clientX}px`;
        dragGhostEl.style.top = `${e.clientY}px`;
      }
    }
  }

  function onWindowPointerUp(e) {
    if (!interaction) return;
    const act = interaction;
    interaction = null;

    if (act.kind === 'pan') {
      stageEl.classList.remove('is-panning');
      return;
    }

    if (act.kind === 'drag-node') {
      act.nodeEl?.classList.remove('is-dragging');
      clearGuides();
      if (act.moved) {
        pushUndo(act.beforeSnap);
        emitChange();
      }
      return;
    }

    if (act.kind === 'drag-group' || act.kind === 'resize-group') {
      if (act.moved) {
        pushUndo(act.beforeSnap);
        emitChange();
      }
      return;
    }

    if (act.kind === 'connect') {
      root.classList.remove('is-connecting');
      previewPathEl.style.display = 'none';
      previewPathEl.setAttribute('d', '');
      clearSnapHighlight();
      if (act.snapTarget) {
        addLink(act.fromId, act.fromPort, act.snapTarget.node.id, act.snapTarget.port);
      }
      return;
    }

    if (act.kind === 'dock-drag') {
      if (dragGhostEl) {
        dragGhostEl.remove();
        dragGhostEl = null;
      }
      if (act.dragging) {
        const rect = stageEl.getBoundingClientRect();
        const inside =
          e.clientX >= rect.left &&
          e.clientX <= rect.right &&
          e.clientY >= rect.top &&
          e.clientY <= rect.bottom;
        if (inside) {
          const wp = screenToWorld(e.clientX, e.clientY);
          if (act.itemKind === 'group') addGroupAt(wp.x, wp.y);
          else addDeviceAt(act.deviceType, wp.x, wp.y);
        }
      } else {
        // Click -> place at viewport center with gentle cascade offset
        const center = getViewportCenterWorld();
        const offset = (placeCascade % 6) * 24;
        placeCascade++;
        if (act.itemKind === 'group') addGroupAt(center.x + offset, center.y + offset);
        else addDeviceAt(act.deviceType, center.x + offset, center.y + offset);
      }
    }
  }

  // Wheel Zoom (Ctrl+Wheel) & Smooth Pan (Wheel)
  function onStageWheel(e) {
    e.preventDefault();
    if (e.ctrlKey || e.metaKey) {
      const factor = e.deltaY < 0 ? 1.1 : 1 / 1.1;
      zoomAt(factor, e.clientX, e.clientY);
    } else {
      const dx = e.shiftKey ? e.deltaY : e.deltaX;
      const dy = e.shiftKey ? 0 : e.deltaY;
      state.viewport.x -= dx;
      state.viewport.y -= dy;
      applyViewport();
    }
  }

  // Toolbar & Controls Click Handlers
  dockToggleEl.addEventListener('click', () => {
    dockCollapsed = !dockCollapsed;
    dockEl.classList.toggle('is-collapsed', dockCollapsed);
    dockToggleEl.innerHTML = dockCollapsed ? UI_SVGS.chevronRight : UI_SVGS.chevronLeft;
  });

  toolbarEl.addEventListener('click', (e) => {
    const btn = e.target.closest('button');
    if (!btn || btn.disabled) return;
    const t = btn.dataset.tool;
    if (t) {
      tool = t;
      pendingConnectFrom = null;
      renderNodes();
      updateToolbarUI();
      return;
    }
    const action = btn.dataset.action;
    if (action === 'add-group') {
      const c = getViewportCenterWorld();
      const offset = (placeCascade % 5) * 24;
      placeCascade++;
      addGroupAt(c.x + offset, c.y + offset);
    } else if (action === 'toggle-style') {
      if (selection?.kind === 'link') {
        const link = getLinkById(selection.id);
        if (link) {
          pushUndo();
          link.style = link.style === 'orthogonal' ? 'curved' : 'orthogonal';
          defaultLinkStyle = link.style;
          renderLinks();
          renderInspector();
          updateToolbarUI();
          emitChange();
        }
      } else {
        defaultLinkStyle = defaultLinkStyle === 'orthogonal' ? 'curved' : 'orthogonal';
        updateToolbarUI();
      }
    } else if (action === 'toggle-snap') {
      state.gridSnap = !state.gridSnap;
      updateToolbarUI();
      emitChange();
    } else if (action === 'auto-tidy') {
      autoTidy();
    } else if (action === 'lan-scan') {
      toggleScanPopover();
    } else if (action === 'undo') {
      undo();
    } else if (action === 'redo') {
      redo();
    } else if (action === 'delete') {
      deleteSelected();
    }
  });

  // LAN Discovery Popover & Topology Merge/Replace
  function computeRawBounds(groups, nodes) {
    let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
    for (const g of groups) {
      minX = Math.min(minX, g.x);
      minY = Math.min(minY, g.y);
      maxX = Math.max(maxX, g.x + g.w);
      maxY = Math.max(maxY, g.y + g.h);
    }
    for (const n of nodes) {
      minX = Math.min(minX, n.x);
      minY = Math.min(minY, n.y);
      maxX = Math.max(maxX, n.x + NODE_W);
      maxY = Math.max(maxY, n.y + NODE_H);
    }
    if (!Number.isFinite(minX)) return { minX: 0, minY: 0, maxX: 0, maxY: 0, empty: true };
    return { minX, minY, maxX, maxY, empty: false };
  }

  function applyScannedTopology(res, mode) {
    const incoming = normalizeContent(res?.topology || {});
    if (!incoming.nodes.length && !incoming.groups.length) {
      ctx.onNotify?.('未发现设备', 'info');
      return;
    }
    pushUndo();

    if (mode === 'merge' && (state.nodes.length > 0 || state.groups.length > 0)) {
      const existingB = getContentBounds();
      const incomingB = computeRawBounds(incoming.groups, incoming.nodes);
      const dx = snapVal(existingB.minX - incomingB.minX, true);
      const dy = snapVal((existingB.maxY + 64) - incomingB.minY, true);

      const nodeIdMap = new Map();
      const mergedGroups = incoming.groups.map((g) => ({
        ...g,
        id: uid('grp'),
        x: g.x + dx,
        y: g.y + dy,
      }));
      const mergedNodes = incoming.nodes.map((n) => {
        const newId = uid('dev');
        nodeIdMap.set(n.id, newId);
        return {
          ...n,
          id: newId,
          x: n.x + dx,
          y: n.y + dy,
