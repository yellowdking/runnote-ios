/**
 * RunNote iOS — WebCanvas Host Bridge (`runnote-app://local/`)
 *
 * Bridges SwiftUI (`WKScriptMessageHandlerWithReply` "runnoteBridge") <->
 * Desktop canvas engines (`sketch-editor.js`, `mindmap-editor.js`, `topology-editor.js`)
 * with iOS-grade touch hardening:
 *  - Offscreen `<canvas>` pixel-area clamp (<= 3840px edge, <= 12,000,000 px^2) to prevent WebKit `data:,` OOM
 *  - Native clipboard bridge (`navigator.clipboard.writeText` -> `UIPasteboard`)
 *  - 80ms tentative single-finger stroke rollback on Sketch (Apple Pencil `pointerType === 'pen'` zero-latency bypass)
 *  - Smooth 2-finger centroid pinch-zoom & pan + 2->1 finger lift re-anchoring without jump
 *  - Self-built <280ms / <18px double-tap state machine -> synthetic `dblclick`
 *  - `visualViewport` keyboard height tracking + synchronous `__runnoteFlushNow()` before navigation/background
 */

import icons from './vendor/js/icons.js';

const EDITOR_MODULES = {
  sketch: './vendor/js/editors/sketch-editor.js',
  mindmap: './vendor/js/editors/mindmap-editor.js',
  topology: './vendor/js/editors/topology-editor.js',
};

const MAX_CANVAS_EDGE = 3840;
const MAX_CANVAS_AREA = 12_000_000;

/* ---------- 0. Safe PointerCapture & IME Guard for WebKit ---------- */
(function installPointerCaptureSafetyGuard() {
  const origSet = Element.prototype.setPointerCapture;
  if (typeof origSet === 'function') {
    Element.prototype.setPointerCapture = function safeSetPointerCapture(pointerId) {
      try {
        return origSet.call(this, pointerId);
      } catch (err) {
        if (err && err.name === 'NotFoundError') return;
        throw err;
      }
    };
  }
  const origRel = Element.prototype.releasePointerCapture;
  if (typeof origRel === 'function') {
    Element.prototype.releasePointerCapture = function safeReleasePointerCapture(pointerId) {
      try {
        return origRel.call(this, pointerId);
      } catch (err) {
        if (err && err.name === 'NotFoundError') return;
        throw err;
      }
    };
  }
})();

window.addEventListener(
  'keydown',
  (e) => {
    if (!(e.isComposing || e.keyCode === 229)) return;
    const t = e.target;
    const isField =
      t &&
      (t.tagName === 'INPUT' || t.tagName === 'TEXTAREA' || t.tagName === 'SELECT' || t.isContentEditable);
    if (!isField) return;
    if (e.key === 'Enter' || e.key === 'Escape' || e.key === 'Tab') {
      e.stopImmediatePropagation();
    }
  },
  { capture: true }
);

/* ---------- 1. WebKit Offscreen Canvas Area Guard (<= 4096px / 12MP) ---------- */
(function installOffscreenCanvasGuard() {
  const origGetContext = HTMLCanvasElement.prototype.getContext;
  HTMLCanvasElement.prototype.getContext = function patchedGetContext(type, ...rest) {
    if (type === '2d' && !this.isConnected && !this.__rnClamped) {
      const w = Number(this.width) || 0;
      const h = Number(this.height) || 0;
      if (w > MAX_CANVAS_EDGE || h > MAX_CANVAS_EDGE || w * h > MAX_CANVAS_AREA) {
        const sEdge = Math.min(MAX_CANVAS_EDGE / w, MAX_CANVAS_EDGE / h);
        const sArea = Math.sqrt(MAX_CANVAS_AREA / (w * h));
        const scale = Math.min(1, sEdge, sArea);
        this.__rnClamped = true;
        this.width = Math.max(1, Math.round(w * scale));
        this.height = Math.max(1, Math.round(h * scale));
        const ctx2d = origGetContext.call(this, type, ...rest);
        if (ctx2d) {
          ctx2d.scale(scale, scale);
        }
        return ctx2d;
      }
    }
    return origGetContext.call(this, type, ...rest);
  };
})();

