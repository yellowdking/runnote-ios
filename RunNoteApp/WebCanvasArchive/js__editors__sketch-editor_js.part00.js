/**
 * RunNote (润记) — Sketch & Doodle Editor (涂鸦画板)
 * High-DPI Canvas2D vector drawing board with velocity-smoothed tapered pen,
 * translucent highlighter, whole-stroke vector eraser, rounded shapes, text boxes,
 * marquee selection/move/resize, infinite pan/zoom, undo/redo, and PNG/SVG export.
 *
 * Shared Editor Contract:
 * export function createEditor(container, note, ctx) ->
 *   { getContent(), setTheme(theme), exportPNG(), exportSVG(), exportMarkdown(), captureSnapshot(), undo(), redo(), destroy() }
 */

const STYLE_ID = 'runnote-sketch-editor-styles';
const MAX_HISTORY = 60;
const MIN_ZOOM = 0.2;
const MAX_ZOOM = 4.0;
const GRID_STEP = 24;
const IS_MAC = /Mac|iPhone|iPad|iPod/i.test(navigator.platform || navigator.userAgent || '');
const CANVAS_FONT_SANS = '-apple-system, BlinkMacSystemFont, "PingFang SC", "Microsoft YaHei UI", "Segoe UI Variable", "Segoe UI", sans-serif';
const SVG_FONT_SANS = '-apple-system, BlinkMacSystemFont, PingFang SC, Microsoft YaHei UI, Segoe UI Variable, Segoe UI, sans-serif';

export const MORANDI_PALETTE = [
  { id: 'ink', name: '寒墨', light: '#162A2E', dark: '#E6F4F5' },
  { id: '#2E8B8A', name: '冰玉', light: '#2E8B8A', dark: '#5CC6C4' },
  { id: '#387CA6', name: '冰川蓝', light: '#387CA6', dark: '#66B0DC' },
  { id: '#C4884E', name: '琥珀', light: '#C4884E', dark: '#E0A36A' },
  { id: '#C4686D', name: '胭脂', light: '#C4686D', dark: '#DC8388' },
  { id: '#8772A8', name: '藕荷', light: '#8772A8', dark: '#A893C7' },
  { id: '#549674', name: '翠竹', light: '#549674', dark: '#7BC29E' },
  { id: '#7B999E', name: '雾石', light: '#7B999E', dark: '#94B5BA' },
];

const STROKE_WIDTHS = [
  { value: 2, label: '细' },
  { value: 4, label: '中' },
  { value: 7, label: '粗' },
  { value: 12, label: '特粗' },
];

const BG_MODES = [
  { id: 'dot', label: '点阵' },
  { id: 'grid', label: '网格' },
  { id: 'blank', label: '空白' },
];

const SHAPE_KINDS = [
  { id: 'rect', label: '圆角矩形' },
  { id: 'ellipse', label: '椭圆' },
  { id: 'line', label: '直线' },
  { id: 'arrow', label: '箭头' },
];

