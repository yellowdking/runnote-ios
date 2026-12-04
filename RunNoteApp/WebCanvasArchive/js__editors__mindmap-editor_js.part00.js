/**
 * RunNote (润记) — Mind Map Editor (思维导图)
 * Infinite pan/zoom SVG + HTML mind map with organic tapered curved cubic Bezier branches,
 * rounded pill nodes ("润" design), keyboard-first flow (Tab/Enter/Space/Arrows/Del),
 * drag-to-reparent with cycle prevention & jade Bezier preview arc, collapse count pills,
 * Morandi jade branch color inheritance, balanced/right deterministic auto-layout,
 * full Undo/Redo, and crisp PNG / SVG / Markdown / Snapshot exports.
 *
 * Shared Editor Contract:
 * export function createEditor(container, note, ctx) ->
 *   { getContent(), setTheme(theme), exportPNG(), exportSVG(), exportMarkdown(), captureSnapshot(), undo(), redo(), destroy() }
 */

const STYLE_ID = 'runnote-mindmap-editor-styles';
const MAX_HISTORY = 60;
const MIN_ZOOM = 0.25;
const MAX_ZOOM = 3.0;
const IS_MAC = /Mac|iPhone|iPad|iPod/i.test(navigator.platform || navigator.userAgent || '');
const CANVAS_FONT_SANS = '-apple-system, BlinkMacSystemFont, "PingFang SC", "Microsoft YaHei UI", "Segoe UI Variable", "Segoe UI", sans-serif';
const SVG_FONT_SANS = '-apple-system, BlinkMacSystemFont, PingFang SC, Microsoft YaHei UI, Segoe UI Variable, Segoe UI, sans-serif';

const MORANDI_BRANCH_COLORS = [
  { id: '#4B8B78', name: '青瓷', light: '#4B8B78', dark: '#6BB39B' },
  { id: '#4E7FA8', name: '远山蓝', light: '#4E7FA8', dark: '#6BA0CC' },
  { id: '#C88A52', name: '琥珀', light: '#C88A52', dark: '#DFA26A' },
  { id: '#C4686D', name: '胭脂', light: '#C4686D', dark: '#DC8287' },
  { id: '#8772A8', name: '藕荷', light: '#8772A8', dark: '#A692C9' },
  { id: '#6C9A5E', name: '竹青', light: '#6C9A5E', dark: '#88BA79' },
  { id: '#8F9994', name: '浅石', light: '#8F9994', dark: '#A4B0AA' },
  { id: 'ink', name: '墨玉', light: '#2B3530', dark: '#C8D6CF' },
];

// Default auto-assigned branch cycle (skip ink/stone for richer first impression)
const AUTO_BRANCH_CYCLE = ['#4B8B78', '#4E7FA8', '#C88A52', '#C4686D', '#8772A8', '#6C9A5E'];