/* ---------- 2. Native WKWebView Reply Bridge ---------- */
async function postNative(action, payload = {}) {
  const handler = window.webkit?.messageHandlers?.runnoteBridge;
  if (!handler || typeof handler.postMessage !== 'function') {
    return { ok: false, error: '未连接原生桥接' };
  }
  try {
    const res = await handler.postMessage({ action, ...payload });
    if (res && typeof res === 'object') return res;
    return { ok: true, data: res };
  } catch (err) {
    return { ok: false, error: err?.message || '操作失败' };
  }
}

/* Override navigator.clipboard.writeText for custom scheme (`runnote-app://`) */
(function installNativeClipboard() {
  const writeText = async (text) => {
    await postNative('copyText', { text: String(text ?? '') });
  };
  try {
    if (navigator.clipboard) {
      navigator.clipboard.writeText = writeText;
    } else {
      Object.defineProperty(navigator, 'clipboard', {
        configurable: true,
        value: { writeText },
      });
    }
  } catch {
    // Ignore read-only descriptor fallback
  }
})();

/* ---------- 3. VisualViewport Keyboard Adaptation & Scroll Lock ---------- */
function syncVisualViewport() {
  const vv = window.visualViewport;
  if (vv) {
    document.documentElement.style.setProperty('--rn-vv-height', `${Math.round(vv.height)}px`);
  }
  if (window.scrollX !== 0 || window.scrollY !== 0) {
    window.scrollTo(0, 0);
  }
}
window.visualViewport?.addEventListener('resize', syncVisualViewport);
window.visualViewport?.addEventListener('scroll', syncVisualViewport);
window.addEventListener('resize', syncVisualViewport, { passive: true });
window.addEventListener('scroll', () => {
  if (window.scrollX !== 0 || window.scrollY !== 0) window.scrollTo(0, 0);
}, { passive: true });
syncVisualViewport();

/* ---------- 4. Active Editor State ---------- */
const mountEl = document.getElementById('canvas-stage-mount');
let resizeRafId = 0;
let lastObservedSize = { w: 0, h: 0 };
if (typeof ResizeObserver === 'function' && mountEl) {
  const ro = new ResizeObserver((entries) => {
    const rect = entries[0]?.contentRect;
    if (!rect) return;
    const w = Math.round(rect.width);
    const h = Math.round(rect.height);
    if (w <= 0 || h <= 0 || (w === lastObservedSize.w && h === lastObservedSize.h)) return;
    lastObservedSize = { w, h };
    syncVisualViewport();
    if (resizeRafId) cancelAnimationFrame(resizeRafId);
    resizeRafId = requestAnimationFrame(() => {
      resizeRafId = 0;
      window.dispatchEvent(new Event('resize'));
    });
  });
  ro.observe(mountEl);
}
let currentNote = null;
let currentType = 'sketch';
let currentTheme = 'light';
let currentReadOnly = false;
let editorInstance = null;
let dirtyFlag = false;
let changeDebounceTimer = null;

const bridgeApi = {
  async scan_lan_topology(cidr = null) {
    return await postNative('scanLanTopology', { cidr: cidr || '' });
  },
  async ocr_recognize_data_url(dataUrl, noteId = null, updateIndex = true, fmt = 'text') {
    return await postNative('ocrDataUrl', {
      dataUrl: String(dataUrl || ''),
      noteId: noteId || currentNote?.id || '',
      updateIndex: Boolean(updateIndex),
      format: String(fmt || 'text'),
    });
  },
  async save_asset(dataUrl, mime = 'image/png') {
    return await postNative('saveAsset', { dataUrl: String(dataUrl || ''), mime });
  },
  async getAssetUrl(assetId) {
    if (!assetId) return '';
    return `runnote-app://local/assets/${encodeURIComponent(assetId)}`;
  },
};

