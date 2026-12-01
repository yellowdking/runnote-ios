        };
      });
      const mergedLinks = incoming.links
        .filter((l) => nodeIdMap.has(l.from) && nodeIdMap.has(l.to))
        .map((l) => ({
          ...l,
          id: uid('lnk'),
          from: nodeIdMap.get(l.from),
          to: nodeIdMap.get(l.to),
        }));

      state.groups.push(...mergedGroups);
      state.nodes.push(...mergedNodes);
      state.links.push(...mergedLinks);
    } else {
      state.groups = incoming.groups;
      state.nodes = incoming.nodes;
      state.links = incoming.links;
    }

    selection = null;
    pendingConnectFrom = null;
    scanState.pendingResult = null;
    scanState.open = false;
    scanState.error = '';
    renderScanPopover();
    renderAll();
    renderInspector(false);
    fitToView(false);
    emitChange();
    const count = res?.deviceCount ?? incoming.nodes.length;
    ctx.onNotify?.(`发现 ${count} 台设备`, 'info');
  }

  async function runLanScan() {
    if (scanState.scanning) return;
    const scanFn =
      (typeof ctx.api?.scan_lan_topology === 'function' && ctx.api.scan_lan_topology.bind(ctx.api)) ||
      (typeof window.pywebview?.api?.scan_lan_topology === 'function' &&
        window.pywebview.api.scan_lan_topology.bind(window.pywebview.api)) ||
      null;

    if (!scanFn) {
      scanState.error = '当前环境不支持局域网扫描';
      renderScanPopover();
      return;
    }

    scanState.scanning = true;
    scanState.error = '';
    scanState.pendingResult = null;
    renderScanPopover();
    updateToolbarUI();

    try {
      const cidrArg = scanState.cidrInput.trim() || null;
      const res = await scanFn(cidrArg);
      if (destroyed) return;
      scanState.scanning = false;

      if (!res || !res.ok) {
        scanState.error = res?.error || '扫描失败';
        renderScanPopover();
        updateToolbarUI();
        return;
      }

      const incoming = normalizeContent(res.topology || {});
      const count = res.deviceCount ?? incoming.nodes.length;
      if (count === 0) {
        scanState.error = '未发现设备';
        renderScanPopover();
        updateToolbarUI();
        return;
      }

      if (state.nodes.length === 0 && state.groups.length === 0) {
        applyScannedTopology(res, 'replace');
      } else {
        scanState.pendingResult = res;
        scanState.open = true;
        renderScanPopover();
        updateToolbarUI();
      }
    } catch (err) {
      if (destroyed) return;
      scanState.scanning = false;
      scanState.error = err?.message || '扫描失败';
      renderScanPopover();
      updateToolbarUI();
    }
  }

  function toggleScanPopover(forceState) {
    scanState.open = forceState !== undefined ? Boolean(forceState) : !scanState.open;
    if (scanState.open) {
      scanState.error = '';
    }
    renderScanPopover();
    updateToolbarUI();
    if (scanState.open && !scanState.scanning && !scanState.pendingResult) {
      const inp = scanPopoverEl.querySelector('[data-scan-cidr]');
      if (inp) requestAnimationFrame(() => inp.focus());
    }
  }

  function renderScanPopover() {
    scanPopoverEl.classList.toggle('is-open', scanState.open);
    if (!scanState.open) return;

    const res = scanState.pendingResult;
    const count = res ? (res.deviceCount ?? res.topology?.nodes?.length ?? 0) : 0;

    let bodyHtml = '';
    if (scanState.scanning) {
      bodyHtml = `
        <input type="text" class="rn-topo-input is-mono" data-scan-cidr value="${escapeHtml(scanState.cidrInput)}" placeholder="自动识别当前网段，如 192.168.1.0/24" disabled />
        <div class="rn-topo-scan-status">
          <span class="rn-topo-pulse-dot"></span>
          <span>扫描中…</span>
        </div>
      `;
    } else if (res) {
      bodyHtml = `
        <div class="rn-topo-scan-result">
          <span>发现 ${count} 台设备</span>
          ${res.cidr ? `<span class="rn-topo-scan-cidr-chip">${escapeHtml(res.cidr)}</span>` : ''}
        </div>
        <div class="rn-topo-scan-actions">
          <button type="button" class="rn-topo-btn-primary" data-scan-merge>合并到画布</button>
          <button type="button" class="rn-topo-btn-soft" data-scan-replace>替换画布</button>
        </div>
      `;
    } else {
      bodyHtml = `
        <input type="text" class="rn-topo-input is-mono" data-scan-cidr value="${escapeHtml(scanState.cidrInput)}" placeholder="自动识别当前网段，如 192.168.1.0/24" />
        ${scanState.error ? `<div class="rn-topo-scan-error">${escapeHtml(scanState.error)}</div>` : ''}
        <div class="rn-topo-scan-actions">
          <button type="button" class="rn-topo-btn-primary" data-scan-start>开始扫描</button>
        </div>
      `;
    }

    scanPopoverEl.innerHTML = `
      <div class="rn-topo-scan-head">
        <div class="rn-topo-scan-title">${getRadarSvg()}<span>局域网扫描</span></div>
        <button type="button" class="rn-topo-insp-close" data-scan-close title="关闭">${UI_SVGS.close}</button>
      </div>
      <div class="rn-topo-scan-body">${bodyHtml}</div>
    `;

    scanPopoverEl.querySelector('[data-scan-close]')?.addEventListener('click', () => {
      scanState.pendingResult = null;
      toggleScanPopover(false);
    });

    const cidrInputEl = scanPopoverEl.querySelector('[data-scan-cidr]');
    cidrInputEl?.addEventListener('input', () => {
      scanState.cidrInput = cidrInputEl.value;
    });
    cidrInputEl?.addEventListener('keydown', (e) => {
      if (e.key === 'Enter') {
        e.preventDefault();
        runLanScan();
      } else if (e.key === 'Escape') {
        e.preventDefault();
        toggleScanPopover(false);
      }
    });

    scanPopoverEl.querySelector('[data-scan-start]')?.addEventListener('click', () => {
      runLanScan();
    });
    scanPopoverEl.querySelector('[data-scan-merge]')?.addEventListener('click', () => {
      if (scanState.pendingResult) applyScannedTopology(scanState.pendingResult, 'merge');
    });
    scanPopoverEl.querySelector('[data-scan-replace]')?.addEventListener('click', () => {
      if (scanState.pendingResult) applyScannedTopology(scanState.pendingResult, 'replace');
    });
  }

  function onRootPointerDownCloseScan(e) {
    if (!scanState.open) return;
    if (e.target.closest('.rn-topo-scan-popover')) return;
    if (e.target.closest('[data-action="lan-scan"]')) return;
    toggleScanPopover(false);
  }
  root.addEventListener('pointerdown', onRootPointerDownCloseScan);

  vpPillEl.addEventListener('click', (e) => {
    const btn = e.target.closest('[data-vp]');
    if (!btn) return;
    const cmd = btn.dataset.vp;
    if (cmd === 'zoom-in') zoomAt(1.18);
    else if (cmd === 'zoom-out') zoomAt(1 / 1.18);
    else if (cmd === 'zoom-reset') {
      const rect = stageEl.getBoundingClientRect();
      const cx = (rect.width / 2 - state.viewport.x) / state.viewport.zoom;
      const cy = (rect.height / 2 - state.viewport.y) / state.viewport.zoom;
      state.viewport.zoom = 1;
      state.viewport.x = rect.width / 2 - cx;
      state.viewport.y = rect.height / 2 - cy;
      applyViewport();
    } else if (cmd === 'fit') {
      fitToView(false);
    } else if (cmd === 'grid') {
      state.showGrid = !state.showGrid;
      applyViewport();
      emitChange();
    }
  });

  // Keyboard Shortcuts
  function isEditingField(target) {
    if (!target) return false;
    const tag = target.tagName;
    return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || target.isContentEditable;
  }

  function onKeyDown(e) {
    if (!document.body.contains(root)) return;
    if (document.querySelector('#modal-root .modal-backdrop, .lightbox-backdrop')) return;
    if (isEditingField(e.target)) return;

    const mod = e.ctrlKey || e.metaKey;
    if (mod && e.key.toLowerCase() === 'z' && !e.shiftKey) {
      e.preventDefault();
      undo();
      return;
    }
    if ((mod && e.key.toLowerCase() === 'y') || (mod && e.shiftKey && e.key.toLowerCase() === 'z')) {
      e.preventDefault();
      redo();
      return;
    }
    if (e.key === 'Delete' || e.key === 'Backspace') {
      if (selection) {
        e.preventDefault();
        deleteSelected();
      }
      return;
    }
    if (e.key === 'Escape') {
      if (scanState.open) {
        toggleScanPopover(false);
        return;
      }
      pendingConnectFrom = null;
      if (tool !== 'select') tool = 'select';
      setSelection(null);
      return;
    }
    if (e.code === 'Space') {
      if (!spacePressed) {
        spacePressed = true;
        stageEl.classList.add('is-panning');
      }
      return;
    }
    if (!mod && e.key.toLowerCase() === 'v') {
      tool = 'select';
      pendingConnectFrom = null;
      renderNodes();
      updateToolbarUI();
    } else if (!mod && e.key.toLowerCase() === 'c') {
      tool = 'connect';
      updateToolbarUI();
    } else if (!mod && e.key.toLowerCase() === 'g') {
      const c = getViewportCenterWorld();
      addGroupAt(c.x, c.y);
    }
  }

  function onKeyUp(e) {
    if (e.code === 'Space') {
      spacePressed = false;
      if (!interaction || interaction.kind !== 'pan') {
        stageEl.classList.remove('is-panning');
      }
    }
  }

  stageEl.addEventListener('pointerdown', onStagePointerDown);
  stageEl.addEventListener('dblclick', onStageDblClick);
  stageEl.addEventListener('wheel', onStageWheel, { passive: false });
  dockListEl.addEventListener('pointerdown', onDockPointerDown);
  window.addEventListener('pointermove', onWindowPointerMove);
  window.addEventListener('pointerup', onWindowPointerUp);
  window.addEventListener('keydown', onKeyDown);
  window.addEventListener('keyup', onKeyUp);

  // Initial render & ResizeObserver smart initial framing
  function maybeInitialFit() {
    if (hasAutoFitted) return;
    const rect = stageEl.getBoundingClientRect();
    if (rect.width <= 80 || rect.height <= 80) return;
    hasAutoFitted = true;
    if (state.nodes.length === 0 && state.groups.length === 0) return;
    const b = getContentBounds();
    const { x: vx, y: vy, zoom } = state.viewport;
    const screenLeft = b.minX * zoom + vx;
    const screenRight = b.maxX * zoom + vx;
    const screenTop = b.minY * zoom + vy;
    const screenBottom = b.maxY * zoom + vy;
    const obscuredByDock = screenLeft < 86;
    const clippedOut = screenRight > rect.width - 16 || screenTop < 12 || screenBottom > rect.height - 68;
    if (initialVpWasDefault || obscuredByDock || clippedOut) {
      fitToView(false);
    }
  }

  renderAll();
  const updateCompactLayout = () => {
    const w = stageEl.clientWidth || root.clientWidth || 0;
    if (w > 0) root.classList.toggle('is-compact', w < 900);
  };

  const resizeObserver = new ResizeObserver(() => {
    updateCompactLayout();
    maybeInitialFit();
  });
  resizeObserver.observe(stageEl);

  updateCompactLayout();
  requestAnimationFrame(() => {
    updateCompactLayout();
    maybeInitialFit();
  });

  // Standalone Export SVG
  function exportSVG() {
    const isDark = theme === 'dark';
    const b = getContentBounds();
    const pad = 56;
    const minX = b.empty ? 0 : b.minX - pad;
    const minY = b.empty ? 0 : b.minY - pad;
    const width = Math.max(480, Math.ceil((b.empty ? 640 : b.maxX - b.minX) + pad * 2));
    const height = Math.max(300, Math.ceil((b.empty ? 360 : b.maxY - b.minY) + pad * 2));

    const bgColor = isDark ? '#161B19' : '#F4F2EC';
    const surfaceColor = isDark ? '#212A26' : '#FCFBF8';
    const borderColor = isDark ? 'rgba(220,236,228,0.12)' : 'rgba(45,58,52,0.10)';
    const badgeBorder = isDark ? 'rgba(220,236,228,0.18)' : 'rgba(45,58,52,0.15)';
    const textPrimary = isDark ? '#E7EFEA' : '#232B27';
    const textSecondary = isDark ? '#9FB0A7' : '#5B6862';
    const textMuted = isDark ? '#6E8077' : '#8B9791';
    const dotColor = isDark ? 'rgba(220,236,228,0.11)' : 'rgba(45,58,52,0.14)';
    const defaultLinkStroke = isDark ? '#7B9489' : '#7B8F86';
    const fontSans = `'Microsoft YaHei UI', 'Segoe UI', sans-serif`;
    const fontMono = `'Cascadia Mono', 'Consolas', monospace`;

    const parts = [];
    parts.push(
      `<svg xmlns="http://www.w3.org/2000/svg" width="${width}" height="${height}" viewBox="${minX.toFixed(1)} ${minY.toFixed(1)} ${width} ${height}">`
    );
    parts.push(`<defs>`);
    parts.push(`
      <pattern id="rn-dot-grid" width="${GRID_SIZE}" height="${GRID_SIZE}" patternUnits="userSpaceOnUse">
        <circle cx="1.2" cy="1.2" r="1.1" fill="${dotColor}"/>
      </pattern>
      <filter id="rn-card-shadow" x="-12%" y="-16%" width="124%" height="145%">
        <feDropShadow dx="0" dy="3" stdDeviation="5" flood-color="${isDark ? '#000000' : '#232B27'}" flood-opacity="${isDark ? '0.32' : '0.08'}"/>
      </filter>
    `);
    parts.push(`</defs>`);

    // Background + Grid
    parts.push(`<rect x="${minX.toFixed(1)}" y="${minY.toFixed(1)}" width="${width}" height="${height}" rx="18" fill="${bgColor}"/>`);
    if (state.showGrid) {
      parts.push(`<rect x="${minX.toFixed(1)}" y="${minY.toFixed(1)}" width="${width}" height="${height}" rx="18" fill="url(#rn-dot-grid)"/>`);
    }

    // 1. Subnet / VLAN Groups
    for (const g of state.groups) {
      const col = adaptColor(g.color || '#4B8B78', isDark);
      const fill = hexToRgba(col, isDark ? 0.11 : 0.065);
      const stroke = hexToRgba(col, isDark ? 0.52 : 0.45);
      parts.push(`<g>`);
      parts.push(
        `<rect x="${g.x}" y="${g.y}" width="${g.w}" height="${g.h}" rx="18" fill="${fill}" stroke="${stroke}" stroke-width="1.5" stroke-dasharray="6 5"/>`
      );
      const titleText = g.title || '子网分组';
      parts.push(
        `<text x="${g.x + 14}" y="${g.y + 23}" font-family="${fontSans}" font-size="12" font-weight="600" fill="${col}">${escapeXml(titleText)}</text>`
      );
      if (g.subnet) {
        const titleW = estimateTextWidth(titleText, 12);
        const cidrW = Math.min(g.w - 28, Math.ceil(estimateTextWidth(g.subnet, 10) + 16));
        const cidrText = truncateToWidth(g.subnet, cidrW - 14, 10);
        const fitsInline = titleW + cidrW + 36 <= g.w;
        const cx = fitsInline ? g.x + 14 + titleW + 10 : g.x + 14;
        const cy = fitsInline ? g.y + 10 : g.y + 30;
        parts.push(
          `<rect x="${cx.toFixed(1)}" y="${cy}" width="${cidrW}" height="19" rx="9.5" fill="${surfaceColor}" stroke="${borderColor}" stroke-width="1"/>`
        );
        parts.push(
          `<text x="${(cx + cidrW / 2).toFixed(1)}" y="${cy + 13}" text-anchor="middle" font-family="${fontMono}" font-size="10" fill="${textSecondary}">${escapeXml(cidrText)}</text>`
        );
      }
      parts.push(`</g>`);
    }

    // 2. Link Paths (badges rendered after cards so they never get sliced by lines or cards)
    const svgRawBadges = [];
    for (const l of state.links) {
      const fromNode = getNodeById(l.from);
      const toNode = getNodeById(l.to);
      if (!fromNode || !toNode) continue;
      const { fp, tp } = resolveAutoPorts(fromNode, l.fromPort, toNode, l.toPort);
      const p1 = getPortPoint(fromNode, fp);
      const p2 = getPortPoint(toNode, tp);
      const geom = computeLinkGeometry(p1, fp, p2, tp, l.style);
      const strokeColor = l.color ? adaptColor(l.color, isDark) : defaultLinkStroke;

      parts.push(`<g>`);
      parts.push(
        `<path d="${geom.d}" fill="none" stroke="${strokeColor}" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round"${l.dashed ? ' stroke-dasharray="6 5"' : ''}/>`
      );
      parts.push(`<circle cx="${p1.x.toFixed(1)}" cy="${p1.y.toFixed(1)}" r="3.2" fill="${strokeColor}"/>`);
      parts.push(`<circle cx="${p2.x.toFixed(1)}" cy="${p2.y.toFixed(1)}" r="3.2" fill="${strokeColor}"/>`);
      parts.push(`</g>`);

      const labelText = formatLinkLabel(l);
      if (labelText) {
        svgRawBadges.push({ id: l.id, text: labelText, mid: geom.mid });
      }
    }

    // 3. Device Cards
    for (const n of state.nodes) {
      const col = adaptColor(n.color || DEVICE_MAP[n.deviceType]?.defaultColor || '#4B8B78', isDark);
      const tint = hexToRgba(col, isDark ? 0.18 : 0.12);
      const statusCol = getStatusColor(n.status, isDark);
      const subtitle = n.ip?.trim() ? n.ip.trim() : (n.role?.trim() || DEVICE_MAP[n.deviceType]?.label || '');
      const isRoleSub = !n.ip?.trim();

      const iconExtracted = extractSvgInner(getDeviceSvg(n.deviceType));
      const textMaxW = NODE_W - 64;
      const nameDisp = truncateToWidth(n.name || '未命名设备', textMaxW - 6, 12.2);
      const subDisp = truncateToWidth(subtitle, textMaxW, 10.2);

      parts.push(`<g transform="translate(${n.x}, ${n.y})">`);
      parts.push(
        `<rect width="${NODE_W}" height="${NODE_H}" rx="14" fill="${surfaceColor}" stroke="${borderColor}" stroke-width="1" filter="url(#rn-card-shadow)"/>`
      );
      parts.push(`<rect x="9" y="16" width="32" height="32" rx="9" fill="${tint}"/>`);
      // Inline nested SVG icon (resolve CSS vars and currentColor for standalone SVG)
      const resolvedInner = iconExtracted.inner
        .replace(/currentColor/g, col)
        .replace(/var\(--bg-surface[^)]*\)/g, surfaceColor);
      parts.push(
        `<svg x="15.5" y="22.5" width="19" height="19" viewBox="${escapeXml(iconExtracted.viewBox)}" color="${col}" fill="none" stroke="${col}" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round">${resolvedInner}</svg>`
      );
      parts.push(
        `<text x="49" y="29" font-family="${fontSans}" font-size="12.2" font-weight="600" fill="${textPrimary}">${escapeXml(nameDisp)}</text>`
      );
      parts.push(
        `<text x="49" y="45.5" font-family="${isRoleSub ? fontSans : fontMono}" font-size="10.2" fill="${isRoleSub ? textMuted : textSecondary}">${escapeXml(subDisp)}</text>`
      );
      if (statusCol) {
        parts.push(
          `<circle cx="${NODE_W - 11.5}" cy="11.5" r="3.5" fill="${statusCol}" stroke="${surfaceColor}" stroke-width="2"/>`
        );
      }
      parts.push(`</g>`);
    }

    // 4. Non-overlapping Solid-Pill Link Badges (cleanly on top)
    const placedSvgBadges = resolveBadgePlacements(svgRawBadges, state.nodes);
    for (const b of placedSvgBadges) {
      const disp = truncateToWidth(b.text, b.w - 14, 9.8);
      const bx = b.x - b.w / 2;
      const by = b.y - b.h / 2;
      parts.push(`<g>`);
      parts.push(
        `<rect x="${bx.toFixed(1)}" y="${by.toFixed(1)}" width="${b.w}" height="${b.h}" rx="10" fill="${surfaceColor}" stroke="${badgeBorder}" stroke-width="1"/>`
      );
      parts.push(
        `<text x="${b.x.toFixed(1)}" y="${(b.y + 3.4).toFixed(1)}" text-anchor="middle" font-family="${fontMono}" font-size="9.8" fill="${textSecondary}">${escapeXml(disp)}</text>`
      );
      parts.push(`</g>`);
    }

    parts.push(`</svg>`);
    return parts.join('\n');
  }

  // Rasterize SVG -> PNG Data URL
  function rasterizeSvgToPng(maxDim = 3200, scale = 2) {
    return new Promise((resolve, reject) => {
      const svgStr = exportSVG();
      const wMatch = svgStr.match(/width="(\d+(?:\.\d+)?)"/);
      const hMatch = svgStr.match(/height="(\d+(?:\.\d+)?)"/);
      const baseW = wMatch ? Number(wMatch[1]) : 800;
      const baseH = hMatch ? Number(hMatch[1]) : 500;
      const effScale = Math.min(scale, maxDim / Math.max(baseW, baseH, 1));
      const outW = Math.max(1, Math.round(baseW * effScale));
      const outH = Math.max(1, Math.round(baseH * effScale));

      const img = new Image();
      img.onload = () => {
        try {
          const canvas = document.createElement('canvas');
          canvas.width = outW;
          canvas.height = outH;
          const c2d = canvas.getContext('2d');
          c2d.fillStyle = theme === 'dark' ? '#161B19' : '#F4F2EC';
          c2d.fillRect(0, 0, outW, outH);
          c2d.drawImage(img, 0, 0, outW, outH);
          resolve(canvas.toDataURL('image/png'));
        } catch (err) {
          reject(err);
        }
      };
      img.onerror = (err) => reject(err);
      img.src = `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svgStr)}`;
    });
  }

  async function exportPNG() {
    return rasterizeSvgToPng(3600, 2);
  }

  async function captureSnapshot() {
    return rasterizeSvgToPng(1200, 2);
  }

  function escMd(s) {
    return String(s ?? '').replace(/\|/g, '\\|').replace(/\r?\n/g, ' ').trim() || '-';
  }

  function exportMarkdown() {
    const lines = [];
    lines.push(`# ${note?.title || '网络与设备拓扑'}`);
    lines.push('');

    if (state.groups.length) {
      lines.push('## 子网 / VLAN 分组');
      lines.push('');
      lines.push('| 分组名称 | 网段 (CIDR) | 包含设备数 |');
      lines.push('| --- | --- | --- |');
      for (const g of state.groups) {
        const inside = state.nodes.filter((n) => {
          const cx = n.x + NODE_W / 2;
          const cy = n.y + NODE_H / 2;
          return cx >= g.x && cx <= g.x + g.w && cy >= g.y && cy <= g.y + g.h;
        }).length;
        lines.push(`| ${escMd(g.title)} | \`${escMd(g.subnet)}\` | ${inside} |`);
      }
      lines.push('');
    }

    lines.push('## 设备清单');
    lines.push('');
    if (state.nodes.length) {
      lines.push('| 设备名称 | 类型 | IP 地址 | MAC 地址 | 角色 | 状态 | 备注 |');
      lines.push('| --- | --- | --- | --- | --- | --- | --- |');
      const statusLabel = Object.fromEntries(STATUS_OPTIONS.map((s) => [s.value, s.label]));
      for (const n of state.nodes) {
        const typeName = DEVICE_MAP[n.deviceType]?.label || n.deviceType;
        const ipCell = n.ip?.trim() ? `\`${escMd(n.ip)}\`` : '-';
        const macCell = n.mac?.trim() ? `\`${escMd(n.mac)}\`` : '-';
        lines.push(
          `| ${escMd(n.name)} | ${escMd(typeName)} | ${ipCell} | ${macCell} | ${escMd(n.role)} | ${escMd(statusLabel[n.status] || n.status)} | ${escMd(n.notes)} |`
        );
      }
    } else {
      lines.push('_暂无设备_');
    }
    lines.push('');
