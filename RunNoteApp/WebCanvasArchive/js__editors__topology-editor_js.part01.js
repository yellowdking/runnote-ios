  flex-direction: column;
  align-items: center;
  padding: 6px 0;
  gap: 3px;
  z-index: 40;
  transition: width 220ms var(--topo-ease), padding 220ms var(--topo-ease), max-height 220ms var(--topo-ease), border-radius 220ms var(--topo-ease);
}
.rn-topo-dock.is-collapsed {
  width: 42px;
  max-height: 42px;
  padding: 0;
  justify-content: center;
}
.rn-topo-dock-list {
  display: flex;
  flex-direction: column;
  align-items: center;
  gap: 3px;
  width: 100%;
  overflow-y: auto;
  overflow-x: hidden;
  scrollbar-width: none;
  padding: 2px 0;
}
.rn-topo-dock-list::-webkit-scrollbar { display: none; }
.rn-topo-dock.is-collapsed .rn-topo-dock-list,
.rn-topo-dock.is-collapsed .rn-topo-dock-sep {
  display: none;
}

.rn-topo-dock-toggle {
  width: 34px;
  height: 28px;
  border-radius: 999px;
  border: none;
  background: transparent;
  color: var(--topo-text-2);
  display: flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  flex-shrink: 0;
  transition: background 150ms var(--topo-ease), color 150ms var(--topo-ease);
}
.rn-topo-dock.is-collapsed .rn-topo-dock-toggle {
  width: 40px;
  height: 40px;
}
.rn-topo-dock-toggle:hover {
  background: var(--topo-accent-soft);
  color: var(--topo-accent);
}
.rn-topo-dock-toggle svg { width: 16px; height: 16px; }

.rn-topo-dock-sep {
  width: 24px;
  height: 1px;
  background: var(--topo-border);
  margin: 2px 0;
  flex-shrink: 0;
}

.rn-topo-dock-item {
  width: 40px;
  height: 36px;
  border-radius: 12px;
  border: none;
  background: transparent;
  color: var(--topo-text-2);
  display: flex;
  align-items: center;
  justify-content: center;
  cursor: grab;
  flex-shrink: 0;
  position: relative;
  transition: background 150ms var(--topo-ease), color 150ms var(--topo-ease), transform 150ms var(--topo-ease);
}
.rn-topo-dock-item:hover {
  background: var(--topo-accent-soft);
  color: var(--topo-accent);
  transform: scale(1.06);
}
.rn-topo-dock-item:active {
  cursor: grabbing;
  transform: scale(0.96);
}
.rn-topo-dock-item svg {
  width: 19px;
  height: 19px;
  pointer-events: none;
}

/* Floating Ghost while Dragging from Dock */
.rn-topo-drag-ghost {
  position: fixed;
  pointer-events: none;
  z-index: 9999;
  transform: translate(-50%, -50%);
  padding: 8px 14px;
  border-radius: 14px;
  background: var(--topo-surface);
  border: 1.5px solid var(--topo-accent);
  box-shadow: 0 12px 28px rgba(35, 43, 39, 0.16);
  display: flex;
  align-items: center;
  gap: 8px;
  font-size: 12.5px;
  font-weight: 600;
  color: var(--topo-text);
  opacity: 0.94;
}
.rn-topo-drag-ghost svg { width: 18px; height: 18px; color: var(--topo-accent); }