function emitChangeDebounced() {
  dirtyFlag = true;
  if (changeDebounceTimer) clearTimeout(changeDebounceTimer);
  changeDebounceTimer = setTimeout(() => {
    changeDebounceTimer = null;
    if (!editorInstance || !currentNote) return;
    try {
      const content = editorInstance.getContent();
      dirtyFlag = false;
      postNative('onChange', { noteId: currentNote.id, content });
    } catch {}
  }, 380);
}

/* ---------- 5. Touch Pinch/Pan, 80ms Tentative Stroke & <280ms Double-Tap ---------- */
let resetGestureOrchestrator = () => {};
(function installTouchGestureOrchestrator() {
  const activePointers = new Map(); // pointerId -> { x, y, startX, startY, downTs, type }
  let gestureMode = 'idle'; // 'idle' | 'tentative' | 'single' | 'multitouch'
  let tentativeBuffer = []; // buffered raw event clones for 80ms sketch finger window
  let tentativeTimer = null;
  let isReplaying = false;

  let lastCentroid = null;
  let lastSpan = 0;
  let topoZoomAccum = 1;

  let lastTap = { ts: 0, x: 0, y: 0, target: null };

  resetGestureOrchestrator = () => {
    discardTentativeBuffer();
    activePointers.clear();
    gestureMode = 'idle';
    lastCentroid = null;
    lastSpan = 0;
    topoZoomAccum = 1;
    lastTap = { ts: 0, x: 0, y: 0, target: null };
  };

  function isInteractiveUiControl(el) {
    if (!el || !(el instanceof Element)) return false;
    return Boolean(
      el.closest(
        'button, input, textarea, select, label, a, [contenteditable="true"], ' +
          '.rn-sketch-toolbar, .rn-sketch-popover, .rn-sketch-viewport-pill, .rn-sketch-selection-pill, ' +
          '.rn-mm-toolbar, .rn-mm-popover, .rn-mm-viewport-pill, ' +
          '.rn-topo-toolbar, .rn-topo-dock, .rn-topo-viewport-pill, .rn-topo-modal, .rn-topo-inspector, .rn-topo-scan-popover'
      )
    );
  }

  function getSketchActiveTool() {
    return mountEl.querySelector('.rn-sketch-root')?.dataset?.tool || 'pen';
  }

  function needsSketchTentativeBuffer() {
    const t = getSketchActiveTool();
    return t === 'pen' || t === 'highlighter' || t === 'eraser';
  }

  function isReadOnlyViewportControl(el) {
    if (!el || !(el instanceof Element)) return false;
    return Boolean(el.closest('.rn-sketch-viewport-pill, .rn-mm-viewport-pill, .rn-topo-viewport-pill'));
  }

  function findZoomStageTarget() {
    if (currentType === 'sketch') return mountEl.querySelector('canvas');
    if (currentType === 'mindmap') return mountEl.querySelector('.rn-mm-stage');
    if (currentType === 'topology') return mountEl.querySelector('.rn-topo-stage');
    return mountEl.firstElementChild;
  }

  function clonePointerInit(e, overrideType = null) {
    return {
      bubbles: true,
      cancelable: true,
      composed: true,
      pointerId: e.pointerId,
      pointerType: overrideType || e.pointerType || 'touch',
      isPrimary: e.isPrimary,
      clientX: e.clientX,
      clientY: e.clientY,
      screenX: e.screenX,
      screenY: e.screenY,
      button: 0,
      buttons: e.type === 'pointerup' || e.type === 'pointercancel' ? 0 : 1,
      pressure: e.pressure || 0.5,
      width: e.width || 1,
      height: e.height || 1,
      ctrlKey: Boolean(e.ctrlKey),
      shiftKey: Boolean(e.shiftKey),
      altKey: Boolean(e.altKey),
      metaKey: Boolean(e.metaKey),
    };
  }

  function flushTentativeBuffer() {
    if (tentativeTimer) {
      clearTimeout(tentativeTimer);
      tentativeTimer = null;
    }
    if (!tentativeBuffer.length) return;
    const queue = tentativeBuffer;
    tentativeBuffer = [];
    const anchorTarget = queue[0]?.target?.isConnected ? queue[0].target : null;
    isReplaying = true;
    try {
      for (const item of queue) {
        const target =
          anchorTarget ||
          (item.target?.isConnected
            ? item.target
            : document.elementFromPoint(item.init.clientX, item.init.clientY) || mountEl);
        target.dispatchEvent(new PointerEvent(item.type, item.init));
      }
    } finally {
      isReplaying = false;
    }
  }

  function discardTentativeBuffer() {
    if (tentativeTimer) {
      clearTimeout(tentativeTimer);
      tentativeTimer = null;
    }
    tentativeBuffer = [];
  }

  function cancelDownstreamActivePointers(excludePointerId = null) {
    const stage = findZoomStageTarget();
    if (!stage) return;
    isReplaying = true;
    try {
      for (const [pid, info] of activePointers.entries()) {
        if (excludePointerId !== null && pid === excludePointerId) continue;
        // Dispatch pointercancel so mindmap/topology abort drag cleanly without committing node moves
        stage.dispatchEvent(
          new PointerEvent('pointercancel', {
            bubbles: true,
            cancelable: true,
            pointerId: pid,
            pointerType: info.type,
            clientX: info.x,
            clientY: info.y,
            button: 0,
            buttons: 0,
          })
        );
      }
    } finally {
      isReplaying = false;
    }
  }

  function computeMultiMetrics() {
    const pts = Array.from(activePointers.values());
    if (pts.length === 0) return null;
    let sx = 0;
    let sy = 0;
    for (const p of pts) {
      sx += p.x;
      sy += p.y;
    }
    const cx = sx / pts.length;
    const cy = sy / pts.length;
    let span = 0;
    if (pts.length >= 2) {
      span = Math.hypot(pts[0].x - pts[1].x, pts[0].y - pts[1].y);
    }
    return { count: pts.length, cx, cy, span };
  }

  function dispatchWheelPanAndZoom(cx, cy, panDx, panDy, zoomRatio) {
    const stage = findZoomStageTarget();
    if (!stage) return;

    if (Math.abs(panDx) > 0.1 || Math.abs(panDy) > 0.1) {
      stage.dispatchEvent(
        new WheelEvent('wheel', {
          bubbles: true,
          cancelable: true,
          clientX: cx,
          clientY: cy,
          deltaX: -panDx,
          deltaY: -panDy,
          ctrlKey: false,
        })
      );
    }

    if (zoomRatio && Math.abs(zoomRatio - 1) > 0.002) {
      if (currentType === 'topology') {
        topoZoomAccum *= zoomRatio;
        while (topoZoomAccum >= 1.08) {
          stage.dispatchEvent(
            new WheelEvent('wheel', {
              bubbles: true,
              cancelable: true,
              clientX: cx,
              clientY: cy,
              deltaY: -10,
              ctrlKey: true,
            })
          );
          topoZoomAccum /= 1.1;
        }
        while (topoZoomAccum <= 1 / 1.08) {
          stage.dispatchEvent(
            new WheelEvent('wheel', {
              bubbles: true,
              cancelable: true,
              clientX: cx,
              clientY: cy,
              deltaY: 10,
              ctrlKey: true,
            })
          );
          topoZoomAccum *= 1.1;
        }
      } else {
        const deltaY = -Math.log(zoomRatio) / 0.0018;
        stage.dispatchEvent(
          new WheelEvent('wheel', {
            bubbles: true,
            cancelable: true,
            clientX: cx,
            clientY: cy,
            deltaY,
            ctrlKey: true,
          })
        );
      }
    }
  }

  mountEl.addEventListener(
    'pointerdown',
    (e) => {
      if (isReplaying) return;
      if (currentReadOnly) {
        if (isReadOnlyViewportControl(e.target)) return;
        e.stopImmediatePropagation();
        e.preventDefault();
        activePointers.set(e.pointerId, {
          x: e.clientX,
          y: e.clientY,
          startX: e.clientX,
          startY: e.clientY,
          downTs: performance.now(),
          type: e.pointerType || 'touch',
        });
        gestureMode = 'multitouch';
        const m = computeMultiMetrics();
        lastCentroid = m ? { x: m.cx, y: m.cy } : null;
        lastSpan = m && m.count >= 2 ? m.span : 0;
        topoZoomAccum = 1;
        return;
      }
      // Apple Pencil ('pen') or mouse passes straight through with 0ms latency!
      if (e.pointerType === 'pen' || e.pointerType === 'mouse') return;
      if (isInteractiveUiControl(e.target)) return;

      activePointers.set(e.pointerId, {
        x: e.clientX,
        y: e.clientY,
        startX: e.clientX,
        startY: e.clientY,
        downTs: performance.now(),
        type: e.pointerType || 'touch',
      });

      if (activePointers.size >= 2) {
        // Transition cleanly into 2-finger pinch/pan!
        e.stopImmediatePropagation();
        e.preventDefault();
        if (gestureMode === 'tentative') {
          discardTentativeBuffer();
        } else if (gestureMode === 'single') {
          cancelDownstreamActivePointers(e.pointerId);
        }
        gestureMode = 'multitouch';
        const m = computeMultiMetrics();
        lastCentroid = m ? { x: m.cx, y: m.cy } : null;
        lastSpan = m ? m.span : 0;
        topoZoomAccum = 1;
        return;
      }

      // First touch finger down: only buffer freehand draw/erase tools (80ms tentative rollback)
      // so select/text/shape keep 0ms trusted passthrough & focus() behavior.
      if (currentType === 'sketch' && needsSketchTentativeBuffer()) {
        e.stopImmediatePropagation();
        e.preventDefault();
        gestureMode = 'tentative';
        tentativeBuffer = [{ type: 'pointerdown', target: e.target, init: clonePointerInit(e) }];
        tentativeTimer = setTimeout(() => {
          if (gestureMode === 'tentative' && activePointers.size === 1) {
            gestureMode = 'single';
            flushTentativeBuffer();
          }
        }, 80);
      } else {
        gestureMode = 'single';
      }
    },
    { capture: true, passive: false }
  );

  window.addEventListener(
    'pointermove',
    (e) => {
      if (isReplaying) return;
      const rec = activePointers.get(e.pointerId);
      if (!rec) return;

      rec.x = e.clientX;
      rec.y = e.clientY;

      if (gestureMode === 'multitouch') {
        e.stopImmediatePropagation();
        e.preventDefault();
        const m = computeMultiMetrics();
        if (!m) return;
        const panDx = lastCentroid ? m.cx - lastCentroid.x : 0;
        const panDy = lastCentroid ? m.cy - lastCentroid.y : 0;
        const zoomRatio = m.count >= 2 && lastSpan > 12 && m.span > 12 ? m.span / lastSpan : 1;
        dispatchWheelPanAndZoom(m.cx, m.cy, panDx, panDy, zoomRatio);
        lastCentroid = { x: m.cx, y: m.cy };
        if (m.count >= 2) lastSpan = m.span;
        return;
      }

      if (gestureMode === 'tentative') {
        e.stopImmediatePropagation();
        e.preventDefault();
        tentativeBuffer.push({ type: 'pointermove', target: e.target, init: clonePointerInit(e) });
        const dist = Math.hypot(rec.x - rec.startX, rec.y - rec.startY);
        if (dist >= 24 && activePointers.size === 1) {
          gestureMode = 'single';
          flushTentativeBuffer();
        }
      }
    },
    { capture: true, passive: false }
  );

  mountEl.addEventListener(
    'touchmove',
    (e) => {
      if (currentReadOnly) {
        if (!isReadOnlyViewportControl(e.target) && e.cancelable) e.preventDefault();
        return;
      }
      if (isInteractiveUiControl(e.target)) return;
      if (currentType === 'sketch' || e.target?.tagName === 'CANVAS') {
        if (e.cancelable) e.preventDefault();
      }
    },
    { capture: true, passive: false }
  );

  function handlePointerEnd(e) {
    if (isReplaying) return;
    const rec = activePointers.get(e.pointerId);
    if (!rec) return;
    activePointers.delete(e.pointerId);

    if (gestureMode === 'multitouch') {
      e.stopImmediatePropagation();
      e.preventDefault();
      if (activePointers.size === 0) {
        gestureMode = 'idle';
        lastCentroid = null;
        lastSpan = 0;
        topoZoomAccum = 1;
        if (!currentReadOnly) emitChangeDebounced();
      } else {
        // Re-anchor centroid to remaining finger(s) so 2->1 finger lift never jumps!
        const m = computeMultiMetrics();
        lastCentroid = m ? { x: m.cx, y: m.cy } : null;
        lastSpan = m && m.count >= 2 ? m.span : 0;
      }
      return;
    }

    if (gestureMode === 'tentative') {
      e.stopImmediatePropagation();
      e.preventDefault();
      tentativeBuffer.push({ type: e.type, target: e.target, init: clonePointerInit(e) });
      gestureMode = 'idle';
      flushTentativeBuffer();
    } else if (activePointers.size === 0) {
      gestureMode = 'idle';
    }

    // Self-built <320ms / <24px double-tap state machine -> synthetic `dblclick`
    if (e.type === 'pointerup' && activePointers.size === 0) {
      const now = performance.now();
      const tapDur = now - rec.downTs;
      const moveDist = Math.hypot(e.clientX - rec.startX, e.clientY - rec.startY);
      if (tapDur < 300 && moveDist < 18) {
        const dt = now - lastTap.ts;
        const dPos = Math.hypot(e.clientX - lastTap.x, e.clientY - lastTap.y);
        if (dt > 25 && dt < 320 && dPos < 24) {
          lastTap = { ts: 0, x: 0, y: 0, target: null };
          const hitEl = document.elementFromPoint(e.clientX, e.clientY) || e.target;
          hitEl?.dispatchEvent(
            new MouseEvent('dblclick', {
              bubbles: true,
              cancelable: true,
              clientX: e.clientX,
              clientY: e.clientY,
              view: window,
            })
          );
        } else {
          lastTap = { ts: now, x: e.clientX, y: e.clientY, target: e.target };
        }
      }
    }
  }

  window.addEventListener('pointerup', handlePointerEnd, { capture: true, passive: false });
  window.addEventListener('pointercancel', handlePointerEnd, { capture: true, passive: false });

  for (const evtName of ['dblclick', 'keydown', 'keyup', 'paste', 'cut', 'drop', 'contextmenu']) {
    window.addEventListener(
      evtName,
      (e) => {
        if (!currentReadOnly) return;
        e.stopImmediatePropagation();
        e.preventDefault();
      },
      { capture: true }
    );
  }

  window.addEventListener(
    'click',
    (e) => {
      if (!currentReadOnly || isReadOnlyViewportControl(e.target)) return;
      e.stopImmediatePropagation();
      e.preventDefault();
    },
    { capture: true }
  );
})();