const ICONS = {
  select: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M5 3.5L15.2 10.6L10.3 11.4L8.2 16.2L5 3.5Z"/></svg>`,
  pen: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M13.8 3.6a2 2 0 0 1 2.8 2.8L7.4 15.6l-3.9 1.1 1.1-3.9L13.8 3.6Z"/><path d="M11.8 5.6l2.8 2.8"/></svg>`,
  highlighter: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M11.7 3.7l4.6 4.6-6.9 6.9a1.6 1.6 0 0 1-1.1.5H5.2l-1.5-1.5 7.5-7.5"/><path d="M3.5 16.8h13"/></svg>`,
  eraser: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M11.6 4.2l4.7 4.7a1.5 1.5 0 0 1 0 2.1l-4.5 4.5a1.5 1.5 0 0 1-1.1.4H6.5L3.7 13a1.5 1.5 0 0 1 0-2.1l5.8-6.7a1.5 1.5 0 0 1 2.1 0Z"/><path d="M7.6 8.3l4.6 4.6"/><path d="M11.5 15.9h5"/></svg>`,
  shape: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><rect x="3.5" y="4.5" width="8.5" height="8.5" rx="2.4"/><circle cx="13.4" cy="13.4" r="3.4"/></svg>`,
  rect: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><rect x="3.5" y="4.5" width="13" height="11" rx="3"/></svg>`,
  ellipse: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><ellipse cx="10" cy="10" rx="6.8" ry="5.2"/></svg>`,
  line: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.75" stroke-linecap="round"><line x1="4" y1="15.5" x2="16" y2="4.5"/></svg>`,
  arrow: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><line x1="4.2" y1="15.5" x2="15.5" y2="4.5"/><polyline points="9.2 4.5 15.5 4.5 15.5 10.8"/></svg>`,
  text: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M4.5 5.2h11"/><path d="M10 5.2v10.3"/><path d="M7.5 15.5h5"/></svg>`,
  undo: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M7.5 6.2L3.8 9.8l3.7 3.6"/><path d="M4.3 9.8h7.5a4.2 4.2 0 1 1 0 8.4H10"/></svg>`,
  redo: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M12.5 6.2l3.7 3.6-3.7 3.6"/><path d="M15.7 9.8H8.2a4.2 4.2 0 1 0 0 8.4H10"/></svg>`,
  trash: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M4.5 6h11"/><path d="M8 6V4.4c0-.5.4-.9.9-.9h2.2c.5 0 .9.4.9.9V6"/><path d="M6 6l.8 9.6c.1.8.7 1.4 1.5 1.4h3.4c.8 0 1.4-.6 1.5-1.4L14 6"/></svg>`,
  fit: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M4 7.5V5.2A1.2 1.2 0 0 1 5.2 4H7.5"/><path d="M12.5 4h2.3A1.2 1.2 0 0 1 16 5.2v2.3"/><path d="M16 12.5v2.3a1.2 1.2 0 0 1-1.2 1.2h-2.3"/><path d="M7.5 16H5.2A1.2 1.2 0 0 1 4 14.8v-2.3"/><circle cx="10" cy="10" r="1.4" fill="currentColor" stroke="none"/></svg>`,
  dot: `<svg viewBox="0 0 20 20" fill="currentColor"><circle cx="5.5" cy="5.5" r="1.3"/><circle cx="10" cy="5.5" r="1.3"/><circle cx="14.5" cy="5.5" r="1.3"/><circle cx="5.5" cy="10" r="1.3"/><circle cx="10" cy="10" r="1.3"/><circle cx="14.5" cy="10" r="1.3"/><circle cx="5.5" cy="14.5" r="1.3"/><circle cx="10" cy="14.5" r="1.3"/><circle cx="14.5" cy="14.5" r="1.3"/></svg>`,
  grid: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.45" stroke-linecap="round"><rect x="3.5" y="3.5" width="13" height="13" rx="2.2"/><path d="M8 3.5v13M12 3.5v13M3.5 8h13M3.5 12h13"/></svg>`,
  blank: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.55" stroke-linecap="round"><rect x="3.8" y="3.8" width="12.4" height="12.4" rx="2.6"/></svg>`,
  minus: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><path d="M5.5 10h9"/></svg>`,
  plus: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><path d="M10 5.5v9M5.5 10h9"/></svg>`,
  scan: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M4 7.2V5.4A1.4 1.4 0 0 1 5.4 4h1.8M12.8 4h1.8A1.4 1.4 0 0 1 16 5.4v1.8M16 12.8v1.8a1.4 1.4 0 0 1-1.4 1.4h-1.8M7.2 16H5.4A1.4 1.4 0 0 1 4 14.6v-1.8"/><path d="M6.2 10h7.6"/></svg>`,
  copy: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="7" y="7" width="9" height="9" rx="2"/><path d="M13 7V5.6A1.6 1.6 0 0 0 11.4 4H5.6A1.6 1.6 0 0 0 4 5.6v5.8A1.6 1.6 0 0 0 5.6 13H7"/></svg>`,
  fill: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="4" width="12" height="12" rx="3" fill="currentColor" fill-opacity="0.22"/></svg>`,
  bringFront: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M10 15V5"/><path d="M6.2 8.8L10 5l3.8 3.8"/></svg>`,
};