/* Bottom-Center 46px Floating Pill Toolbar */
.rn-topo-toolbar {
  position: absolute;
  left: 50%;
  bottom: 16px;
  transform: translateX(-50%);
  height: 46px;
  padding: 0 8px;
  border-radius: 999px;
  background: var(--topo-pill);
  backdrop-filter: blur(14px);
  -webkit-backdrop-filter: blur(14px);
  border: 1px solid var(--topo-border);
  box-shadow: var(--topo-shadow), var(--topo-glaze);
  display: flex;
  align-items: center;
  gap: 3px;
  z-index: 40;
}
.rn-topo-tool-btn {
  height: 34px;
  min-width: 34px;
  padding: 0 9px;
  border-radius: 999px;
  border: none;
  background: transparent;
  color: var(--topo-text-2);
  font-family: var(--topo-sans);
  font-size: 12px;
  font-weight: 500;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 5px;
  cursor: pointer;
  white-space: nowrap;
  transition: background 150ms var(--topo-ease), color 150ms var(--topo-ease);
}
.rn-topo-tool-btn svg { width: 16px; height: 16px; flex-shrink: 0; }
.rn-topo-tool-btn:hover:not(:disabled) {
  background: var(--topo-inset);
  color: var(--topo-text);
}
.rn-topo-tool-btn.is-active {
  background: var(--topo-accent-soft);
  color: var(--topo-accent);
  font-weight: 600;
}
.rn-topo-tool-btn.is-danger:hover:not(:disabled) {
  background: rgba(199, 93, 87, 0.14);
  color: var(--topo-danger);
}
.rn-topo-tool-btn:disabled {
  opacity: 0.36;
  cursor: default;
}
.rn-topo-tool-sep {
  width: 1px;
  height: 20px;
  background: var(--topo-border);
  margin: 0 3px;
  flex-shrink: 0;
}

/* Bottom-Right Viewport Pill */
.rn-topo-viewport-pill {
  position: absolute;
  right: 16px;
  bottom: 20px;
  height: 38px;
  padding: 0 6px;
  border-radius: 999px;
  background: var(--topo-pill);
  backdrop-filter: blur(14px);
  -webkit-backdrop-filter: blur(14px);
  border: 1px solid var(--topo-border);
  box-shadow: var(--topo-shadow), var(--topo-glaze);
  display: flex;
  align-items: center;
  gap: 2px;
  z-index: 40;
}
.rn-topo-root.is-compact .rn-topo-viewport-pill {
  bottom: 72px;
  right: 16px;
}
.rn-topo-vp-btn {
  height: 28px;
  min-width: 28px;
  padding: 0 6px;
  border-radius: 999px;
  border: none;
  background: transparent;
  color: var(--topo-text-2);
  font-family: var(--topo-mono);
  font-variant-numeric: tabular-nums;
  font-size: 11.5px;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  transition: background 150ms var(--topo-ease), color 150ms var(--topo-ease);
}
.rn-topo-vp-btn svg { width: 15px; height: 15px; }
.rn-topo-vp-btn:hover {
  background: var(--topo-inset);
  color: var(--topo-text);
}
.rn-topo-vp-btn.is-active {
  background: var(--topo-accent-soft);
  color: var(--topo-accent);
}
.rn-topo-vp-zoom {
  min-width: 46px;
  font-weight: 500;
}

/* Right 260px Slide-Out Property Card */
.rn-topo-inspector {
  position: absolute;
  top: 16px;
  right: 16px;
  width: 260px;
  max-height: calc(100% - 86px);
  border-radius: 18px;
  background: var(--topo-pill);
  backdrop-filter: blur(16px);
  -webkit-backdrop-filter: blur(16px);
  border: 1px solid var(--topo-border);
  box-shadow: var(--topo-shadow), var(--topo-glaze);
  z-index: 45;
  display: flex;
  flex-direction: column;
  overflow: hidden;
  opacity: 0;
  pointer-events: none;
  transform: translateX(18px) scale(0.98);
  transition: opacity 200ms var(--topo-ease), transform 220ms var(--topo-ease);
}
.rn-topo-inspector.is-open {
  opacity: 1;
  pointer-events: auto;
  transform: translateX(0) scale(1);
}

.rn-topo-insp-head {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 12px 14px 10px;
  border-bottom: 1px solid var(--topo-border);
  flex-shrink: 0;
}
.rn-topo-insp-title {
  display: flex;
  align-items: center;
  gap: 7px;
  font-size: 13px;
  font-weight: 600;
  color: var(--topo-text);
}
.rn-topo-insp-title svg { width: 16px; height: 16px; color: var(--topo-accent); }
.rn-topo-insp-close {
  width: 26px;
  height: 26px;
  border-radius: 999px;
  border: none;
  background: transparent;
  color: var(--topo-text-2);
  display: flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  transition: background 150ms var(--topo-ease), color 150ms var(--topo-ease);
}
.rn-topo-insp-close:hover {
  background: var(--topo-inset);
  color: var(--topo-text);
}
.rn-topo-insp-close svg { width: 14px; height: 14px; }