/* ---------- 6. Global Entry Points Called by Swift `WebCanvasView` ---------- */
window.__runnoteMountNote = async function mountNote(notePayload, theme = 'light', opts = {}) {
  resetGestureOrchestrator();
  currentTheme = 'light';
  currentReadOnly = Boolean(opts && opts.readOnly);
  document.documentElement.setAttribute('data-theme', 'light');
  document.documentElement.setAttribute('data-readonly', currentReadOnly ? 'true' : 'false');

  if (changeDebounceTimer) {
    clearTimeout(changeDebounceTimer);
    changeDebounceTimer = null;
  }
  if (editorInstance?.destroy) {
    try {
      editorInstance.destroy();
    } catch {}
  }
  editorInstance = null;
  mountEl.innerHTML = '';

  currentNote = notePayload || { id: '', type: 'sketch', title: '', content: {} };
  currentType = EDITOR_MODULES[currentNote.type] ? currentNote.type : 'sketch';
  dirtyFlag = false;

  const mod = await import(EDITOR_MODULES[currentType]);
  editorInstance = mod.createEditor(mountEl, structuredClone(currentNote), {
    api: bridgeApi,
    icons,
    theme: currentTheme,
    readOnly: currentReadOnly,
    onChange(nextContent) {
      if (currentReadOnly) return;
      currentNote.content = nextContent;
      emitChangeDebounced();
    },
    onNotify(message, kind = 'info') {
      postNative('onNotify', { message: String(message || ''), kind });
    },
    async onCreateTextFromOcr(title, text) {
      await postNative('createTextFromOcr', {
        title: String(title || ''),
        text: String(text || ''),
      });
    },
  });
  return { ok: true };
};