function injectStyles() {
  if (document.getElementById(STYLE_ID)) return;
  const style = document.createElement('style');
  style.id = STYLE_ID;
  style.textContent = `
.rn-sketch-root {
  position: relative;
  width: 100%;
  height: 100%;
  overflow: hidden;
  user-select: none;
  -webkit-user-select: none;
  background: var(--bg-surface, #FCFBF8);
  border-radius: var(--radius-canvas, 18px);
  font-family: var(--font-sans, -apple-system, BlinkMacSystemFont, 'PingFang SC', 'Microsoft YaHei UI', 'Segoe UI Variable', 'Segoe UI', sans-serif);
  color: var(--text-primary, #232B27);
  touch-action: none;
}
.rn-sketch-root[data-theme="dark"] {
  background: var(--bg-surface, #212A26);
  color: var(--text-primary, #E7EFEA);
}
.rn-sketch-canvas {
  display: block;
  width: 100%;
  height: 100%;
  cursor: crosshair;
  touch-action: none;
  -webkit-touch-callout: none;
  -webkit-user-select: none;
  user-select: none;
}
.rn-sketch-root[data-tool="select"] .rn-sketch-canvas { cursor: default; }
.rn-sketch-root[data-tool="eraser"] .rn-sketch-canvas { cursor: none; }
.rn-sketch-root[data-tool="text"] .rn-sketch-canvas { cursor: text; }
.rn-sketch-root[data-panning="ready"] .rn-sketch-canvas { cursor: grab; }
.rn-sketch-root[data-panning="active"] .rn-sketch-canvas { cursor: grabbing; }

.rn-sketch-eraser-cursor {
  position: absolute;
  pointer-events: none;
  width: 22px;
  height: 22px;
  border-radius: 999px;
  border: 1.5px solid var(--danger, #C75D57);
  background: rgba(199, 93, 87, 0.12);
  transform: translate(-50%, -50%);
  display: none;
  z-index: 6;
}

.rn-sketch-text-editor {
  position: absolute;
  z-index: 15;
  min-width: 84px;
  min-height: 30px;
  padding: 5px 8px;
  margin: 0;
  border: 1.5px solid var(--accent, #2E8B8A);
  border-radius: 10px;
  background: var(--bg-surface, #E8EFEF);
  box-shadow: 0 6px 20px rgba(35, 43, 39, 0.12);
  outline: none;
  resize: none;
  overflow: hidden;
  line-height: 1.45;
  font-family: var(--font-sans, -apple-system, BlinkMacSystemFont, 'PingFang SC', 'Microsoft YaHei UI', 'Segoe UI Variable', 'Segoe UI', sans-serif);
  white-space: pre-wrap;
  word-break: break-word;
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-text-editor {
  background: rgba(33, 42, 38, 0.94);
  box-shadow: 0 8px 24px rgba(0, 0, 0, 0.35);
}

/* Unified Floating Frosted Pill Toolbars */
.rn-sketch-pill {
  position: absolute;
  z-index: 20;
  display: flex;
  align-items: center;
  gap: 4px;
  padding: 5px 8px;
  height: 46px;
  box-sizing: border-box;
  border-radius: 999px;
  background: var(--bg-pill, rgba(252, 251, 248, 0.88));
  backdrop-filter: blur(14px);
  -webkit-backdrop-filter: blur(14px);
  border: 1px solid var(--border-soft, rgba(45, 58, 52, 0.09));
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.72),
    0 2px 6px rgba(35, 43, 39, 0.06),
    0 10px 28px rgba(35, 43, 39, 0.09);
  transition: transform 180ms cubic-bezier(0.22, 1, 0.36, 1), opacity 180ms ease;
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-pill {
  background: var(--bg-pill, rgba(33, 42, 38, 0.88));
  border-color: var(--border-soft, rgba(220, 236, 228, 0.09));
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.06),
    0 4px 12px rgba(0, 0, 0, 0.28),
    0 12px 30px rgba(0, 0, 0, 0.32);
}

.rn-sketch-toolbar {
  left: 50%;
  bottom: 18px;
  transform: translateX(-50%);
}
.rn-sketch-root.is-compact .rn-sketch-toolbar {
  left: 16px;
  transform: none;
  gap: 2px;
  padding: 4px 6px;
}
.rn-sketch-root.is-compact .rn-sketch-toolbar .rn-sketch-btn,
.rn-sketch-root.is-compact .rn-sketch-toolbar .rn-sketch-swatch-trigger {
  width: 31px;
  height: 31px;
}
.rn-sketch-root.is-compact .rn-sketch-viewport-pill {
  right: 16px;
}
.rn-sketch-viewport-pill {
  right: 18px;
  bottom: 18px;
  height: 38px;
  padding: 4px 6px;
  gap: 2px;
}
.rn-sketch-root.is-narrow .rn-sketch-viewport-pill {
  top: 10px;
  left: 12px;
  right: auto;
  bottom: auto;
  height: 36px;
}
.rn-sketch-root.is-narrow .rn-sketch-toolbar {
  left: 50%;
  bottom: 14px;
  transform: translateX(-50%);
  max-width: calc(100% - 20px);
  overflow-x: auto;
  scrollbar-width: none;
  gap: 2px;
  padding: 4px 6px;
}
.rn-sketch-root.is-narrow .rn-sketch-toolbar::-webkit-scrollbar {
  display: none;
}
.rn-sketch-root.is-narrow .rn-sketch-toolbar .rn-sketch-btn,
.rn-sketch-root.is-narrow .rn-sketch-toolbar .rn-sketch-swatch-trigger {
  width: 34px;
  height: 34px;
  flex-shrink: 0;
}

.rn-sketch-selection-pill {
  position: absolute;
  z-index: 22;
  display: none;
  flex-direction: column;
  align-items: center;
  gap: 6px;
  pointer-events: auto;
}
.rn-sketch-selection-pill.is-open {
  display: flex;
}
.rn-sketch-sel-bar {
  display: inline-flex;
  align-items: center;
  gap: 2px;
  height: 40px;
  padding: 4px 6px;
  box-sizing: border-box;
  border-radius: 999px;
  background: var(--bg-pill, rgba(232, 239, 239, 0.92));
  backdrop-filter: blur(14px);
  -webkit-backdrop-filter: blur(14px);
  border: 1px solid rgba(46, 139, 138, 0.24);
  box-shadow: 0 6px 20px rgba(16, 46, 52, 0.14), 0 1px 4px rgba(16, 46, 52, 0.06);
}
.rn-sketch-sel-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  width: 32px;
  height: 32px;
  border: none;
  border-radius: 999px;
  background: transparent;
  color: var(--text-primary, #162A2E);
  cursor: pointer;
  padding: 0;
}
.rn-sketch-sel-btn svg {
  width: 17px;
  height: 17px;
}
.rn-sketch-sel-btn.is-active {
  background: rgba(46, 139, 138, 0.16);
  color: var(--accent, #2E8B8A);
}
.rn-sketch-sel-btn.is-danger {
  color: var(--danger, #C6585A);
}
.rn-sketch-sel-color-dot {
  width: 16px;
  height: 16px;
  border-radius: 999px;
  border: 2px solid rgba(255, 255, 255, 0.9);
  box-shadow: 0 0 0 1px rgba(22, 42, 46, 0.22);
}
.rn-sketch-sel-colors {
  display: none;
  align-items: center;
  gap: 6px;
  padding: 6px 8px;
  border-radius: 999px;
  background: var(--bg-pill, rgba(232, 239, 239, 0.95));
  backdrop-filter: blur(14px);
  -webkit-backdrop-filter: blur(14px);
  border: 1px solid rgba(46, 139, 138, 0.22);
  box-shadow: 0 6px 18px rgba(16, 46, 52, 0.14);
}
.rn-sketch-sel-colors.is-open {
  display: inline-flex;
}

.rn-sketch-btn {
  position: relative;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 4px;
  width: 34px;
  height: 34px;
  border: none;
  border-radius: 999px;
  background: transparent;
  color: var(--text-secondary, #5B6862);
  cursor: pointer;
  padding: 0;
  transition: background 150ms cubic-bezier(0.22, 1, 0.36, 1), color 150ms ease, transform 120ms ease;
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-btn {
  color: var(--text-secondary, #9FB0A7);
}
.rn-sketch-btn svg {
  width: 18px;
  height: 18px;
  flex-shrink: 0;
}
.rn-sketch-btn:hover:not(:disabled) {
  background: rgba(75, 139, 120, 0.1);
  color: var(--text-primary, #232B27);
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-btn:hover:not(:disabled) {
  background: rgba(107, 179, 155, 0.14);
  color: var(--text-primary, #E7EFEA);
}
.rn-sketch-btn:active:not(:disabled) {
  transform: scale(0.94);
}
.rn-sketch-btn.is-active {
  background: var(--accent-soft, #E5F1EC);
  color: var(--accent, #4B8B78);
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-btn.is-active {
  background: var(--accent-soft, rgba(107, 179, 155, 0.18));
  color: var(--accent, #6BB39B);
}
.rn-sketch-btn:disabled {
  opacity: 0.35;
  cursor: default;
}
.rn-sketch-btn.is-danger:hover:not(:disabled) {
  background: rgba(199, 93, 87, 0.12);
  color: var(--danger, #C75D57);
}

.rn-sketch-viewport-pill .rn-sketch-btn {
  width: 28px;
  height: 28px;
}
.rn-sketch-viewport-pill .rn-sketch-btn svg {
  width: 15px;
  height: 15px;
}
.rn-sketch-zoom-label {
  min-width: 44px;
  height: 28px;
  padding: 0 6px;
  border: none;
  border-radius: 999px;
  background: transparent;
  color: var(--text-secondary, #5B6862);
  font-size: 12px;
  font-weight: 500;
  font-variant-numeric: tabular-nums;
  cursor: pointer;
  transition: background 150ms ease, color 150ms ease;
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-zoom-label {
  color: var(--text-secondary, #9FB0A7);
}
.rn-sketch-zoom-label:hover {
  background: rgba(75, 139, 120, 0.1);
  color: var(--text-primary, #232B27);
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-zoom-label:hover {
  color: var(--text-primary, #E7EFEA);
}

.rn-sketch-sep {
  width: 1px;
  height: 20px;
  margin: 0 3px;
  background: var(--border-soft, rgba(45, 58, 52, 0.11));
  flex-shrink: 0;
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-sep {
  background: var(--border-soft, rgba(220, 236, 228, 0.11));
}

.rn-sketch-swatch-trigger {
  width: 34px;
  height: 34px;
  border-radius: 999px;
  border: none;
  background: transparent;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  padding: 0;
  transition: background 150ms ease;
}
.rn-sketch-swatch-trigger:hover {
  background: rgba(75, 139, 120, 0.1);
}
.rn-sketch-swatch-dot {
  width: 19px;
  height: 19px;
  border-radius: 999px;
  box-shadow: inset 0 0 0 1.5px rgba(255, 255, 255, 0.65), 0 0 0 1.5px rgba(45, 58, 52, 0.18);
  transition: transform 150ms ease;
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-swatch-dot {
  box-shadow: inset 0 0 0 1.5px rgba(0, 0, 0, 0.25), 0 0 0 1.5px rgba(220, 236, 228, 0.25);
}

/* Popover sub-pills */
.rn-sketch-popover {
  position: absolute;
  bottom: 72px;
  left: 50%;
  transform: translateX(-50%) translateY(6px);
  z-index: 25;
  display: none;
  flex-direction: column;
  gap: 10px;
  padding: 10px 14px;
  border-radius: 18px;
  background: var(--bg-pill, rgba(252, 251, 248, 0.94));
  backdrop-filter: blur(16px);
  -webkit-backdrop-filter: blur(16px);
  border: 1px solid var(--border-soft, rgba(45, 58, 52, 0.1));
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.75),
    0 8px 28px rgba(35, 43, 39, 0.12);
  opacity: 0;
  transition: opacity 160ms ease, transform 180ms cubic-bezier(0.22, 1, 0.36, 1);
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-popover {
  background: var(--bg-pill, rgba(33, 42, 38, 0.95));
  border-color: var(--border-soft, rgba(220, 236, 228, 0.11));
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.06),
    0 12px 34px rgba(0, 0, 0, 0.42);
}
.rn-sketch-popover.is-open {
  display: flex;
  opacity: 1;
  transform: translateX(-50%) translateY(0);
}
.rn-sketch-popover-row {
  display: flex;
  align-items: center;
  gap: 7px;
}
.rn-sketch-color-chip {
  width: 24px;
  height: 24px;
  border-radius: 999px;
  border: none;
  padding: 0;
  cursor: pointer;
  position: relative;
  transition: transform 140ms cubic-bezier(0.22, 1, 0.36, 1);
  box-shadow: inset 0 0 0 1px rgba(0, 0, 0, 0.1);
}
.rn-sketch-color-chip:hover {
  transform: scale(1.14);
}
.rn-sketch-color-chip.is-active {
  transform: scale(1.1);
  box-shadow: 0 0 0 2px var(--bg-surface, #FCFBF8), 0 0 0 4px var(--accent, #4B8B78);
}

.rn-sketch-width-btn {
  height: 28px;
  min-width: 34px;
  padding: 0 8px;
  border-radius: 999px;
  border: 1px solid transparent;
  background: transparent;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  color: var(--text-primary, #232B27);
  transition: background 140ms ease, border-color 140ms ease;
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-width-btn {
  color: var(--text-primary, #E7EFEA);
}
.rn-sketch-width-btn:hover {
  background: rgba(75, 139, 120, 0.1);
}
.rn-sketch-width-btn.is-active {
  background: var(--accent-soft, #E5F1EC);
  border-color: rgba(75, 139, 120, 0.25);
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-width-btn.is-active {
  background: var(--accent-soft, rgba(107, 179, 155, 0.18));
}
.rn-sketch-width-dot {
  border-radius: 999px;
  background: currentColor;
  display: block;
}

.rn-sketch-shape-chip {
  display: inline-flex;
  align-items: center;
  gap: 5px;
  height: 32px;
  padding: 0 11px;
  border-radius: 999px;
  border: none;
  background: transparent;
  color: var(--text-secondary, #5B6862);
  font-size: 12.5px;
  cursor: pointer;
  transition: background 140ms ease, color 140ms ease;
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-shape-chip {
  color: var(--text-secondary, #9FB0A7);
}
.rn-sketch-shape-chip svg { width: 16px; height: 16px; }
.rn-sketch-shape-chip:hover {
  background: rgba(75, 139, 120, 0.1);
  color: var(--text-primary, #232B27);
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-shape-chip:hover {
  color: var(--text-primary, #E7EFEA);
}
.rn-sketch-shape-chip.is-active {
  background: var(--accent-soft, #E5F1EC);
  color: var(--accent, #4B8B78);
  font-weight: 500;
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-shape-chip.is-active {
  background: var(--accent-soft, rgba(107, 179, 155, 0.18));
  color: var(--accent, #6BB39B);
}

.rn-sketch-confirm-text {
  font-size: 13px;
  color: var(--text-primary, #232B27);
  margin-right: 6px;
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-confirm-text {
  color: var(--text-primary, #E7EFEA);
}
.rn-sketch-confirm-btn {
  height: 28px;
  padding: 0 12px;
  border-radius: 999px;
  border: none;
