  color: var(--topo-text);
}
.rn-topo-scan-title svg {
  width: 16px;
  height: 16px;
  color: var(--topo-accent);
}
.rn-topo-scan-body {
  padding: 12px 14px 14px;
  display: flex;
  flex-direction: column;
  gap: 10px;
}
.rn-topo-scan-status {
  display: flex;
  align-items: center;
  gap: 9px;
  padding: 9px 11px;
  border-radius: 12px;
  background: var(--topo-accent-soft);
  color: var(--topo-accent);
  font-size: 12.5px;
  font-weight: 500;
}
.rn-topo-scan-result {
  display: flex;
  align-items: center;
  justify-content: space-between;
  gap: 8px;
  padding: 8px 11px;
  border-radius: 12px;
  background: var(--topo-inset);
  font-size: 12.5px;
  font-weight: 600;
  color: var(--topo-text);
}
.rn-topo-scan-cidr-chip {
  font-family: var(--topo-mono);
  font-variant-numeric: tabular-nums;
  font-size: 10.5px;
  font-weight: 500;
  padding: 2px 7px;
  border-radius: 999px;
  background: var(--topo-surface);
  border: 1px solid var(--topo-border);
  color: var(--topo-text-2);
}
.rn-topo-scan-error {
  padding: 7px 10px;
  border-radius: 10px;
  background: rgba(199, 93, 87, 0.10);
  color: var(--topo-danger);
  font-size: 12px;
  line-height: 1.4;
}
.rn-topo-scan-actions {
  display: flex;
  gap: 8px;
}
.rn-topo-btn-primary,
.rn-topo-btn-soft {
  flex: 1;
  height: 34px;
  border-radius: 11px;
  font-family: var(--topo-sans);
  font-size: 12.5px;
  font-weight: 500;
  cursor: pointer;
  display: inline-flex;
  align-items: center;
  justify-content: center;
  gap: 6px;
  transition: opacity 150ms var(--topo-ease), background 150ms var(--topo-ease), border-color 150ms var(--topo-ease);
}
.rn-topo-btn-primary {
  border: none;
  background: var(--topo-accent);
  color: #FCFBF8;
}
.rn-topo-root[data-theme="dark"] .rn-topo-btn-primary {
  color: #131917;
  font-weight: 600;
}
.rn-topo-btn-primary:hover:not(:disabled) {
  opacity: 0.92;
}
.rn-topo-btn-primary:disabled {
  opacity: 0.5;
  cursor: default;
}
.rn-topo-btn-soft {
  border: 1px solid var(--topo-border-strong);
  background: var(--topo-surface);
  color: var(--topo-text);
}
.rn-topo-btn-soft:hover:not(:disabled) {
  border-color: var(--topo-accent);
  color: var(--topo-accent);
}
`;
  document.head.appendChild(style);
}

// Utilities
function uid(prefix) {
  return `${prefix}_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 7)}`;
}

function clamp(v, min, max) {
  return Math.max(min, Math.min(max, v));
}

function snapVal(v, enabled) {
  return enabled ? Math.round(v / GRID_SIZE) * GRID_SIZE : Math.round(v);
}

function escapeHtml(str) {
  return String(str ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;');
}

function escapeXml(str) {
  return String(str ?? '')
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

function hexToRgba(hex, alpha) {
  if (!hex || typeof hex !== 'string') return `rgba(75, 139, 120, ${alpha})`;
  const clean = hex.replace('#', '').trim();
  if (clean.length === 3) {
    const r = parseInt(clean[0] + clean[0], 16);
    const g = parseInt(clean[1] + clean[1], 16);
    const b = parseInt(clean[2] + clean[2], 16);
    return `rgba(${r}, ${g}, ${b}, ${alpha})`;
  }
  if (clean.length === 6) {
    const r = parseInt(clean.slice(0, 2), 16);
    const g = parseInt(clean.slice(2, 4), 16);
    const b = parseInt(clean.slice(4, 6), 16);
    if (!Number.isNaN(r) && !Number.isNaN(g) && !Number.isNaN(b)) {
      return `rgba(${r}, ${g}, ${b}, ${alpha})`;
    }
  }
  return `rgba(75, 139, 120, ${alpha})`;
}

function adaptColor(hex, isDark) {
  if (!hex) return isDark ? '#6BB39B' : '#4B8B78';
  if (isDark && hex.toUpperCase() === '#2B3530') return '#D4E2DA';
  if (isDark && hex.toUpperCase() === '#4B8B78') return '#6BB39B';
  return hex;
}

function getStatusColor(status, isDark) {
  const opt = STATUS_OPTIONS.find((s) => s.value === status);
  if (!opt || opt.value === 'none') return null;
  return isDark ? opt.dark : opt.light;
}

function estimateTextWidth(text, fontSize = 10) {
  let width = 0;
  for (const ch of String(text || '')) {
    width += ch.charCodeAt(0) > 255 ? fontSize * 1.02 : fontSize * 0.62;
  }
  return width;
}

function truncateToWidth(text, maxWidth, fontSize = 12.5) {
  const s = String(text || '');
  if (estimateTextWidth(s, fontSize) <= maxWidth) return s;
  let acc = '';
  const ellW = estimateTextWidth('…', fontSize);
  for (const ch of s) {
    const next = acc + ch;
    if (estimateTextWidth(next, fontSize) + ellW > maxWidth) break;
    acc = next;
  }
  return acc ? `${acc}…` : s.slice(0, 1);
}

function resolveBadgePlacements(badgeItems, nodes) {
  // Smart non-overlapping badge placement: avoid colliding with device cards and other badges
  const placed = [];
  const bh = 20;

  function overlapsNode(cx, cy, bw) {
    const x1 = cx - bw / 2 - 3;
    const x2 = cx + bw / 2 + 3;
    const y1 = cy - bh / 2 - 3;
    const y2 = cy + bh / 2 + 3;
    for (const n of nodes) {
      if (x1 < n.x + NODE_W && x2 > n.x && y1 < n.y + NODE_H && y2 > n.y) {
        return true;
      }
    }
    return false;
  }

  function overlapsPlaced(cx, cy, bw) {
    const x1 = cx - bw / 2 - 4;
    const x2 = cx + bw / 2 + 4;
    const y1 = cy - bh / 2 - 4;
    const y2 = cy + bh / 2 + 4;
    for (const p of placed) {
      if (x1 < p.x + p.w / 2 && x2 > p.x - p.w / 2 && y1 < p.y + bh / 2 && y2 > p.y - bh / 2) {
        return true;
      }
    }
    return false;
  }

  for (const item of badgeItems) {
    const bw = Math.min(168, Math.ceil(estimateTextWidth(item.text, 9.8) + 16));
    const candidates = [
      { x: item.mid.x, y: item.mid.y },
      { x: item.mid.x, y: item.mid.y - 18 },
      { x: item.mid.x, y: item.mid.y + 18 },
      { x: item.mid.x, y: item.mid.y - 34 },
      { x: item.mid.x, y: item.mid.y + 34 },
      { x: item.mid.x, y: item.mid.y + 48 },
      { x: item.mid.x, y: item.mid.y - 48 },
      { x: item.mid.x + 28, y: item.mid.y - 18 },
      { x: item.mid.x - 28, y: item.mid.y + 18 },
    ];
    let chosen = candidates[0];
    for (const cand of candidates) {
      if (!overlapsNode(cand.x, cand.y, bw) && !overlapsPlaced(cand.x, cand.y, bw)) {
        chosen = cand;
        break;
      }
    }
    // Fallback if all touch a node: prefer one that at least doesn't collide with another badge
    if (overlapsPlaced(chosen.x, chosen.y, bw)) {
      for (const cand of candidates) {
        if (!overlapsPlaced(cand.x, cand.y, bw)) {
          chosen = cand;
          break;
        }
      }
    }
    const finalItem = { ...item, x: chosen.x, y: chosen.y, w: bw, h: bh };
    placed.push(finalItem);
  }
  return placed;
}

function formatLinkLabel(link) {
  const parts = [];
  if (link.bandwidth && link.bandwidth.trim()) parts.push(link.bandwidth.trim());
  if (link.vlan && link.vlan.trim()) {
    const v = link.vlan.trim();
    parts.push(/^vlan/i.test(v) ? v : `VLAN ${v}`);
  }
  if (link.label && link.label.trim()) parts.push(link.label.trim());
  return parts.join(' · ');
}

function deepClone(obj) {
  return JSON.parse(JSON.stringify(obj));
}

function normalizeContent(raw) {
  const src = raw && typeof raw === 'object' ? raw : {};
  const vp = src.viewport && typeof src.viewport === 'object' ? src.viewport : {};
  const groups = Array.isArray(src.groups)
    ? src.groups.map((g) => ({
        id: g.id || uid('grp'),
        title: typeof g.title === 'string' ? g.title : '新网段分组',
        subnet: typeof g.subnet === 'string' ? g.subnet : '',
        x: Number.isFinite(Number(g.x)) ? Number(g.x) : 80,
        y: Number.isFinite(Number(g.y)) ? Number(g.y) : 80,
        w: Math.max(180, Number.isFinite(Number(g.w)) ? Number(g.w) : 320),
        h: Math.max(120, Number.isFinite(Number(g.h)) ? Number(g.h) : 200),
        color: g.color || '#4B8B78',
      }))
    : [];

  const nodes = Array.isArray(src.nodes)
    ? src.nodes.map((n) => {
        const dt = DEVICE_MAP[n.deviceType] ? n.deviceType : 'router';
        return {
          id: n.id || uid('dev'),
          deviceType: dt,
          name: typeof n.name === 'string' ? n.name : DEVICE_MAP[dt].label,
          ip: typeof n.ip === 'string' ? n.ip : '',
          mac: typeof n.mac === 'string' ? n.mac : '',
          role: typeof n.role === 'string' ? n.role : '',
          status: ['online', 'warn', 'offline', 'none'].includes(n.status) ? n.status : 'online',
          notes: typeof n.notes === 'string' ? n.notes : '',
          x: Number.isFinite(Number(n.x)) ? Number(n.x) : 160,
          y: Number.isFinite(Number(n.y)) ? Number(n.y) : 160,
          color: n.color || DEVICE_MAP[dt].defaultColor,
        };
      })
    : [];

  const nodeIds = new Set(nodes.map((n) => n.id));
  const links = Array.isArray(src.links)
    ? src.links
        .filter((l) => l && nodeIds.has(l.from) && nodeIds.has(l.to) && l.from !== l.to)
        .map((l) => ({
          id: l.id || uid('lnk'),
          from: l.from,
          fromPort: ['top', 'right', 'bottom', 'left', 'auto'].includes(l.fromPort) ? l.fromPort : 'auto',
          to: l.to,
          toPort: ['top', 'right', 'bottom', 'left', 'auto'].includes(l.toPort) ? l.toPort : 'auto',
          style: l.style === 'curved' ? 'curved' : 'orthogonal',
          label: typeof l.label === 'string' ? l.label : '',
          vlan: typeof l.vlan === 'string' ? l.vlan : '',
          bandwidth: typeof l.bandwidth === 'string' ? l.bandwidth : '',
          dashed: Boolean(l.dashed),
          color: typeof l.color === 'string' ? l.color : '',
        }))
    : [];

  return {
    gridSnap: src.gridSnap !== undefined ? Boolean(src.gridSnap) : true,
    showGrid: src.showGrid !== undefined ? Boolean(src.showGrid) : true,
    viewport: {
      x: Number.isFinite(Number(vp.x)) ? Number(vp.x) : 0,
      y: Number.isFinite(Number(vp.y)) ? Number(vp.y) : 0,
      zoom: clamp(Number.isFinite(Number(vp.zoom)) ? Number(vp.zoom) : 1, MIN_ZOOM, MAX_ZOOM),
    },
    groups,
    nodes,
    links,
  };
}

// Port geometry helpers
function getPortNormal(port) {
  switch (port) {
    case 'top':    return { x: 0, y: -1 };
    case 'right':  return { x: 1, y: 0 };
    case 'bottom': return { x: 0, y: 1 };
    case 'left':   return { x: -1, y: 0 };
    default:       return { x: 1, y: 0 };
  }
}

function getPortPoint(node, port) {
  switch (port) {
    case 'top':    return { x: node.x + NODE_W / 2, y: node.y };
    case 'right':  return { x: node.x + NODE_W, y: node.y + NODE_H / 2 };
    case 'bottom': return { x: node.x + NODE_W / 2, y: node.y + NODE_H };
    case 'left':   return { x: node.x, y: node.y + NODE_H / 2 };
    default:       return { x: node.x + NODE_W / 2, y: node.y + NODE_H / 2 };
  }
}

function resolveAutoPorts(fromNode, fromPort, toNode, toPort) {
  const cx1 = fromNode.x + NODE_W / 2;
  const cy1 = fromNode.y + NODE_H / 2;
  const cx2 = toNode.x + NODE_W / 2;
  const cy2 = toNode.y + NODE_H / 2;
  const dx = cx2 - cx1;
  const dy = cy2 - cy1;

  let fp = fromPort;
  let tp = toPort;
  const horizontal = Math.abs(dx) * 0.72 >= Math.abs(dy);

  if (!fp || fp === 'auto') {
    fp = horizontal ? (dx >= 0 ? 'right' : 'left') : (dy >= 0 ? 'bottom' : 'top');
  }
  if (!tp || tp === 'auto') {
    tp = horizontal ? (dx >= 0 ? 'left' : 'right') : (dy >= 0 ? 'top' : 'bottom');
  }
  return { fp, tp };
}

function cleanOrthogonalPoints(rawPts) {
  const pts = [];
  for (const p of rawPts) {
    if (!pts.length || Math.hypot(p.x - pts[pts.length - 1].x, p.y - pts[pts.length - 1].y) > 0.5) {
      pts.push({ x: p.x, y: p.y });
    }
  }
  // Remove collinear intermediate points
  let changed = true;
  while (changed && pts.length > 2) {
    changed = false;
    for (let i = 1; i < pts.length - 1; i++) {
      const a = pts[i - 1];
      const b = pts[i];
      const c = pts[i + 1];
      const sameX = Math.abs(a.x - b.x) < 0.5 && Math.abs(b.x - c.x) < 0.5;
      const sameY = Math.abs(a.y - b.y) < 0.5 && Math.abs(b.y - c.y) < 0.5;
      if (sameX || sameY) {
        pts.splice(i, 1);
        changed = true;
        break;
      }
    }
  }
  return pts;
}

function buildOrthogonalWaypoints(p1, fp, p2, tp) {
  const n1 = getPortNormal(fp);
  const n2 = getPortNormal(tp);
  const pad = 26;
  const s1 = { x: p1.x + n1.x * pad, y: p1.y + n1.y * pad };
  const s2 = { x: p2.x + n2.x * pad, y: p2.y + n2.y * pad };

  const h1 = fp === 'left' || fp === 'right';
  const h2 = tp === 'left' || tp === 'right';

  let pts = [p1];

  if (h1 && h2) {
    // Both horizontal ports
    const facing = (fp === 'right' && tp === 'left' && p2.x - p1.x >= pad * 1.4) ||
                   (fp === 'left' && tp === 'right' && p1.x - p2.x >= pad * 1.4);
    if (facing) {
      const midX = (p1.x + p2.x) / 2;
      pts.push({ x: midX, y: p1.y }, { x: midX, y: p2.y });
    } else if (fp === tp) {
      const outerX = fp === 'right' ? Math.max(s1.x, s2.x) : Math.min(s1.x, s2.x);
      pts.push({ x: outerX, y: p1.y }, { x: outerX, y: p2.y });
    } else {
      const midY = Math.abs(p1.y - p2.y) < NODE_H + 16
        ? Math.min(p1.y, p2.y) - NODE_H * 0.75
        : (p1.y + p2.y) / 2;
      pts.push(s1, { x: s1.x, y: midY }, { x: s2.x, y: midY }, s2);
    }
  } else if (!h1 && !h2) {
    // Both vertical ports
    const facing = (fp === 'bottom' && tp === 'top' && p2.y - p1.y >= pad * 1.4) ||
                   (fp === 'top' && tp === 'bottom' && p1.y - p2.y >= pad * 1.4);
    if (facing) {
      const midY = (p1.y + p2.y) / 2;
      pts.push({ x: p1.x, y: midY }, { x: p2.x, y: midY });
    } else if (fp === tp) {
      const outerY = fp === 'bottom' ? Math.max(s1.y, s2.y) : Math.min(s1.y, s2.y);
      pts.push({ x: p1.x, y: outerY }, { x: p2.x, y: outerY });
    } else {
      const midX = Math.abs(p1.x - p2.x) < NODE_W + 16
        ? Math.max(p1.x, p2.x) + NODE_W * 0.65
        : (p1.x + p2.x) / 2;
      pts.push(s1, { x: midX, y: s1.y }, { x: midX, y: s2.y }, s2);
    }
  } else if (h1 && !h2) {
    // Horizontal start -> vertical end
    const canSimpleL = (p2.x - p1.x) * n1.x >= 18 && (p1.y - p2.y) * n2.y >= 18;
    if (canSimpleL) {
      pts.push({ x: p2.x, y: p1.y });
    } else {
      const midX = (s1.x + s2.x) / 2;
      const canTwoBend = (s2.y - p1.y) * n2.y <= 0;
      if ((s2.x - p1.x) * n1.x >= pad && canTwoBend) {
        pts.push({ x: s2.x, y: p1.y }, s2);
      } else {
        pts.push(s1, { x: s1.x, y: s2.y }, s2);
      }
      void midX;
    }
  } else {
    // Vertical start -> horizontal end
    const canSimpleL = (p2.y - p1.y) * n1.y >= 18 && (p1.x - p2.x) * n2.x >= 18;
    if (canSimpleL) {
      pts.push({ x: p1.x, y: p2.y });
    } else {
      if ((s2.y - p1.y) * n1.y >= pad && (s2.x - p1.x) * n2.x <= 0) {
        pts.push({ x: p1.x, y: s2.y }, s2);
      } else {
        pts.push(s1, { x: s2.x, y: s1.y }, s2);
      }
    }
  }

  pts.push(p2);
  return cleanOrthogonalPoints(pts);
}

function polylineToRoundedPath(pts, radius = CORNER_RADIUS) {
  if (!pts.length) return '';
  if (pts.length === 1) return `M ${pts[0].x} ${pts[0].y}`;
  if (pts.length === 2) return `M ${pts[0].x} ${pts[0].y} L ${pts[1].x} ${pts[1].y}`;

  let d = `M ${pts[0].x.toFixed(1)} ${pts[0].y.toFixed(1)}`;
  for (let i = 1; i < pts.length - 1; i++) {
    const prev = pts[i - 1];
    const curr = pts[i];
    const next = pts[i + 1];
    const v1x = curr.x - prev.x;
    const v1y = curr.y - prev.y;
    const v2x = next.x - curr.x;
    const v2y = next.y - curr.y;
    const len1 = Math.hypot(v1x, v1y);
    const len2 = Math.hypot(v2x, v2y);
    if (len1 < 0.1 || len2 < 0.1) continue;
    const r = Math.min(radius, len1 / 2, len2 / 2);
    const beforeX = curr.x - (v1x / len1) * r;
    const beforeY = curr.y - (v1y / len1) * r;
    const afterX = curr.x + (v2x / len2) * r;
    const afterY = curr.y + (v2y / len2) * r;
    d += ` L ${beforeX.toFixed(1)} ${beforeY.toFixed(1)} Q ${curr.x.toFixed(1)} ${curr.y.toFixed(1)} ${afterX.toFixed(1)} ${afterY.toFixed(1)}`;
  }
  const last = pts[pts.length - 1];
  d += ` L ${last.x.toFixed(1)} ${last.y.toFixed(1)}`;
  return d;
}

function polylineMidpoint(pts) {
  if (!pts.length) return { x: 0, y: 0 };
  if (pts.length === 1) return pts[0];
  let total = 0;
  const segs = [];
  for (let i = 0; i < pts.length - 1; i++) {
    const len = Math.hypot(pts[i + 1].x - pts[i].x, pts[i + 1].y - pts[i].y);
    segs.push({ a: pts[i], b: pts[i + 1], len });
    total += len;
  }
  if (total < 0.01) return pts[0];
  let half = total / 2;
  for (const s of segs) {
    if (half <= s.len || s === segs[segs.length - 1]) {
      const t = s.len > 0 ? clamp(half / s.len, 0, 1) : 0;
      return {
        x: s.a.x + (s.b.x - s.a.x) * t,
        y: s.a.y + (s.b.y - s.a.y) * t,
      };
    }
    half -= s.len;
  }
  return pts[Math.floor(pts.length / 2)];
}

function computeLinkGeometry(p1, fp, p2, tp, style) {
  if (style === 'curved') {
    const n1 = getPortNormal(fp);
    const n2 = getPortNormal(tp);
    const dist = Math.hypot(p2.x - p1.x, p2.y - p1.y);
    const ctrl = clamp(dist * 0.42, 42, 160);
    const c1 = { x: p1.x + n1.x * ctrl, y: p1.y + n1.y * ctrl };
    const c2 = { x: p2.x + n2.x * ctrl, y: p2.y + n2.y * ctrl };
    const d = `M ${p1.x.toFixed(1)} ${p1.y.toFixed(1)} C ${c1.x.toFixed(1)} ${c1.y.toFixed(1)} ${c2.x.toFixed(1)} ${c2.y.toFixed(1)} ${p2.x.toFixed(1)} ${p2.y.toFixed(1)}`;
    // Cubic Bezier midpoint at t = 0.5
    const mid = {
      x: 0.125 * p1.x + 0.375 * c1.x + 0.375 * c2.x + 0.125 * p2.x,
      y: 0.125 * p1.y + 0.375 * c1.y + 0.375 * c2.y + 0.125 * p2.y,
    };
    return { d, mid, p1, p2 };
  }
  const pts = buildOrthogonalWaypoints(p1, fp, p2, tp);
  const d = polylineToRoundedPath(pts, CORNER_RADIUS);
  const mid = polylineMidpoint(pts);
  return { d, mid, p1, p2 };
}

function extractSvgInner(svgMarkup) {
  const str = String(svgMarkup || '');
  const vbMatch = str.match(/viewBox\s*=\s*["']([^"']+)["']/i);
  const viewBox = vbMatch ? vbMatch[1] : '0 0 24 24';
  const openEnd = str.indexOf('>');
  const closeStart = str.lastIndexOf('</svg>');
  const inner = openEnd >= 0 && closeStart > openEnd ? str.slice(openEnd + 1, closeStart) : '';
  return { viewBox, inner };
}

// Main Editor Factory
export function createEditor(container, note, ctx = {}) {