window.__runnoteSetTheme = function setTheme(theme) {
  currentTheme = 'light';
  document.documentElement.setAttribute('data-theme', 'light');
  editorInstance?.setTheme?.('light');
  return true;
};

window.__runnoteFitView = function fitView() {
  const fitBtn = mountEl.querySelector(
    '.rn-topo-vp-btn[data-vp="fit"], .rn-sketch-viewport-pill button[title*="适配"], .rn-mm-viewport-pill button[title*="适配"]'
  );
  fitBtn?.click?.();
  return Boolean(fitBtn);
};

window.__runnoteFlushNow = async function flushNow() {
  if (changeDebounceTimer) {
    clearTimeout(changeDebounceTimer);
    changeDebounceTimer = null;
  }
  if (!editorInstance || !currentNote) return null;
  try {
    const activeEl = document.activeElement;
    if (
      activeEl &&
      (activeEl.tagName === 'INPUT' || activeEl.tagName === 'TEXTAREA' || activeEl.isContentEditable)
    ) {
      activeEl.blur();
      // Allow sketch-editor's setTimeout(..., 0) blur commit to settle before reading getContent()
      await new Promise((resolve) => setTimeout(resolve, 0));
    }
    if (!dirtyFlag) return null;
    const content = editorInstance.getContent();
    dirtyFlag = false;
    return JSON.stringify({ noteId: currentNote.id, content });
  } catch {
    return null;
  }
};