const ICONS = {
  addChild: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><rect x="2.8" y="7" width="5.2" height="6" rx="1.8"/><path d="M8 10h3.5"/><rect x="11.5" y="4.5" width="5.7" height="4.4" rx="1.6"/><rect x="11.5" y="11.1" width="5.7" height="4.4" rx="1.6"/><path d="M11.5 6.7c-1.4 0-1.6 3.3-3.5 3.3M11.5 13.3c-1.4 0-1.6-3.3-3.5-3.3"/></svg>`,
  addSibling: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="3.8" width="12" height="4.8" rx="2"/><rect x="4" y="11.4" width="12" height="4.8" rx="2" stroke-dasharray="2.4 2"/></svg>`,
  palette: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M10 3.2a6.8 6.8 0 1 0 0 13.6h1a1.8 1.8 0 0 0 1.4-2.9 1.6 1.6 0 0 1 1.2-2.6h1a2.2 2.2 0 0 0 2.2-2.2A6.5 6.5 0 0 0 10 3.2Z"/><circle cx="7.1" cy="8.2" r="1" fill="currentColor" stroke="none"/><circle cx="10.2" cy="6.6" r="1" fill="currentColor" stroke="none"/><circle cx="13.2" cy="8.1" r="1" fill="currentColor" stroke="none"/></svg>`,
  layoutBalanced: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="7.4" y="7.4" width="5.2" height="5.2" rx="1.7"/><path d="M7.4 10H3.5M12.6 10h3.9M5 6.2H3.2M5 13.8H3.2M15 6.2h1.8M15 13.8h1.8"/></svg>`,
  layoutRight: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="7.4" width="5" height="5.2" rx="1.6"/><path d="M8 10h3M11 10c1 0 1.4-4 3-4h2.8M11 10h5.8M11 10c1 0 1.4 4 3 4h2.8"/></svg>`,
  fit: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M4 7.5V5.2A1.2 1.2 0 0 1 5.2 4H7.5"/><path d="M12.5 4h2.3A1.2 1.2 0 0 1 16 5.2v2.3"/><path d="M16 12.5v2.3a1.2 1.2 0 0 1-1.2 1.2h-2.3"/><path d="M7.5 16H5.2A1.2 1.2 0 0 1 4 14.8v-2.3"/><circle cx="10" cy="10" r="1.4" fill="currentColor" stroke="none"/></svg>`,
  undo: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M7.5 6.2L3.8 9.8l3.7 3.6"/><path d="M4.3 9.8h7.5a4.2 4.2 0 1 1 0 8.4H10"/></svg>`,
  redo: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.65" stroke-linecap="round" stroke-linejoin="round"><path d="M12.5 6.2l3.7 3.6-3.7 3.6"/><path d="M15.7 9.8H8.2a4.2 4.2 0 1 0 0 8.4H10"/></svg>`,
  trash: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><path d="M4.5 6h11"/><path d="M8 6V4.4c0-.5.4-.9.9-.9h2.2c.5 0 .9.4.9.9V6"/><path d="M6 6l.8 9.6c.1.8.7 1.4 1.5 1.4h3.4c.8 0 1.4-.6 1.5-1.4L14 6"/></svg>`,
  minus: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><path d="M5.5 10h9"/></svg>`,
  plus: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><path d="M10 5.5v9M5.5 10h9"/></svg>`,
  help: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round"><circle cx="10" cy="10" r="6.8"/><path d="M8.1 7.9a2 2 0 1 1 2.7 1.9c-.6.2-.8.6-.8 1.2v.4"/><circle cx="10" cy="13.8" r="0.7" fill="currentColor" stroke="none"/></svg>`,
};

