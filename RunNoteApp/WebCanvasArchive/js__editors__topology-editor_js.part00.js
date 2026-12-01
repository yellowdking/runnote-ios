// 润记 (RunNote) — Network & Device Topology Canvas Editor
// Pure Vanilla ES2022, zero external dependencies, "润" ceramic jade aesthetic.

const GRID_SIZE = 16;
const NODE_W = 156;
const NODE_H = 64;
const CORNER_RADIUS = 12;
const MIN_ZOOM = 0.25;
const MAX_ZOOM = 2.5;
const MAX_HISTORY = 60;

// 8-color Morandi Jade Canvas Palette (#10)
const PALETTE = [
  { hex: '#4B8B78', name: '青瓷' },
  { hex: '#4E7FA8', name: '远山蓝' },
  { hex: '#C88A52', name: '琥珀' },
  { hex: '#C4686D', name: '胭脂' },
  { hex: '#8772A8', name: '藕荷' },
  { hex: '#6C9A5E', name: '竹青' },
  { hex: '#2B3530', name: '墨玉' },
  { hex: '#8F9994', name: '浅石' },
];

const DEVICE_TYPES = [
  { type: 'router',   label: '路由器',   short: '路由',   defaultColor: '#4B8B78', defaultRole: '核心路由' },
  { type: 'switch',   label: '交换机',   short: '交换机', defaultColor: '#4E7FA8', defaultRole: '汇聚交换' },
  { type: 'firewall', label: '防火墙',   short: '防火墙', defaultColor: '#C4686D', defaultRole: '安全网关' },
  { type: 'server',   label: '服务器',   short: '服务器', defaultColor: '#8772A8', defaultRole: '应用主机' },
  { type: 'nas',      label: 'NAS 存储', short: 'NAS',    defaultColor: '#C88A52', defaultRole: '存储阵列' },
  { type: 'pc',       label: '电脑终端', short: 'PC',     defaultColor: '#2B3530', defaultRole: '工作站' },
  { type: 'ap',       label: '无线 AP',  short: 'AP',     defaultColor: '#4B8B78', defaultRole: 'Wi-Fi 覆盖' },
  { type: 'modem',    label: '光猫',     short: '光猫',   defaultColor: '#6C9A5E', defaultRole: '宽带接入' },
  { type: 'cloud',    label: '互联网/云', short: '云端',   defaultColor: '#4E7FA8', defaultRole: '外网 / ISP' },
  { type: 'iot',      label: '智能设备', short: 'IoT',    defaultColor: '#C88A52', defaultRole: '物联网终端' },
  { type: 'printer',  label: '打印机',   short: '打印机', defaultColor: '#8F9994', defaultRole: '网络打印' },
];

const DEVICE_MAP = Object.fromEntries(DEVICE_TYPES.map((d) => [d.type, d]));

const STATUS_OPTIONS = [
  { value: 'online',  label: '在线', light: '#4B8B78', dark: '#6BB39B' },
  { value: 'warn',    label: '告警', light: '#C88A52', dark: '#DFA26A' },
  { value: 'offline', label: '离线', light: '#C75D57', dark: '#E07872' },
  { value: 'none',    label: '无',   light: 'transparent', dark: 'transparent' },
];