.rn-topo-insp-body {
  padding: 12px 14px 14px;
  overflow-y: auto;
  display: flex;
  flex-direction: column;
  gap: 10px;
  scrollbar-width: thin;
}

.rn-topo-field {
  display: flex;
  flex-direction: column;
  gap: 4px;
}
.rn-topo-field-row {
  display: grid;
  grid-template-columns: 1fr 1fr;
  gap: 8px;
}
.rn-topo-label {
  font-size: 11.5px;
  font-weight: 500;
  color: var(--topo-text-2);
}
.rn-topo-input,
.rn-topo-select,
.rn-topo-textarea {
  width: 100%;
  box-sizing: border-box;
  border-radius: 10px;
  border: 1px solid var(--topo-border);
  background: var(--topo-surface);
  color: var(--topo-text);
  font-family: var(--topo-sans);
  font-size: 12.5px;
  padding: 6.5px 9px;
  outline: none;
  transition: border-color 150ms var(--topo-ease), box-shadow 150ms var(--topo-ease);
}
.rn-topo-input.is-mono {
  font-family: var(--topo-mono);
  font-variant-numeric: tabular-nums;
  font-size: 12px;
}
.rn-topo-select {
  -webkit-appearance: none;
  appearance: none;
  padding-right: 28px;
  cursor: pointer;
  background-image: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='12' height='12' viewBox='0 0 12 12' fill='none' stroke='%235B6862' stroke-width='1.6' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='M3 4.5L6 7.5L9 4.5'/%3E%3C/svg%3E");
  background-repeat: no-repeat;
  background-position: right 9px center;
}
.rn-topo-root[data-theme="dark"] .rn-topo-select {
  background-image: url("data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='12' height='12' viewBox='0 0 12 12' fill='none' stroke='%239FB0A7' stroke-width='1.6' stroke-linecap='round' stroke-linejoin='round'%3E%3Cpath d='M3 4.5L6 7.5L9 4.5'/%3E%3C/svg%3E");
}
.rn-topo-textarea {
  resize: vertical;
  min-height: 58px;
  line-height: 1.45;
}
.rn-topo-input:focus,
.rn-topo-select:focus,
.rn-topo-textarea:focus {
  border-color: var(--topo-accent);
  box-shadow: 0 0 0 3px rgba(75, 139, 120, 0.14);
}

.rn-topo-seg {
  display: grid;
  grid-template-columns: repeat(4, 1fr);
  gap: 4px;
  background: var(--topo-inset);
  padding: 3px;
  border-radius: 11px;
}
.rn-topo-seg.is-two {
  grid-template-columns: 1fr 1fr;
}
.rn-topo-seg-btn {
  border: none;
  border-radius: 8px;
  background: transparent;
  color: var(--topo-text-2);
  font-family: var(--topo-sans);
  font-size: 11.5px;
  padding: 5px 4px;
  cursor: pointer;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 4px;
  transition: background 150ms var(--topo-ease), color 150ms var(--topo-ease), box-shadow 150ms var(--topo-ease);
}
.rn-topo-seg-btn.is-active {
  background: var(--topo-surface);
  color: var(--topo-text);
  font-weight: 600;
  box-shadow: 0 1px 4px rgba(35, 43, 39, 0.08);
}
.rn-topo-status-dot-sm {
  width: 6px;
  height: 6px;
  border-radius: 999px;
  flex-shrink: 0;
}

.rn-topo-swatches {
  display: flex;
  flex-wrap: wrap;
  gap: 6px;
  align-items: center;
}
.rn-topo-swatch {
  width: 22px;
  height: 22px;
  border-radius: 999px;
  border: 2px solid transparent;
  padding: 0;
  cursor: pointer;
  position: relative;
  transition: transform 140ms var(--topo-ease), box-shadow 140ms var(--topo-ease);
}
.rn-topo-swatch:hover {
  transform: scale(1.12);
}
.rn-topo-swatch.is-active {
  box-shadow: 0 0 0 2px var(--topo-surface), 0 0 0 4px var(--topo-accent);
}
.rn-topo-swatch.is-default {
  background: var(--topo-inset);
  border: 1.5px dashed var(--topo-border-strong);
}