window.__runnoteUndo = function undo() {
  editorInstance?.undo?.();
};

window.__runnoteRedo = function redo() {
  editorInstance?.redo?.();
};

window.__runnoteCapturePng = async function capturePng() {
  if (!editorInstance || !editorInstance.exportPNG) return null;
  try {
    const pngDataUrl = await editorInstance.exportPNG();
    if (!pngDataUrl || pngDataUrl === 'data:,') return null;
    return String(pngDataUrl);
  } catch {
    return null;
  }
};

window.__runnoteExport = async function exportNote(format = 'png') {
  if (!editorInstance) return { ok: false, error: '画布未就绪' };
  try {
    if (format === 'svg' && editorInstance.exportSVG) {
      const svg = await editorInstance.exportSVG();
      await postNative('shareExport', { format: 'svg', data: String(svg || '') });
      return { ok: true };
    }
    if (format === 'md' && editorInstance.exportMarkdown) {
      const md = await editorInstance.exportMarkdown();
      if (md == null) {
        return { ok: false, error: '当前画布不支持导出 Markdown' };
      }
      await postNative('shareExport', { format: 'md', data: String(md) });
      return { ok: true };
    }
    const pngDataUrl = await editorInstance.exportPNG?.();
    if (!pngDataUrl || pngDataUrl === 'data:,') {
      return { ok: false, error: '导出为空' };
    }
    await postNative('shareExport', { format: 'png', data: pngDataUrl });
    return { ok: true };
  } catch (err) {
    return { ok: false, error: err?.message || '导出失败' };
  }
};

postNative('bridgeReady', {});