// Rounded-stroke inline SVG fallbacks for all 11 device types
const FALLBACK_DEVICE_SVGS = {
  router: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="13" width="18" height="7" rx="3"/><path d="M7 16.5h.01M10.5 16.5h.01M14 16.5h3"/><path d="M7.5 13V8.5M16.5 13V8.5"/><path d="M5 7a4 4 0 0 1 5 0M14 7a4 4 0 0 1 5 0"/></svg>`,
  switch: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="6" width="18" height="12" rx="3"/><path d="M7 10h6m-2-2 2 2-2 2"/><path d="M17 14h-6m2-2-2 2 2 2"/></svg>`,
  firewall: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M12 3.5 5 6.5v5c0 4.4 3 7.6 7 9 4-1.4 7-4.6 7-9v-5l-7-3Z"/><path d="M6.5 11.5h11M9.5 11.5v4.8M14.5 11.5v4.8M12 7.5v4"/></svg>`,
  server: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="4" width="16" height="6.5" rx="2.2"/><rect x="4" y="13.5" width="16" height="6.5" rx="2.2"/><path d="M7.5 7.25h.01M7.5 16.75h.01M11 7.25h5.5M11 16.75h5.5"/></svg>`,
  nas: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="4" width="16" height="16" rx="3"/><path d="M9.5 4v16M14.5 4v16"/><path d="M6.75 8.5v3M12 8.5v3M17.25 8.5v3"/><circle cx="6.75" cy="15.5" r=".7" fill="currentColor"/><circle cx="12" cy="15.5" r=".7" fill="currentColor"/><circle cx="17.25" cy="15.5" r=".7" fill="currentColor"/></svg>`,
  pc: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="3.5" y="4.5" width="17" height="11.5" rx="2.5"/><path d="M9 19.5h6M12 16v3.5"/></svg>`,
  ap: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="15" r="2.2"/><path d="M8.5 11.8a5 5 0 0 1 7 0"/><path d="M5.5 8.8a9.2 9.2 0 0 1 13 0"/><path d="M12 17.2V20"/></svg>`,
  modem: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="4" y="11" width="16" height="8" rx="3"/><path d="M8 15h.01M11.5 15h.01M15 15h1.5"/><path d="M16.5 11V5.5"/><circle cx="16.5" cy="5" r="1" fill="currentColor"/></svg>`,
  cloud: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M7.5 18.5h9.2a4.3 4.3 0 0 0 .8-8.53A5.8 5.8 0 0 0 6.3 8.8a4.2 4.2 0 0 0 1.2 9.7Z"/></svg>`,
  iot: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="7" y="7" width="10" height="10" rx="2.5"/><circle cx="12" cy="12" r="2"/><path d="M12 4v3M12 17v3M4 12h3M17 12h3M6.5 6.5l1.6 1.6M15.9 15.9l1.6 1.6M17.5 6.5l-1.6 1.6M8.1 15.9l-1.6 1.6"/></svg>`,
  printer: `<svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M7 9V5.5A1.5 1.5 0 0 1 8.5 4h7A1.5 1.5 0 0 1 17 5.5V9"/><rect x="4" y="9" width="16" height="8" rx="2.5"/><path d="M7 14h10v4.5a1.5 1.5 0 0 1-1.5 1.5h-7A1.5 1.5 0 0 1 7 18.5V14Z"/><path d="M16 11.5h.01"/></svg>`,
};