.rn-topo-toggle-row {
  display: flex;
  align-items: center;
  justify-content: space-between;
  padding: 4px 2px;
}
.rn-topo-switch {
  width: 36px;
  height: 20px;
  border-radius: 999px;
  background: var(--topo-inset);
  border: 1px solid var(--topo-border-strong);
  position: relative;
  cursor: pointer;
  transition: background 160ms var(--topo-ease), border-color 160ms var(--topo-ease);
}
.rn-topo-switch::after {
  content: '';
  position: absolute;
  top: 2px;
  left: 2px;
  width: 14px;
  height: 14px;
  border-radius: 999px;
  background: var(--topo-surface);
  box-shadow: 0 1px 3px rgba(0,0,0,0.18);
  transition: transform 160ms var(--topo-ease);
}
.rn-topo-switch.is-on {
  background: var(--topo-accent);
  border-color: var(--topo-accent);
}
.rn-topo-switch.is-on::after {
  transform: translateX(16px);
}

.rn-topo-endpoints {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 6px;
  padding: 7px 10px;
  border-radius: 11px;
  background: var(--topo-inset);
  font-size: 12px;
  color: var(--topo-text-2);
}
.rn-topo-endpoints-text {
  overflow: hidden;
  text-overflow: ellipsis;
  white-space: nowrap;
  flex: 1;
}
.rn-topo-swap-btn {
  width: 26px;
  height: 26px;
  border-radius: 8px;
  border: none;
  background: var(--topo-surface);
  color: var(--topo-text-2);
  display: flex;
  align-items: center;
  justify-content: center;
  cursor: pointer;
  flex-shrink: 0;
}
.rn-topo-swap-btn:hover { color: var(--topo-accent); }
.rn-topo-swap-btn svg { width: 14px; height: 14px; }

.rn-topo-del-btn {
  margin-top: 4px;
  width: 100%;
  height: 34px;
  border-radius: 11px;
  border: 1px solid rgba(199, 93, 87, 0.25);
  background: rgba(199, 93, 87, 0.08);
  color: var(--topo-danger);
  font-family: var(--topo-sans);
  font-size: 12.5px;
  font-weight: 500;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 6px;
  cursor: pointer;
  transition: background 150ms var(--topo-ease), border-color 150ms var(--topo-ease);
}
.rn-topo-del-btn:hover {
  background: rgba(199, 93, 87, 0.16);
  border-color: rgba(199, 93, 87, 0.45);
}
.rn-topo-del-btn svg { width: 15px; height: 15px; }

/* Subtle Empty State Hint */
.rn-topo-empty {
  position: absolute;
  left: 50%;
  top: 48%;
  transform: translate(-50%, -50%);
  text-align: center;
  pointer-events: none;
  color: var(--topo-text-3);
  max-width: 340px;
}
.rn-topo-empty-title {
  font-size: 15px;
  font-weight: 600;
  color: var(--topo-text-2);
  margin-bottom: 6px;
}
.rn-topo-empty-sub {
  font-size: 12.5px;
  line-height: 1.65;
}

/* LAN Discovery Scan Popover */
@keyframes rn-topo-pulse {
  0%   { transform: scale(0.92); box-shadow: 0 0 0 0 rgba(75, 139, 120, 0.45); }
  70%  { transform: scale(1.05); box-shadow: 0 0 0 7px rgba(75, 139, 120, 0); }
  100% { transform: scale(0.92); box-shadow: 0 0 0 0 rgba(75, 139, 120, 0); }
}

.rn-topo-pulse-dot {
  width: 8px;
  height: 8px;
  border-radius: 999px;
  background: var(--topo-accent);
  display: inline-block;
  flex-shrink: 0;
  animation: rn-topo-pulse 1.4s ease-out infinite;
}

.rn-topo-scan-popover {
  position: absolute;
  left: 50%;
  bottom: 72px;
  transform: translateX(-50%) translateY(8px) scale(0.98);
  width: 296px;
  border-radius: 18px;
  background: var(--topo-pill);
  backdrop-filter: blur(16px);
  -webkit-backdrop-filter: blur(16px);
