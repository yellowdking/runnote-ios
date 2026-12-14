        const op = st.opacity ?? (theme === 'dark' ? 0.38 : 0.32);
        const w = Math.max(8, st.width || 16);
        let d = `M ${round1(pts[0][0])} ${round1(pts[0][1])}`;
        if (pts.length === 1) {
          d += ` L ${round1(pts[0][0] + 0.1)} ${round1(pts[0][1])}`;
        } else if (pts.length === 2) {
          d += ` L ${round1(pts[1][0])} ${round1(pts[1][1])}`;
        } else {
          for (let i = 1; i < pts.length - 1; i++) {
            const mx = (pts[i][0] + pts[i + 1][0]) * 0.5;
            const my = (pts[i][1] + pts[i + 1][1]) * 0.5;
            d += ` Q ${round1(pts[i][0])} ${round1(pts[i][1])} ${round1(mx)} ${round1(my)}`;
          }
          const last = pts[pts.length - 1];
          d += ` L ${round1(last[0])} ${round1(last[1])}`;
        }
        parts.push(
          `<path d="${d}" fill="none" stroke="${color}" stroke-width="${round1(w)}" stroke-linecap="round" stroke-linejoin="round" opacity="${round2(op)}"/>`
        );
      } else {
        const outline = buildTaperedStrokeOutline(pts, st.width);
        if (!outline) continue;
        if (outline.dot) {
          parts.push(`<circle cx="${round1(outline.x)}" cy="${round1(outline.y)}" r="${round2(outline.r)}" fill="${color}"/>`);
        } else {
          const d =
            'M ' +
            outline.poly.map((p) => `${round1(p[0])} ${round1(p[1])}`).join(' L ') +
            ' Z';
          parts.push(`<path d="${d}" fill="${color}"/>`);
        }
      }
    }

    for (const sh of state.shapes) {
      const color = resolveColor(sh.color, theme);
      const sw = sh.width || 3;
      if (sh.kind === 'rect') {
        const x = Math.min(sh.x, sh.x + sh.w);
        const y = Math.min(sh.y, sh.y + sh.h);
        const w = Math.abs(sh.w);
        const h = Math.abs(sh.h);
        const r = Math.min(sh.radius ?? 14, w / 2, h / 2);
        const fillAttr = !sh.fill
          ? 'fill="none"'
          : hasExplicitAlpha(sh.fill)
          ? `fill="${escapeXml(sh.fill)}"`
          : `fill="${resolveColor(sh.fill, theme)}" fill-opacity="0.12"`;
        parts.push(`<rect x="${round1(x)}" y="${round1(y)}" width="${round1(w)}" height="${round1(h)}" rx="${round1(r)}" ${fillAttr} stroke="${color}" stroke-width="${sw}"/>`);
      } else if (sh.kind === 'ellipse') {
        const x = Math.min(sh.x, sh.x + sh.w);
        const y = Math.min(sh.y, sh.y + sh.h);
        const w = Math.abs(sh.w);
        const h = Math.abs(sh.h);
        const fillAttr = !sh.fill
          ? 'fill="none"'
          : hasExplicitAlpha(sh.fill)
          ? `fill="${escapeXml(sh.fill)}"`
          : `fill="${resolveColor(sh.fill, theme)}" fill-opacity="0.12"`;
        parts.push(`<ellipse cx="${round1(x + w / 2)}" cy="${round1(y + h / 2)}" rx="${round1(w / 2)}" ry="${round1(h / 2)}" ${fillAttr} stroke="${color}" stroke-width="${sw}"/>`);
      } else if (sh.kind === 'line' || sh.kind === 'arrow') {
        parts.push(
          `<line x1="${round1(sh.x1)}" y1="${round1(sh.y1)}" x2="${round1(sh.x2)}" y2="${round1(sh.y2)}" stroke="${color}" stroke-width="${sw}" stroke-linecap="round"/>`
        );
        if (sh.kind === 'arrow') {
          const angle = Math.atan2(sh.y2 - sh.y1, sh.x2 - sh.x1);
          const len = Math.hypot(sh.x2 - sh.x1, sh.y2 - sh.y1);
          const headLen = Math.min(Math.max(11, sw * 3.4), Math.max(8, len * 0.45));
          const spread = Math.PI / 6.2;
          const p1x = round1(sh.x2 - headLen * Math.cos(angle - spread));
          const p1y = round1(sh.y2 - headLen * Math.sin(angle - spread));
          const p2x = round1(sh.x2 - headLen * Math.cos(angle + spread));
          const p2y = round1(sh.y2 - headLen * Math.sin(angle + spread));
          parts.push(
            `<polyline points="${p1x},${p1y} ${round1(sh.x2)},${round1(sh.y2)} ${p2x},${p2y}" fill="none" stroke="${color}" stroke-width="${sw}" stroke-linecap="round" stroke-linejoin="round"/>`
          );
        }
      } else if (sh.kind === 'text') {
        const fontSize = sh.fontSize || 16;
        const lh = fontSize * 1.45;
        ctx2d.save();
        ctx2d.font = `500 ${fontSize}px ${CANVAS_FONT_SANS}`;
        const lines = wrapTextLines(ctx2d, sh.text || '', Math.max(60, sh.w || 240));
        ctx2d.restore();
        const tspans = lines
          .map(
            (ln, i) =>
              `<tspan x="${round1(sh.x + 6)}" y="${round1(sh.y + 4 + fontSize * 0.88 + i * lh)}">${escapeXml(ln)}</tspan>`
          )
          .join('');
        parts.push(
          `<text fill="${color}" font-size="${fontSize}" font-weight="500" font-family="${SVG_FONT_SANS}">${tspans}</text>`
        );
      }
    }

    parts.push('</g></svg>');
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
    window.removeEventListener('pointermove', onWindowPointerMove);
    window.removeEventListener('pointerup', onWindowPointerUp);
    window.removeEventListener('pointercancel', onWindowPointerCancel);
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