function injectStyles() {
  if (document.getElementById(STYLE_ID)) return;
  const style = document.createElement('style');
  style.id = STYLE_ID;
  style.textContent = `
.rn-mm-root {
  position: relative;
  width: 100%;
  height: 100%;
  overflow: hidden;
  user-select: none;
  -webkit-user-select: none;
  background-color: var(--bg-surface, #FCFBF8);
  background-image: radial-gradient(rgba(45, 58, 52, 0.09) 1px, transparent 1px);
  background-size: 24px 24px;
  border-radius: var(--radius-canvas, 18px);
  font-family: var(--font-sans, -apple-system, BlinkMacSystemFont, 'PingFang SC', 'Microsoft YaHei UI', 'Segoe UI Variable', 'Segoe UI', sans-serif);
  color: var(--text-primary, #232B27);
  outline: none;
}
.rn-mm-root[data-theme="dark"] {
  background-color: var(--bg-surface, #212A26);
  background-image: radial-gradient(rgba(220, 236, 228, 0.085) 1px, transparent 1px);
  color: var(--text-primary, #E7EFEA);
}
.rn-mm-stage {
  position: absolute;
  inset: 0;
  cursor: grab;
  overflow: hidden;
  outline: none;
}
.rn-mm-stage.is-panning {
  cursor: grabbing;
}

.rn-mm-svg {
  position: absolute;
  inset: 0;
  width: 100%;
  height: 100%;
  pointer-events: none;
  overflow: visible;
}

.rn-mm-world {
  position: absolute;
  left: 0;
  top: 0;
  transform-origin: 0 0;
  pointer-events: none;
}

/* Mind Map Nodes */
.rn-mm-node {
  position: absolute;
  box-sizing: border-box;
  pointer-events: auto;
  display: flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  transition:
    box-shadow 180ms cubic-bezier(0.22, 1, 0.36, 1),
    border-color 180ms ease,
    transform 180ms cubic-bezier(0.22, 1, 0.36, 1),
    opacity 160ms ease;
}

.rn-mm-node.is-root {
  border-radius: 16px;
  padding: 13px 22px;
  font-size: 16.5px;
  font-weight: 600;
  line-height: 1.42;
  color: var(--on-accent, #FFFFFF);
  background: var(--accent, #4B8B78);
  border: 1.5px solid rgba(255, 255, 255, 0.22);
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.3),
    0 4px 12px rgba(75, 139, 120, 0.24),
    0 12px 28px rgba(35, 43, 39, 0.10);
}
.rn-mm-root[data-theme="dark"] .rn-mm-node.is-root {
  color: var(--on-accent, #0F1715);
  background: var(--accent, #6BB39B);
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.2),
    0 6px 18px rgba(0, 0, 0, 0.35),
    0 14px 32px rgba(0, 0, 0, 0.3);
}

.rn-mm-node.is-depth-1 {
  border-radius: 13px;
  padding: 9px 16px;
  font-size: 14.5px;
  font-weight: 500;
  line-height: 1.45;
  background: var(--bg-surface, #FCFBF8);
  color: var(--text-primary, #232B27);
  border: 1.5px solid var(--node-border, rgba(75, 139, 120, 0.34));
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.78),
    0 2px 6px rgba(35, 43, 39, 0.05),
    0 6px 18px rgba(35, 43, 39, 0.06);
}
.rn-mm-root[data-theme="dark"] .rn-mm-node.is-depth-1 {
  background: #27322D;
  color: var(--text-primary, #E7EFEA);
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.06),
    0 4px 12px rgba(0, 0, 0, 0.26);
}

.rn-mm-node.is-depth-2 {
  border-radius: 12px;
  padding: 6px 13px;
  font-size: 13.5px;
  font-weight: 400;
  line-height: 1.45;
  background: rgba(252, 251, 248, 0.92);
  color: var(--text-primary, #232B27);
  border: 1px solid var(--node-border, rgba(45, 58, 52, 0.14));
  box-shadow: 0 2px 8px rgba(35, 43, 39, 0.045);
}
.rn-mm-root[data-theme="dark"] .rn-mm-node.is-depth-2 {
  background: rgba(38, 48, 44, 0.94);
  color: var(--text-primary, #E7EFEA);
  box-shadow: 0 2px 10px rgba(0, 0, 0, 0.24);
}

.rn-mm-node:hover {
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.65),
    0 4px 14px rgba(35, 43, 39, 0.10);
}

.rn-mm-node.is-selected {
  box-shadow:
    0 0 0 2px var(--bg-surface, #FCFBF8),
    0 0 0 4.5px var(--accent, #4B8B78),
    0 8px 22px rgba(75, 139, 120, 0.20) !important;
}
.rn-mm-root[data-theme="dark"] .rn-mm-node.is-selected {
  box-shadow:
    0 0 0 2px #212A26,
    0 0 0 4.5px var(--accent, #6BB39B),
    0 8px 24px rgba(0, 0, 0, 0.36) !important;
}

.rn-mm-node.is-drop-target {
  box-shadow:
    0 0 0 2.5px var(--accent, #4B8B78),
    0 0 0 7px rgba(75, 139, 120, 0.22) !important;
  transform: scale(1.03);
}

.rn-mm-node.is-dragging-src {
  opacity: 0.38;
}

/* Color accent dot on depth 1+ nodes */
.rn-mm-accent-dot {
  width: 7px;
  height: 7px;
  border-radius: 999px;
  flex-shrink: 0;
  margin-right: 7px;
}

.rn-mm-label {
  white-space: pre-wrap;
  word-break: break-word;
  text-align: left;
  min-width: 16px;
}
.rn-mm-node.is-root .rn-mm-label {
  text-align: center;
}

.rn-mm-edit-input {
  width: 100%;
  min-width: 68px;
  margin: 0;
  padding: 0;
  border: none;
  outline: none;
  resize: none;
  overflow: hidden;
  background: transparent;
  color: inherit;
  font: inherit;
  line-height: inherit;
  text-align: inherit;
  user-select: text;
  -webkit-user-select: text;
}

/* Collapse / Expand pill badge */
.rn-mm-collapse-btn {
  position: absolute;
  top: 50%;
  transform: translateY(-50%);
  min-width: 20px;
  height: 20px;
  padding: 0 6px;
  border-radius: 999px;
  border: 1.5px solid var(--node-color, #4B8B78);
  background: var(--bg-surface, #FCFBF8);
  color: var(--node-color, #4B8B78);
  font-size: 11px;
  font-weight: 600;
  line-height: 1;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  z-index: 4;
  box-shadow: 0 2px 6px rgba(35, 43, 39, 0.10);
  opacity: 0;
  transition: opacity 150ms ease, transform 150ms ease, background 150ms ease;
}
.rn-mm-root[data-theme="dark"] .rn-mm-collapse-btn {
  background: #212A26;
}
.rn-mm-collapse-btn.is-right { right: -12px; }
.rn-mm-collapse-btn.is-left { left: -12px; }
.rn-mm-node:hover .rn-mm-collapse-btn,
.rn-mm-node.is-selected .rn-mm-collapse-btn,
.rn-mm-collapse-btn.is-collapsed {
  opacity: 1;
}
.rn-mm-collapse-btn.is-collapsed {
  background: var(--node-color, #4B8B78);
  color: #FCFBF8;
  min-width: 24px;
}
.rn-mm-collapse-btn:hover {
  transform: translateY(-50%) scale(1.1);
}

/* Drag ghost pill */
.rn-mm-drag-ghost {
  position: absolute;
  z-index: 30;
  pointer-events: none;
  padding: 7px 14px;
  border-radius: 12px;
  font-size: 13.5px;
  font-weight: 500;
  background: var(--bg-pill, rgba(252, 251, 248, 0.94));
  color: var(--text-primary, #232B27);
  border: 1.5px solid var(--accent, #4B8B78);
  box-shadow: 0 10px 26px rgba(35, 43, 39, 0.16);
  transform: translate(-50%, -50%);
  max-width: 200px;
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.rn-mm-root[data-theme="dark"] .rn-mm-drag-ghost {
  background: rgba(33, 42, 38, 0.94);
  color: #E7EFEA;
}

/* Unified Floating Pill Toolbars (matching Sketch & #10) */
.rn-mm-pill {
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
}
.rn-mm-root[data-theme="dark"] .rn-mm-pill {
  background: var(--bg-pill, rgba(33, 42, 38, 0.88));
  border-color: var(--border-soft, rgba(220, 236, 228, 0.09));
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.06),
    0 4px 12px rgba(0, 0, 0, 0.28),
    0 12px 30px rgba(0, 0, 0, 0.32);
}

.rn-mm-toolbar {
  left: 50%;
  bottom: 18px;
  transform: translateX(-50%);
}
.rn-mm-viewport-pill {
  right: 18px;
  bottom: 18px;
  height: 38px;
  padding: 4px 6px;
  gap: 2px;
}

.rn-mm-btn {
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 5px;
  height: 34px;
  min-width: 34px;
  padding: 0 8px;
  border: none;
  border-radius: 999px;
  background: transparent;
  color: var(--text-secondary, #5B6862);
  font-size: 12.5px;
  font-family: inherit;
  cursor: pointer;
  white-space: nowrap;
  transition: background 150ms cubic-bezier(0.22, 1, 0.36, 1), color 150ms ease, transform 120ms ease;
}
.rn-mm-btn.is-icon-only {
  width: 34px;
  padding: 0;
}
.rn-mm-root[data-theme="dark"] .rn-mm-btn {
  color: var(--text-secondary, #9FB0A7);
}
.rn-mm-btn svg {
  width: 17px;
  height: 17px;
  flex-shrink: 0;
}
.rn-mm-btn:hover:not(:disabled) {
  background: rgba(75, 139, 120, 0.1);
  color: var(--text-primary, #232B27);
}
.rn-mm-root[data-theme="dark"] .rn-mm-btn:hover:not(:disabled) {
  background: rgba(107, 179, 155, 0.14);
  color: var(--text-primary, #E7EFEA);
}
.rn-mm-btn:active:not(:disabled) {
  transform: scale(0.95);
}
.rn-mm-btn.is-active {
  background: var(--accent-soft, #E5F1EC);
  color: var(--accent, #4B8B78);
}
.rn-mm-root[data-theme="dark"] .rn-mm-btn.is-active {
  background: var(--accent-soft, rgba(107, 179, 155, 0.18));
  color: var(--accent, #6BB39B);
}
.rn-mm-btn:disabled {
  opacity: 0.34;
  cursor: default;
}
.rn-mm-btn.is-danger:hover:not(:disabled) {
  background: rgba(199, 93, 87, 0.12);
  color: var(--danger, #C75D57);
}

.rn-mm-viewport-pill .rn-mm-btn {
  width: 28px;
  min-width: 28px;
  height: 28px;
  padding: 0;
}
.rn-mm-viewport-pill .rn-mm-btn svg {
  width: 15px;
  height: 15px;
}
.rn-mm-zoom-label {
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
}
.rn-mm-root[data-theme="dark"] .rn-mm-zoom-label {
  color: var(--text-secondary, #9FB0A7);
}
.rn-mm-zoom-label:hover {
  background: rgba(75, 139, 120, 0.1);
}

.rn-mm-sep {
  width: 1px;
  height: 20px;
  margin: 0 2px;
  background: var(--border-soft, rgba(45, 58, 52, 0.11));
  flex-shrink: 0;
}
.rn-mm-root[data-theme="dark"] .rn-mm-sep {
  background: var(--border-soft, rgba(220, 236, 228, 0.11));
}

.rn-mm-popover {
  position: absolute;
  bottom: 72px;
  left: 50%;
  transform: translateX(-50%) translateY(6px);
  z-index: 25;
  display: none;
  align-items: center;
  gap: 7px;
  padding: 10px 14px;
  border-radius: 18px;
  background: var(--bg-pill, rgba(252, 251, 248, 0.95));
  backdrop-filter: blur(16px);
  -webkit-backdrop-filter: blur(16px);
  border: 1px solid var(--border-soft, rgba(45, 58, 52, 0.1));
  box-shadow:
    inset 0 1px 0 rgba(255, 255, 255, 0.75),
    0 8px 28px rgba(35, 43, 39, 0.12);
  opacity: 0;
  transition: opacity 150ms ease, transform 180ms cubic-bezier(0.22, 1, 0.36, 1);
}
.rn-mm-root[data-theme="dark"] .rn-mm-popover {
  background: rgba(33, 42, 38, 0.95);
  border-color: rgba(220, 236, 228, 0.11);
  box-shadow: 0 12px 34px rgba(0, 0, 0, 0.42);
}
.rn-mm-popover.is-open {
  display: flex;
  opacity: 1;
  transform: translateX(-50%) translateY(0);
}
.rn-mm-popover.is-right {
  left: auto;
  right: 18px;
  bottom: 64px;
  transform: translateY(0);
  flex-direction: column;
  align-items: flex-start;
  gap: 5px;
  font-size: 12px;
  color: var(--text-secondary, #5B6862);
}
.rn-mm-root[data-theme="dark"] .rn-mm-popover.is-right {
  color: var(--text-secondary, #9FB0A7);
}
.rn-mm-kbd {
  display: inline-block;
  padding: 1px 6px;
  border-radius: 6px;
  font-size: 11px;
  font-family: var(--font-mono, 'SF Mono', Menlo, 'Cascadia Mono', Consolas, monospace);
  background: var(--bg-inset, #F0EFE9);
  color: var(--text-primary, #232B27);
  margin-right: 4px;
}
.rn-mm-root[data-theme="dark"] .rn-mm-kbd {
  background: #181F1C;
  color: #E7EFEA;
}

.rn-mm-color-chip {
  width: 23px;
  height: 23px;
  border-radius: 999px;
  border: none;
  padding: 0;
  cursor: pointer;
  transition: transform 140ms cubic-bezier(0.22, 1, 0.36, 1);
  box-shadow: inset 0 0 0 1px rgba(0, 0, 0, 0.1);
}
.rn-mm-color-chip:hover {
  transform: scale(1.15);
}
.rn-mm-color-chip.is-active {
  box-shadow: 0 0 0 2px var(--bg-surface, #FCFBF8), 0 0 0 4px var(--accent, #4B8B78);
}
.rn-mm-color-reset {
  height: 24px;
  padding: 0 9px;
  border-radius: 999px;
  border: 1px solid var(--border-soft, rgba(45, 58, 52, 0.14));
  background: transparent;
  color: var(--text-secondary, #5B6862);
  font-size: 11.5px;
  cursor: pointer;
}
.rn-mm-root[data-theme="dark"] .rn-mm-color-reset {
  border-color: rgba(220, 236, 228, 0.16);
  color: #9FB0A7;
}
.rn-mm-color-reset:hover {
  background: rgba(75, 139, 120, 0.1);
}

.rn-mm-root.is-compact .rn-mm-viewport-pill {
  bottom: 72px;
  right: 16px;
}
.rn-mm-root.is-compact .rn-mm-btn .rn-mm-btn-text {
  display: none;
}

@media (max-width: 760px) {
  .rn-mm-btn .rn-mm-btn-text { display: none; }
}
`;
  document.head.appendChild(style);
}

function uid(prefix = 'n') {
  return `${prefix}_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 6)}`;
}

function clamp(v, lo, hi) {
