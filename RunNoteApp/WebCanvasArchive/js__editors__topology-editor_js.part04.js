      const statusBtnsHtml = STATUS_OPTIONS.map((s) => {
        const dot = s.value !== 'none'
          ? `<span class="rn-topo-status-dot-sm" style="background:${isDark ? s.dark : s.light}"></span>`
          : '';
        return `<button type="button" class="rn-topo-seg-btn ${node.status === s.value ? 'is-active' : ''}" data-status="${s.value}">${dot}${s.label}</button>`;
      }).join('');

      const swatchesHtml = PALETTE.map(
        (c) => `<button type="button" class="rn-topo-swatch ${(node.color || '').toUpperCase() === c.hex.toUpperCase() ? 'is-active' : ''}" data-color="${c.hex}" title="${c.name}" style="background:${adaptColor(c.hex, isDark)}"></button>`
      ).join('');

      inspectorEl.innerHTML = `
        <div class="rn-topo-insp-head">
          <div class="rn-topo-insp-title">${getDeviceSvg(node.deviceType)}<span>设备属性</span></div>
          <button type="button" class="rn-topo-insp-close" title="关闭面板">${UI_SVGS.close}</button>
        </div>
        <div class="rn-topo-insp-body">
          <div class="rn-topo-field">
            <label class="rn-topo-label">设备名称</label>
            <input type="text" class="rn-topo-input" data-field="name" value="${escapeHtml(node.name)}" placeholder="例如：主路由 / NAS" />
          </div>
          <div class="rn-topo-field">
            <label class="rn-topo-label">设备类型</label>
            <select class="rn-topo-select" data-field="deviceType">${typeOptionsHtml}</select>
          </div>
          <div class="rn-topo-field-row">
            <div class="rn-topo-field">
              <label class="rn-topo-label">IP 地址</label>
              <input type="text" class="rn-topo-input is-mono" data-field="ip" value="${escapeHtml(node.ip)}" placeholder="192.168.1.1" />
            </div>
            <div class="rn-topo-field">
              <label class="rn-topo-label">角色 / 用途</label>
              <input type="text" class="rn-topo-input" data-field="role" value="${escapeHtml(node.role)}" placeholder="网关 / DHCP" />
            </div>
          </div>
          <div class="rn-topo-field">
            <label class="rn-topo-label">MAC 地址</label>
            <input type="text" class="rn-topo-input is-mono" data-field="mac" value="${escapeHtml(node.mac)}" placeholder="AA:BB:CC:DD:EE:FF" />
          </div>
          <div class="rn-topo-field">
            <label class="rn-topo-label">运行状态</label>
            <div class="rn-topo-seg">${statusBtnsHtml}</div>
          </div>
          <div class="rn-topo-field">
            <label class="rn-topo-label">标识色</label>
            <div class="rn-topo-swatches">${swatchesHtml}</div>
          </div>
          <div class="rn-topo-field">
            <label class="rn-topo-label">备注</label>
            <textarea class="rn-topo-textarea" data-field="notes" placeholder="端口分配、登录说明、配置备注...">${escapeHtml(node.notes)}</textarea>
          </div>
          <button type="button" class="rn-topo-del-btn" data-insp-delete>${UI_SVGS.trash}<span>删除此设备</span></button>
        </div>
      `;
      inspectorEl.classList.add('is-open');
      bindNodeInspectorEvents(node);
    } else if (selection.kind === 'link') {
      const link = getLinkById(selection.id);
      if (!link) {
        selection = null;
        inspectorEl.classList.remove('is-open');
        return;
      }
      const fromNode = getNodeById(link.from);
      const toNode = getNodeById(link.to);

      const swatchesHtml =
        `<button type="button" class="rn-topo-swatch is-default ${!link.color ? 'is-active' : ''}" data-color="" title="默认柔灰"></button>` +
        PALETTE.map(
          (c) => `<button type="button" class="rn-topo-swatch ${(link.color || '').toUpperCase() === c.hex.toUpperCase() ? 'is-active' : ''}" data-color="${c.hex}" title="${c.name}" style="background:${adaptColor(c.hex, isDark)}"></button>`
        ).join('');

      inspectorEl.innerHTML = `
        <div class="rn-topo-insp-head">
          <div class="rn-topo-insp-title">${UI_SVGS.connect}<span>连线属性</span></div>
          <button type="button" class="rn-topo-insp-close" title="关闭面板">${UI_SVGS.close}</button>
        </div>
        <div class="rn-topo-insp-body">
          <div class="rn-topo-endpoints">
            <span class="rn-topo-endpoints-text" title="${escapeHtml(`${fromNode?.name || '?'} → ${toNode?.name || '?'}`)}">${escapeHtml(fromNode?.name || '?')} → ${escapeHtml(toNode?.name || '?')}</span>
            <button type="button" class="rn-topo-swap-btn" data-swap-link title="反转连线方向">${UI_SVGS.swap}</button>
          </div>
          <div class="rn-topo-field">
            <label class="rn-topo-label">标签说明</label>
            <input type="text" class="rn-topo-input" data-field="label" value="${escapeHtml(link.label)}" placeholder="例如：Trunk / 光纤上联" />
          </div>
          <div class="rn-topo-field-row">
            <div class="rn-topo-field">
              <label class="rn-topo-label">带宽速率</label>
              <input type="text" class="rn-topo-input is-mono" data-field="bandwidth" value="${escapeHtml(link.bandwidth)}" placeholder="2.5G / 10G" />
            </div>
            <div class="rn-topo-field">
              <label class="rn-topo-label">VLAN</label>
              <input type="text" class="rn-topo-input is-mono" data-field="vlan" value="${escapeHtml(link.vlan)}" placeholder="VLAN 10" />
            </div>
          </div>
          <div class="rn-topo-field">
            <label class="rn-topo-label">路由线型</label>
            <div class="rn-topo-seg is-two">
              <button type="button" class="rn-topo-seg-btn ${link.style === 'orthogonal' ? 'is-active' : ''}" data-link-style="orthogonal">折线</button>
              <button type="button" class="rn-topo-seg-btn ${link.style === 'curved' ? 'is-active' : ''}" data-link-style="curved">曲线</button>
            </div>
          </div>
          <div class="rn-topo-toggle-row">
            <span class="rn-topo-label">虚线连接</span>
            <button type="button" class="rn-topo-switch ${link.dashed ? 'is-on' : ''}" data-toggle-dashed role="switch" aria-checked="${link.dashed}"></button>
          </div>
          <div class="rn-topo-field">
            <label class="rn-topo-label">连线颜色</label>
            <div class="rn-topo-swatches">${swatchesHtml}</div>
          </div>
          <button type="button" class="rn-topo-del-btn" data-insp-delete>${UI_SVGS.trash}<span>删除此连线</span></button>
        </div>
      `;
      inspectorEl.classList.add('is-open');
      bindLinkInspectorEvents(link);
    } else if (selection.kind === 'group') {
      const grp = getGroupById(selection.id);
      if (!grp) {
        selection = null;
        inspectorEl.classList.remove('is-open');
        return;
      }

      const swatchesHtml = PALETTE.map(
        (c) => `<button type="button" class="rn-topo-swatch ${(grp.color || '').toUpperCase() === c.hex.toUpperCase() ? 'is-active' : ''}" data-color="${c.hex}" title="${c.name}" style="background:${adaptColor(c.hex, isDark)}"></button>`
      ).join('');

      inspectorEl.innerHTML = `
        <div class="rn-topo-insp-head">
          <div class="rn-topo-insp-title">${UI_SVGS.subnet}<span>子网 / VLAN 分组</span></div>
          <button type="button" class="rn-topo-insp-close" title="关闭面板">${UI_SVGS.close}</button>
        </div>
        <div class="rn-topo-insp-body">
          <div class="rn-topo-field">
            <label class="rn-topo-label">分组名称</label>
            <input type="text" class="rn-topo-input" data-field="title" value="${escapeHtml(grp.title)}" placeholder="例如：核心管理网段" />
          </div>
          <div class="rn-topo-field">
            <label class="rn-topo-label">子网网段</label>
            <input type="text" class="rn-topo-input is-mono" data-field="subnet" value="${escapeHtml(grp.subnet)}" placeholder="192.168.10.0/24" />
          </div>
          <div class="rn-topo-field">
            <label class="rn-topo-label">容器色系</label>
            <div class="rn-topo-swatches">${swatchesHtml}</div>
          </div>
          <button type="button" class="rn-topo-del-btn" data-insp-delete>${UI_SVGS.trash}<span>删除分组框</span></button>
        </div>
      `;
      inspectorEl.classList.add('is-open');
      bindGroupInspectorEvents(grp);
    }

    if (focusFirstInput) {
      const firstInput = inspectorEl.querySelector('input[type="text"]');
      if (firstInput) {
        requestAnimationFrame(() => {
          if (destroyed) return;
          firstInput.focus();
          firstInput.select();
        });
      }
    }
  }

  function scheduleInspectorUndoSnapshot(beforeSnap) {
    if (!inspectorDirtyTimer) {
      pushUndo(beforeSnap);
    }
    clearTimeout(inspectorDirtyTimer);
    inspectorDirtyTimer = setTimeout(() => {
      inspectorDirtyTimer = null;
    }, 600);
  }

  function bindCommonInspectorEvents() {
    inspectorEl.querySelector('.rn-topo-insp-close')?.addEventListener('click', () => {
      setSelection(null);
    });
    inspectorEl.querySelector('[data-insp-delete]')?.addEventListener('click', () => {
      deleteSelected();
    });
  }

  function bindNodeInspectorEvents(node) {
    bindCommonInspectorEvents();
    inspectorEl.querySelectorAll('[data-field]').forEach((input) => {
      const field = input.dataset.field;
      const evt = input.tagName === 'SELECT' ? 'change' : 'input';
      input.addEventListener(evt, () => {
        const before = snapshotModel();
        node[field] = input.value;
        scheduleInspectorUndoSnapshot(before);
        renderNodes();
        if (field === 'deviceType') {
          const headTitle = inspectorEl.querySelector('.rn-topo-insp-title');
          if (headTitle) headTitle.innerHTML = `${getDeviceSvg(node.deviceType)}<span>设备属性</span>`;
        }
        emitChange();
      });
    });

    inspectorEl.querySelectorAll('[data-status]').forEach((btn) => {
      btn.addEventListener('click', () => {
        pushUndo();
        node.status = btn.dataset.status;
        renderNodes();
        renderInspector();
        emitChange();
      });
    });

    inspectorEl.querySelectorAll('[data-color]').forEach((btn) => {
      btn.addEventListener('click', () => {
        pushUndo();
        node.color = btn.dataset.color;
        renderNodes();
        renderInspector();
        emitChange();
      });
    });
  }

  function bindLinkInspectorEvents(link) {
    bindCommonInspectorEvents();
    inspectorEl.querySelectorAll('[data-field]').forEach((input) => {
      const field = input.dataset.field;
      input.addEventListener('input', () => {
        const before = snapshotModel();
        link[field] = input.value;
        scheduleInspectorUndoSnapshot(before);
        renderLinks();
        emitChange();
      });
    });

    inspectorEl.querySelectorAll('[data-link-style]').forEach((btn) => {
      btn.addEventListener('click', () => {
        pushUndo();
        link.style = btn.dataset.linkStyle;
        defaultLinkStyle = link.style;
        renderLinks();
        updateToolbarUI();
        renderInspector();
        emitChange();
      });
    });

    inspectorEl.querySelector('[data-toggle-dashed]')?.addEventListener('click', () => {
      pushUndo();
      link.dashed = !link.dashed;
      renderLinks();
      renderInspector();
      emitChange();
    });

    inspectorEl.querySelector('[data-swap-link]')?.addEventListener('click', () => {
      pushUndo();
      [link.from, link.to] = [link.to, link.from];
      [link.fromPort, link.toPort] = [link.toPort, link.fromPort];
      renderLinks();
      renderInspector();
      emitChange();
    });

    inspectorEl.querySelectorAll('[data-color]').forEach((btn) => {
      btn.addEventListener('click', () => {
        pushUndo();
        link.color = btn.dataset.color;
        renderLinks();
        renderInspector();
        emitChange();
      });
    });
  }

  function bindGroupInspectorEvents(grp) {
    bindCommonInspectorEvents();
    inspectorEl.querySelectorAll('[data-field]').forEach((input) => {
      const field = input.dataset.field;
      input.addEventListener('input', () => {
        const before = snapshotModel();
        grp[field] = input.value;
        scheduleInspectorUndoSnapshot(before);
        renderGroups();
        emitChange();
      });
    });

    inspectorEl.querySelectorAll('[data-color]').forEach((btn) => {
      btn.addEventListener('click', () => {
        pushUndo();
        grp.color = btn.dataset.color;
        renderGroups();
        renderInspector();
        emitChange();
      });
    });
  }

  // Model Mutations
  function addDeviceAt(deviceType, wx, wy) {
    const meta = DEVICE_MAP[deviceType] || DEVICE_TYPES[0];
    pushUndo();
    const count = state.nodes.filter((n) => n.deviceType === meta.type).length + 1;
    const node = {
      id: uid('dev'),
      deviceType: meta.type,
      name: count === 1 ? meta.label : `${meta.label} ${count}`,
      ip: '',
      mac: '',
      role: meta.defaultRole,
      status: 'online',
      notes: '',
      x: snapVal(wx - NODE_W / 2, state.gridSnap),
      y: snapVal(wy - NODE_H / 2, state.gridSnap),
      color: meta.defaultColor,
    };
    state.nodes.push(node);
    renderEmptyState();
    setSelection({ kind: 'node', id: node.id }, false);
    emitChange();
    return node;
  }

  function addGroupAt(wx, wy) {
    pushUndo();
    const count = state.groups.length + 1;
    const w = 352;
    const h = 224;
    const grp = {
      id: uid('grp'),
      title: `网段分组 ${count}`,
      subnet: `192.168.${10 * count}.0/24`,
      x: snapVal(wx - w / 2, state.gridSnap),
      y: snapVal(wy - h / 2, state.gridSnap),
      w,
      h,
      color: PALETTE[(count - 1) % 6].hex,
    };
    state.groups.push(grp);
    renderEmptyState();
    setSelection({ kind: 'group', id: grp.id }, false);
    emitChange();
    return grp;
  }

  function addLink(fromId, fromPort, toId, toPort) {
    if (!fromId || !toId || fromId === toId) return null;
    pushUndo();
    const link = {
      id: uid('lnk'),
      from: fromId,
      fromPort: fromPort || 'auto',
      to: toId,
      toPort: toPort || 'auto',
      style: defaultLinkStyle,
      label: '',
      vlan: '',
      bandwidth: '',
      dashed: false,
      color: '',
    };
    state.links.push(link);
    setSelection({ kind: 'link', id: link.id }, false);
    emitChange();
    return link;
  }

  function deleteSelected() {
    if (!selection) return;
    pushUndo();
    if (selection.kind === 'node') {
      const id = selection.id;
      state.nodes = state.nodes.filter((n) => n.id !== id);
      state.links = state.links.filter((l) => l.from !== id && l.to !== id);
    } else if (selection.kind === 'link') {
      state.links = state.links.filter((l) => l.id !== selection.id);
    } else if (selection.kind === 'group') {
      state.groups = state.groups.filter((g) => g.id !== selection.id);
    }
    selection = null;
    renderAll();
    renderInspector();
    emitChange();
  }

  function undo() {
    if (!undoStack.length) return;
    redoStack.push(snapshotModel());
    const prev = JSON.parse(undoStack.pop());
    state.groups = prev.groups;
    state.nodes = prev.nodes;
    state.links = prev.links;
    if (selection) {
      const exists =
        (selection.kind === 'node' && getNodeById(selection.id)) ||
        (selection.kind === 'link' && getLinkById(selection.id)) ||
        (selection.kind === 'group' && getGroupById(selection.id));
      if (!exists) selection = null;
    }
    renderAll();
    renderInspector();
    emitChange();
  }

  function redo() {
    if (!redoStack.length) return;
    undoStack.push(snapshotModel());
    const next = JSON.parse(redoStack.pop());
    state.groups = next.groups;
    state.nodes = next.nodes;
    state.links = next.links;
    if (selection) {
      const exists =
        (selection.kind === 'node' && getNodeById(selection.id)) ||
        (selection.kind === 'link' && getLinkById(selection.id)) ||
        (selection.kind === 'group' && getGroupById(selection.id));
      if (!exists) selection = null;
    }
    renderAll();
    renderInspector();
    emitChange();
  }

  // Fit-to-View & Auto-Tidy
  function getContentBounds() {
    let minX = Infinity, minY = Infinity, maxX = -Infinity, maxY = -Infinity;
    for (const g of state.groups) {
      minX = Math.min(minX, g.x);
      minY = Math.min(minY, g.y);
      maxX = Math.max(maxX, g.x + g.w);
      maxY = Math.max(maxY, g.y + g.h);
    }
    for (const n of state.nodes) {
      minX = Math.min(minX, n.x);
      minY = Math.min(minY, n.y);
      maxX = Math.max(maxX, n.x + NODE_W);
      maxY = Math.max(maxY, n.y + NODE_H);
    }
    if (!Number.isFinite(minX)) {
      return { minX: 0, minY: 0, maxX: 640, maxY: 400, empty: true };
    }
    return { minX, minY, maxX, maxY, empty: false };
  }

  function fitToView(shouldEmit = false) {
    const rect = stageEl.getBoundingClientRect();
    if (rect.width < 40 || rect.height < 40) return;
    const b = getContentBounds();
    if (b.empty) {
      state.viewport = { x: 0, y: 0, zoom: 1 };
      applyViewport();
      return;
    }
    const padLeft = dockCollapsed ? 76 : 100;
    const padRight = selection ? 300 : 72;
    const padTop = 56;
    const padBottom = 96;
    const availW = Math.max(180, rect.width - padLeft - padRight);
    const availH = Math.max(160, rect.height - padTop - padBottom);
    const bw = Math.max(120, b.maxX - b.minX);
    const bh = Math.max(80, b.maxY - b.minY);
    const zoom = clamp(Math.min(availW / bw, availH / bh, 1.15), MIN_ZOOM, 1.4);
    const cx = (b.minX + b.maxX) / 2;
    const cy = (b.minY + b.maxY) / 2;
    const targetCx = padLeft + availW / 2;
    const targetCy = padTop + availH / 2;
    state.viewport.zoom = zoom;
    state.viewport.x = targetCx - cx * zoom;
    state.viewport.y = targetCy - cy * zoom;
    applyViewport();
    if (shouldEmit) emitChange();
  }

  function zoomAt(factor, clientX, clientY) {
    const rect = stageEl.getBoundingClientRect();
    const sx = clientX !== undefined ? clientX - rect.left : rect.width / 2;
    const sy = clientY !== undefined ? clientY - rect.top : rect.height / 2;
    const oldZoom = state.viewport.zoom;
    const newZoom = clamp(oldZoom * factor, MIN_ZOOM, MAX_ZOOM);
    if (Math.abs(newZoom - oldZoom) < 0.0001) return;
    const wx = (sx - state.viewport.x) / oldZoom;
    const wy = (sy - state.viewport.y) / oldZoom;
    state.viewport.zoom = newZoom;
    state.viewport.x = sx - wx * newZoom;
    state.viewport.y = sy - wy * newZoom;
    applyViewport();
  }

  function autoTidy() {
    if (!state.nodes.length && !state.groups.length) {
      fitToView(false);
      return;
    }
    pushUndo();
    // 1. Snap groups and nodes to 16px grid
    for (const g of state.groups) {
      g.x = snapVal(g.x, true);
      g.y = snapVal(g.y, true);
      g.w = Math.max(192, snapVal(g.w, true));
      g.h = Math.max(128, snapVal(g.h, true));
    }
    for (const n of state.nodes) {
      n.x = snapVal(n.x, true);
      n.y = snapVal(n.y, true);
    }

    // 2. Check for overlaps and gently separate them
    let overlapCount = 0;
    for (let i = 0; i < state.nodes.length; i++) {
      for (let j = i + 1; j < state.nodes.length; j++) {
        const a = state.nodes[i];
        const b = state.nodes[j];
        if (Math.abs(a.x - b.x) < NODE_W + 16 && Math.abs(a.y - b.y) < NODE_H + 16) {
          overlapCount++;
        }
      }
    }

    if (overlapCount > 0) {
      // If many nodes overlap and there are no subnet groups, do clean tier auto-layout
      if (overlapCount >= Math.max(2, Math.floor(state.nodes.length / 2)) && state.groups.length === 0) {
        const tierOrder = {
          cloud: 0, modem: 0,
          firewall: 1, router: 1,
          switch: 2,
          server: 3, nas: 3, ap: 3,
          pc: 4, iot: 4, printer: 4,
        };
        const tiers = new Map();
        for (const n of state.nodes) {
          const t = tierOrder[n.deviceType] ?? 3;
          if (!tiers.has(t)) tiers.set(t, []);
          tiers.get(t).push(n);
        }
        const sortedKeys = [...tiers.keys()].sort((a, b) => a - b);
        const colGap = NODE_W + 64;
        const rowGap = NODE_H + 64;
        let rowY = 80;
        for (const k of sortedKeys) {
          const arr = tiers.get(k);
          const totalW = arr.length * NODE_W + (arr.length - 1) * 64;
          let startX = snapVal(400 - totalW / 2, true);
          for (const n of arr) {
            n.x = startX;
            n.y = snapVal(rowY, true);
            startX += colGap;
          }
          rowY += rowGap;
        }
      } else {
        // Gentle overlap nudge preserving layout structure
        for (let iter = 0; iter < 8; iter++) {
          let moved = false;
          for (let i = 0; i < state.nodes.length; i++) {
            for (let j = i + 1; j < state.nodes.length; j++) {
              const a = state.nodes[i];
              const b = state.nodes[j];
              const dx = b.x - a.x;
              const dy = b.y - a.y;
              if (Math.abs(dx) < NODE_W + 16 && Math.abs(dy) < NODE_H + 16) {
                if (Math.abs(dx) >= Math.abs(dy)) {
                  const dir = dx >= 0 ? 1 : -1;
                  b.x = snapVal(a.x + dir * (NODE_W + 32), true);
                } else {
                  const dir = dy >= 0 ? 1 : -1;
                  b.y = snapVal(a.y + dir * (NODE_H + 32), true);
                }
                moved = true;
