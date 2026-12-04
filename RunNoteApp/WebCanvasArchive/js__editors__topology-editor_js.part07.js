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

    lines.push('## 网络连接关系');
    lines.push('');
    if (state.links.length) {
      lines.push('| 源设备 | 目标设备 | 带宽 | VLAN | 标签 | 线型 |');
      lines.push('| --- | --- | --- | --- | --- | --- |');
      for (const l of state.links) {
        const fromName = getNodeById(l.from)?.name || l.from;
        const toName = getNodeById(l.to)?.name || l.to;
        const styleName = `${l.style === 'curved' ? '曲线' : '折线'}${l.dashed ? '（虚线）' : ''}`;
        lines.push(
          `| ${escMd(fromName)} | ${escMd(toName)} | ${escMd(l.bandwidth)} | ${escMd(l.vlan)} | ${escMd(l.label)} | ${styleName} |`
        );
      }
    } else {
      lines.push('_暂无连线_');
    }
    lines.push('');
    return lines.join('\n');
  }

  function setTheme(nextTheme) {
    theme = nextTheme === 'dark' ? 'dark' : 'light';
    root.dataset.theme = theme;
    renderAll();
    if (selection) renderInspector(false);
  }

  function destroy() {
    destroyed = true;
    clearTimeout(inspectorDirtyTimer);
    resizeObserver.disconnect();
    root.removeEventListener('pointerdown', onRootPointerDownCloseScan);
    stageEl.removeEventListener('pointerdown', onStagePointerDown);
    stageEl.removeEventListener('dblclick', onStageDblClick);
    stageEl.removeEventListener('wheel', onStageWheel);
    dockListEl.removeEventListener('pointerdown', onDockPointerDown);
    window.removeEventListener('pointermove', onWindowPointerMove);
    window.removeEventListener('pointerup', onWindowPointerUp);
    window.removeEventListener('pointercancel', onWindowPointerCancel);
    window.removeEventListener('blur', onWindowPointerCancel);
    window.removeEventListener('keydown', onKeyDown);
    window.removeEventListener('keyup', onKeyUp);
    if (dragGhostEl) {
      dragGhostEl.remove();
      dragGhostEl = null;
    }
    container.innerHTML = '';
  }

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