// Rounded UI icons for floating toolbars
const UI_SVGS = {
  select: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M5 3.5 15.5 10l-4.7 1.1-2.2 4.4L5 3.5Z"/></svg>`,
  connect: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><circle cx="4.5" cy="14.5" r="2"/><circle cx="15.5" cy="5.5" r="2"/><path d="M6.5 14.5H9a2 2 0 0 0 2-2v-5a2 2 0 0 1 2-2h.5"/></svg>`,
  subnet: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="4" width="14" height="12" rx="3.5" stroke-dasharray="3 2.5"/><path d="M6.5 8h4"/></svg>`,
  ortho: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 14.5H8a2 2 0 0 0 2-2v-5a2 2 0 0 1 2-2h4.5"/></svg>`,
  curved: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 14.5C9.5 14.5 10.5 5.5 16.5 5.5"/></svg>`,
  snap: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M6 4v5a4 4 0 0 0 8 0V4"/><path d="M6 7h2.5M11.5 7H14"/></svg>`,
  tidy: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="3.5" width="5.5" height="5" rx="1.5"/><rect x="11.5" y="3.5" width="5.5" height="5" rx="1.5"/><rect x="7.25" y="11.5" width="5.5" height="5" rx="1.5"/><path d="M5.75 8.5v1.5h8.5V8.5M10 10v1.5"/></svg>`,
  undo: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M6.5 6.5 3.5 9.5l3 3"/><path d="M4 9.5h8a4 4 0 1 1 0 8H9.5"/></svg>`,
  redo: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M13.5 6.5 16.5 9.5l-3 3"/><path d="M16 9.5H8a4 4 0 1 0 0 8h2.5"/></svg>`,
  trash: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M4.5 6h11M8 6V4.5A1 1 0 0 1 9 3.5h2a1 1 0 0 1 1 1V6"/><path d="M6 6l.8 9.2a1.5 1.5 0 0 0 1.5 1.3h3.4a1.5 1.5 0 0 0 1.5-1.3L14 6"/></svg>`,
  fit: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M3.5 7V4.5a1 1 0 0 1 1-1H7M13 3.5h2.5a1 1 0 0 1 1 1V7M16.5 13v2.5a1 1 0 0 1-1 1H13M7 16.5H4.5a1 1 0 0 1-1-1V13"/></svg>`,
  grid: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><circle cx="5" cy="5" r="1" fill="currentColor" stroke="none"/><circle cx="10" cy="5" r="1" fill="currentColor" stroke="none"/><circle cx="15" cy="5" r="1" fill="currentColor" stroke="none"/><circle cx="5" cy="10" r="1" fill="currentColor" stroke="none"/><circle cx="10" cy="10" r="1" fill="currentColor" stroke="none"/><circle cx="15" cy="10" r="1" fill="currentColor" stroke="none"/><circle cx="5" cy="15" r="1" fill="currentColor" stroke="none"/><circle cx="10" cy="15" r="1" fill="currentColor" stroke="none"/><circle cx="15" cy="15" r="1" fill="currentColor" stroke="none"/></svg>`,
  chevronLeft: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M12.5 5 7.5 10l5 5"/></svg>`,
  chevronRight: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M7.5 5 12.5 10l-5 5"/></svg>`,
  close: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="M5.5 5.5 14.5 14.5M14.5 5.5l-9 9"/></svg>`,
  swap: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><path d="M4.5 7.5h11m-2.5-2.5 2.5 2.5-2.5 2.5M15.5 12.5h-11m2.5-2.5-2.5 2.5 2.5 2.5"/></svg>`,
  radar: `<svg viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" stroke-linejoin="round"><circle cx="10" cy="10" r="7"/><path d="M10 10 14.6 5.4"/><path d="M10 6a4 4 0 1 0 4 4"/><circle cx="10" cy="10" r="1.2" fill="currentColor" stroke="none"/></svg>`,
};

