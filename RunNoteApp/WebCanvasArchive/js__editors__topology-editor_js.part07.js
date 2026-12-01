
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
