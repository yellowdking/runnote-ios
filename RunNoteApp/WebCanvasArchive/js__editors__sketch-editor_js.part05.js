    return parts.join('');
  }

  /* ---------- Public Contract Methods ---------- */

  function getContent() {
    if (activeTextEditor && activeTextEditor.blurPending) {
      commitTextEditor(false);
    }
    let shapesOut = deepClone(state.shapes);
    if (activeTextEditor) {
      const { el, shape, isNew } = activeTextEditor;
      const liveText = el.value.trimEnd();
      if (!liveText.trim()) {
        if (!isNew) {
          shapesOut = shapesOut.filter((s) => s.id !== shape.id);
        }
      } else {
        const draftShape = { ...deepClone(shape), text: liveText };
        const measured = measureTextBoxBounds(draftShape);
        draftShape.w = measured.w;
        draftShape.h = measured.h;
        if (isNew) {
          shapesOut.push(draftShape);
        } else {
          shapesOut = shapesOut.map((s) => (s.id === shape.id ? draftShape : s));
        }
      }
    }
    return {
      background: state.background,
      viewport: {
        x: round1(state.viewport.x),
        y: round1(state.viewport.y),
        zoom: round2(state.viewport.zoom),
      },
      strokes: deepClone(state.strokes),
      shapes: shapesOut,
    };
  }

  function setTheme(nextTheme) {
    theme = nextTheme === 'dark' ? 'dark' : 'light';
    root.dataset.theme = theme;
    updateToolbarUI();
    scheduleRender();
  }

  function undo() {
    commitTextEditor();
    if (historyIndex > 0) restoreHistory(historyIndex - 1);
  }

  function redo() {
    commitTextEditor();
    if (historyIndex < history.length - 1) restoreHistory(historyIndex + 1);
  }

  function destroy() {
    commitTextEditor(false);
    destroyed = true;
    if (rafId) cancelAnimationFrame(rafId);
    resizeObserver.disconnect();
    window.removeEventListener('resize', resizeCanvas);
    window.removeEventListener('blur', onWindowBlur);
    document.removeEventListener('click', onDocClick);
    window.removeEventListener('keydown', onKeyDown);
    window.removeEventListener('keyup', onKeyUp);
    container.innerHTML = '';
  }

  // Initialize history & first render
  pushHistory(false);
  resizeCanvas();
  // Auto-fit on first mount if viewport is default (0,0,1) and content exists outside view
  if (
    state.viewport.x === 0 &&
    state.viewport.y === 0 &&
    state.viewport.zoom === 1 &&
    (state.strokes.length > 0 || state.shapes.length > 0)
  ) {
    requestAnimationFrame(() => {
      if (!destroyed) fitToContent();
    });
  }

  return {
    getContent,
    setTheme,
    exportPNG,
    exportSVG,
    exportMarkdown: async () => null,
    captureSnapshot,
    undo,
    redo,
    destroy,
  };
}