function injectStyles() {
  if (document.getElementById('rn-topo-styles')) return;
  const style = document.createElement('style');
  style.id = 'rn-topo-styles';
  style.textContent = `
.rn-topo-root {
  --topo-bg: var(--bg-window, #F4F2EC);
  --topo-surface: var(--bg-surface, #FCFBF8);
  --topo-pill: var(--bg-pill, rgba(252, 251, 248, 0.88));
  --topo-inset: var(--bg-inset, #F0EFE9);
  --topo-border: var(--border-soft, rgba(45, 58, 52, 0.09));
  --topo-border-strong: rgba(45, 58, 52, 0.16);
  --topo-text: var(--text-primary, #232B27);
  --topo-text-2: var(--text-secondary, #5B6862);
  --topo-text-3: var(--text-muted, #8B9791);
  --topo-accent: var(--accent, #4B8B78);
  --topo-accent-soft: var(--accent-soft, #E5F1EC);
  --topo-amber: var(--amber, #C88A52);
  --topo-danger: var(--danger, #C75D57);
  --topo-dot: rgba(45, 58, 52, 0.14);
  --topo-shadow: 0 6px 20px rgba(35, 43, 39, 0.07), 0 1px 3px rgba(35, 43, 39, 0.04);
  --topo-shadow-card: 0 4px 14px rgba(35, 43, 39, 0.06), 0 1px 2px rgba(35, 43, 39, 0.04);
  --topo-glaze: inset 0 1px 0 rgba(255, 255, 255, 0.78);
  --topo-ease: var(--ease-run, cubic-bezier(0.22, 1, 0.36, 1));
  --topo-sans: var(--font-sans, 'Microsoft YaHei UI', 'Segoe UI Variable', 'Segoe UI', sans-serif);
  --topo-mono: var(--font-mono, 'Cascadia Mono', 'Consolas', monospace);

  position: relative;
  width: 100%;
  height: 100%;
  overflow: hidden;
  background-color: var(--topo-bg);
  font-family: var(--topo-sans);
  color: var(--topo-text);
  user-select: none;
  -webkit-user-select: none;
  outline: none;
}

.rn-topo-root[data-theme="dark"] {
  --topo-bg: var(--bg-window, #161B19);
  --topo-surface: var(--bg-surface, #212A26);
  --topo-pill: var(--bg-pill, rgba(33, 42, 38, 0.88));
  --topo-inset: var(--bg-inset, #181F1C);
  --topo-border: var(--border-soft, rgba(220, 236, 228, 0.10));
  --topo-border-strong: rgba(220, 236, 228, 0.18);
  --topo-text: var(--text-primary, #E7EFEA);
  --topo-text-2: var(--text-secondary, #9FB0A7);
  --topo-text-3: var(--text-muted, #6E8077);
  --topo-accent: var(--accent, #6BB39B);
  --topo-accent-soft: var(--accent-soft, rgba(107, 179, 155, 0.16));
  --topo-amber: var(--amber, #DFA26A);
  --topo-danger: var(--danger, #E07872);
  --topo-dot: rgba(220, 236, 228, 0.11);
  --topo-shadow: 0 10px 28px rgba(0, 0, 0, 0.34), 0 1px 3px rgba(0, 0, 0, 0.24);
  --topo-shadow-card: 0 6px 18px rgba(0, 0, 0, 0.28), 0 1px 2px rgba(0, 0, 0, 0.22);
  --topo-glaze: inset 0 1px 0 rgba(255, 255, 255, 0.06);
}

.rn-topo-stage {
  position: absolute;
  inset: 0;
  overflow: hidden;
  cursor: grab;
  touch-action: none;
}
.rn-topo-stage.is-grid {
  background-image: radial-gradient(circle, var(--topo-dot) 1.15px, transparent 1.15px);
}
.rn-topo-stage.is-panning {
  cursor: grabbing;
}
.rn-topo-stage.is-connect-mode {
  cursor: crosshair;
}

.rn-topo-world {
  position: absolute;
  left: 0;
  top: 0;
  transform-origin: 0 0;
  will-change: transform;
}

/* Subnet / VLAN Group Containers */
.rn-topo-groups-layer {
  position: absolute;
  left: 0;
  top: 0;
}

.rn-topo-group {
  position: absolute;
  border-radius: 18px;
  border: 1.5px dashed var(--group-border, rgba(75, 139, 120, 0.45));
  background: var(--group-bg, rgba(75, 139, 120, 0.06));
  box-sizing: border-box;
  transition: box-shadow 180ms var(--topo-ease), border-color 180ms var(--topo-ease);
  cursor: move;
}
.rn-topo-group:hover {
  border-color: var(--group-color, #4B8B78);
}
.rn-topo-group.is-selected {
  border-style: solid;
  border-color: var(--group-color, var(--topo-accent));
  box-shadow: 0 0 0 3px var(--group-ring, rgba(75, 139, 120, 0.16));
}

.rn-topo-group-header {
  position: absolute;
  top: 9px;
  left: 12px;
  right: 12px;
  display: flex;
  flex-wrap: wrap;
  align-items: center;
  gap: 4px 8px;
  pointer-events: auto;
}
.rn-topo-group-title {
  font-size: 12px;
  font-weight: 600;
  color: var(--group-color, var(--topo-accent));
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.rn-topo-group-cidr {
  font-family: var(--topo-mono);
  font-variant-numeric: tabular-nums;
  font-size: 10px;
  line-height: 1;
  padding: 3px 7px;
  border-radius: 999px;
  background: var(--topo-surface);
  border: 1px solid var(--topo-border);
  color: var(--topo-text-2);
  white-space: nowrap;
  max-width: 100%;
  overflow: hidden;
  text-overflow: ellipsis;
}
.rn-topo-group-resize {
  position: absolute;
  right: 4px;
  bottom: 4px;
  width: 18px;
  height: 18px;
  border-radius: 6px;
  cursor: nwse-resize;
  display: flex;
  align-items: center;
  justify-content: center;
  opacity: 0.45;
  transition: opacity 160ms var(--topo-ease), background 160ms var(--topo-ease);
}
.rn-topo-group:hover .rn-topo-group-resize,
.rn-topo-group.is-selected .rn-topo-group-resize {
  opacity: 0.9;
}
.rn-topo-group-resize::after {
  content: '';
  width: 8px;
  height: 8px;
  border-right: 2px solid var(--group-color, var(--topo-accent));
  border-bottom: 2px solid var(--group-color, var(--topo-accent));
  border-bottom-right-radius: 3px;
}

/* SVG Links Layer */
.rn-topo-links-svg {
  position: absolute;
  left: 0;
  top: 0;
  width: 1px;
  height: 1px;
  overflow: visible;
  pointer-events: none;
}
.rn-topo-link-hit {
  fill: none;
  stroke: transparent;
  stroke-width: 16;
  cursor: pointer;
  pointer-events: stroke;
}
.rn-topo-link-path {
  fill: none;
  stroke-width: 2.2;
  stroke-linecap: round;
  stroke-linejoin: round;
  pointer-events: none;
  transition: stroke-width 150ms var(--topo-ease);
}
.rn-topo-link-group:hover .rn-topo-link-path {
  stroke-width: 3;
}
.rn-topo-link-group.is-selected .rn-topo-link-path {
  stroke-width: 3.2;
}
.rn-topo-link-glow {
  fill: none;
  stroke-width: 8;
  stroke-linecap: round;
  stroke-linejoin: round;
  opacity: 0;
  pointer-events: none;
  transition: opacity 160ms var(--topo-ease);
}
.rn-topo-link-group.is-selected .rn-topo-link-glow {
  opacity: 0.22;
}
.rn-topo-link-preview {
  fill: none;
  stroke: var(--topo-accent);
  stroke-width: 2.2;
  stroke-dasharray: 6 5;
  stroke-linecap: round;
  pointer-events: none;
}
.rn-topo-guide-line {
  stroke: var(--topo-accent);
  stroke-width: 1;
  stroke-dasharray: 4 4;
  opacity: 0.72;
  pointer-events: none;
}

/* Solid-pill Link Label Badges */
.rn-topo-labels-layer {
  position: absolute;
  left: 0;
  top: 0;
  z-index: 12;
  pointer-events: none;
}
.rn-topo-link-badge {
  position: absolute;
  transform: translate(-50%, -50%);
  padding: 2px 7px;
  max-width: 168px;
  overflow: hidden;
  text-overflow: ellipsis;
  border-radius: 999px;
  background: var(--topo-surface);
  border: 1px solid var(--topo-border-strong);
  box-shadow: 0 2px 8px rgba(35, 43, 39, 0.06);
  font-family: var(--topo-mono);
  font-variant-numeric: tabular-nums;
  font-size: 10px;
  line-height: 1.35;
  color: var(--topo-text-2);
  white-space: nowrap;
  pointer-events: auto;
  cursor: pointer;
  transition: border-color 160ms var(--topo-ease), color 160ms var(--topo-ease), box-shadow 160ms var(--topo-ease);
}
.rn-topo-link-badge:hover {
  border-color: var(--topo-accent);
  color: var(--topo-text);
}
.rn-topo-link-badge.is-selected {
  border-color: var(--topo-accent);
  color: var(--topo-accent);
  box-shadow: 0 0 0 3px rgba(75, 139, 120, 0.16);
}

/* Device Cards */
.rn-topo-nodes-layer {
  position: absolute;
  left: 0;
  top: 0;
}
.rn-topo-node {
  position: absolute;
  width: ${NODE_W}px;
  height: ${NODE_H}px;
  border-radius: 14px;
  background: var(--topo-surface);
  border: 1px solid var(--topo-border);
  box-shadow: var(--topo-shadow-card), var(--topo-glaze);
  box-sizing: border-box;
  display: flex;
  align-items: center;
  gap: 8px;
  padding: 0 9px;
  cursor: grab;
  transition: box-shadow 180ms var(--topo-ease), border-color 180ms var(--topo-ease);
}
.rn-topo-node:hover {
  border-color: var(--topo-border-strong);
  box-shadow: var(--topo-shadow), var(--topo-glaze);
}
.rn-topo-node.is-dragging {
  cursor: grabbing;
  box-shadow: 0 12px 28px rgba(35, 43, 39, 0.14), var(--topo-glaze);
  z-index: 30;
}
.rn-topo-node.is-selected {
  border-color: var(--topo-accent);
  box-shadow: 0 0 0 3px rgba(75, 139, 120, 0.20), var(--topo-shadow-card), var(--topo-glaze);
}
.rn-topo-node.is-connect-source {
  border-color: var(--topo-accent);
  box-shadow: 0 0 0 3px rgba(75, 139, 120, 0.28), var(--topo-shadow-card);
}
.rn-topo-node.is-connect-target {
  border-color: var(--topo-accent);
  box-shadow: 0 0 0 4px rgba(75, 139, 120, 0.24), var(--topo-shadow-card);
}

.rn-topo-node-icon {
  width: 32px;
  height: 32px;
  border-radius: 9px;
  flex-shrink: 0;
  display: flex;
  align-items: center;
  justify-content: center;
  background: var(--node-tint, rgba(75, 139, 120, 0.12));
  color: var(--node-color, var(--topo-accent));
}
.rn-topo-node-icon svg {
  width: 19px;
  height: 19px;
  display: block;
}

.rn-topo-node-info {
  min-width: 0;
  flex: 1;
  display: flex;
  flex-direction: column;
  gap: 2px;
}
.rn-topo-node-name {
  font-size: 12.5px;
  font-weight: 600;
  line-height: 1.25;
  color: var(--topo-text);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
  padding-right: 9px;
}
.rn-topo-node-sub {
  font-family: var(--topo-mono);
  font-variant-numeric: tabular-nums;
  font-size: 10.5px;
  line-height: 1.25;
  color: var(--topo-text-2);
  white-space: nowrap;
  overflow: hidden;
  text-overflow: ellipsis;
}
.rn-topo-node-sub.is-role {
  font-family: var(--topo-sans);
  color: var(--topo-text-3);
}

.rn-topo-node-status {
  position: absolute;
  top: 9px;
  right: 9px;
  width: 7px;
  height: 7px;
  border-radius: 999px;
  box-shadow: 0 0 0 2.5px var(--topo-surface);
}

/* Magnetic Port Anchors */
.rn-topo-port {
  position: absolute;
  width: 12px;
  height: 12px;
  border-radius: 999px;
  background: var(--topo-surface);
  border: 2px solid var(--topo-accent);
  box-shadow: 0 0 0 0 rgba(75, 139, 120, 0.24);
  opacity: 0;
  transform: scale(0.75);
  cursor: crosshair;
  z-index: 10;
  transition: opacity 150ms var(--topo-ease), transform 150ms var(--topo-ease), box-shadow 150ms var(--topo-ease), background 150ms var(--topo-ease);
}
.rn-topo-port[data-port="top"]    { left: 50%; top: -6px; margin-left: -6px; }
.rn-topo-port[data-port="right"]  { right: -6px; top: 50%; margin-top: -6px; }
.rn-topo-port[data-port="bottom"] { left: 50%; bottom: -6px; margin-left: -6px; }
.rn-topo-port[data-port="left"]   { left: -6px; top: 50%; margin-top: -6px; }

.rn-topo-node:hover .rn-topo-port,
.rn-topo-node.is-selected .rn-topo-port,
.rn-topo-root.is-connecting .rn-topo-port,
.rn-topo-stage.is-connect-mode .rn-topo-port {
  opacity: 1;
  transform: scale(1);
}
.rn-topo-port:hover,
.rn-topo-port.is-snap-target {
  background: var(--topo-accent);
  transform: scale(1.28);
  box-shadow: 0 0 0 5px rgba(75, 139, 120, 0.24);
}

/* Left Collapsible 56px Compact Vertical Device Dock Pill */
.rn-topo-dock {
  position: absolute;
  left: 16px;
  top: 50%;
  transform: translateY(-50%);
  width: 56px;
  max-height: calc(100% - 96px);
  border-radius: 28px;
  background: var(--topo-pill);
  backdrop-filter: blur(14px);
  -webkit-backdrop-filter: blur(14px);
  border: 1px solid var(--topo-border);
  box-shadow: var(--topo-shadow), var(--topo-glaze);
  display: flex;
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
