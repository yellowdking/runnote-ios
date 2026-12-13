.rn-sketch-confirm-cancel {
  background: var(--bg-inset, #F0EFE9);
  color: var(--text-secondary, #5B6862);
}
.rn-sketch-root[data-theme="dark"] .rn-sketch-confirm-cancel {
  background: var(--bg-inset, #181F1C);
  color: var(--text-secondary, #9FB0A7);
}
.rn-sketch-confirm-ok {
  background: var(--danger, #C75D57);
  color: #FCFBF8;
}
.rn-sketch-confirm-ok:hover {
  filter: brightness(1.06);
}
`;
  document.head.appendChild(style);
}

function uid(prefix = 'sk') {
  return `${prefix}_${Date.now().toString(36)}_${Math.random().toString(36).slice(2, 7)}`;
}

function clamp(v, lo, hi) {
  return Math.max(lo, Math.min(hi, v));
}

function round1(n) {
  return Math.round(n * 10) / 10;
}

function round2(n) {
  return Math.round(n * 100) / 100;
}

function deepClone(obj) {
  return JSON.parse(JSON.stringify(obj));
}

function resolveColor(color, theme) {
  const isDark = theme === 'dark';
  if (!color || color === 'ink') {
    return isDark ? '#E6F4F5' : '#162A2E';
  }
  const lower = String(color).toLowerCase();
  if ((lower === '#2b3530' || lower === '#162a2e') && isDark) return '#E6F4F5';
  if ((lower === '#e7efea' || lower === '#e6f4f5') && !isDark) return '#162A2E';
  if (lower === '#4b8b78') return isDark ? '#5CC6C4' : '#2E8B8A';
  const entry = MORANDI_PALETTE.find((c) => c.id.toLowerCase() === lower);
  if (entry) return isDark ? entry.dark : entry.light;
  return color;
}

function getThemeColors(theme) {
  if (theme === 'dark') {
    return {
      paper: '#212A26',
      border: 'rgba(220,236,228,0.12)',
      dot: 'rgba(220,236,228,0.14)',
      gridMinor: 'rgba(220,236,228,0.05)',
      gridMajor: 'rgba(220,236,228,0.10)',
      accent: '#5CC6C4',
      accentFill: 'rgba(92,198,196,0.14)',
      textMuted: '#74867D',
    };
  }
  return {
    paper: '#E8EFEF',
    border: 'rgba(22,54,58,0.13)',
    dot: 'rgba(24,72,78,0.15)',
    gridMinor: 'rgba(24,72,78,0.055)',
    gridMajor: 'rgba(24,72,78,0.105)',
    accent: '#2E8B8A',
    accentFill: 'rgba(46,139,138,0.12)',
    textMuted: '#688287',
  };
}

function normalizePoints(rawPoints) {
  if (!Array.isArray(rawPoints)) return [];
  const pts = [];
  for (const pt of rawPoints) {
    if (Array.isArray(pt) && pt.length >= 2) {
      const x = Number(pt[0]);
      const y = Number(pt[1]);
      const p = pt.length >= 3 ? Number(pt[2]) : 1;
      if (Number.isFinite(x) && Number.isFinite(y)) {
        pts.push([round1(x), round1(y), Number.isFinite(p) ? round2(clamp(p, 0.35, 1.5)) : 1]);
      }
    } else if (pt && typeof pt === 'object') {
      const x = Number(pt.x);
      const y = Number(pt.y);
      const p = pt.p != null ? Number(pt.p) : (pt.pressure != null ? Number(pt.pressure) : 1);
      if (Number.isFinite(x) && Number.isFinite(y)) {
        pts.push([round1(x), round1(y), Number.isFinite(p) ? round2(clamp(p, 0.35, 1.5)) : 1]);
      }
    }
  }
  return pts;
}

function normalizeShape(raw) {
  if (!raw || typeof raw !== 'object') return null;
  let kind = String(raw.kind || raw.type || 'rect').toLowerCase();
  if (kind === 'roundrect' || kind === 'roundedrect' || kind === 'rectangle') kind = 'rect';
  if (kind === 'circle' || kind === 'oval') kind = 'ellipse';
  if (!['rect', 'ellipse', 'line', 'arrow', 'text'].includes(kind)) kind = 'rect';

  const rawW = raw.width != null ? raw.width : raw.strokeWidth;
  const base = {
    id: raw.id || uid('sh'),
    kind,
    color: raw.color || 'ink',
    width: Number.isFinite(Number(rawW)) ? Number(rawW) : 3,
  };

  if (kind === 'line' || kind === 'arrow') {
    const x1 = Number.isFinite(Number(raw.x1)) ? Number(raw.x1) : Number(raw.x || 0);
    const y1 = Number.isFinite(Number(raw.y1)) ? Number(raw.y1) : Number(raw.y || 0);
    const x2 = Number.isFinite(Number(raw.x2)) ? Number(raw.x2) : x1 + Number(raw.w || 100);
    const y2 = Number.isFinite(Number(raw.y2)) ? Number(raw.y2) : y1 + Number(raw.h || 0);
    return { ...base, x1: round1(x1), y1: round1(y1), x2: round1(x2), y2: round1(y2) };
  }

  const x = Number.isFinite(Number(raw.x)) ? Number(raw.x) : 0;
  const y = Number.isFinite(Number(raw.y)) ? Number(raw.y) : 0;
  const w = Number.isFinite(Number(raw.w)) ? Number(raw.w) : (kind === 'text' ? 160 : 120);
  const h = Number.isFinite(Number(raw.h)) ? Number(raw.h) : (kind === 'text' ? 32 : 80);

  if (kind === 'text') {
    return {
      ...base,
      x: round1(x),
      y: round1(y),
      w: round1(Math.max(40, w)),
      h: round1(Math.max(24, h)),
      text: String(raw.text ?? ''),
      fontSize: Number.isFinite(Number(raw.fontSize)) ? Number(raw.fontSize) : 16,
    };
  }

  return {
    ...base,
    x: round1(x),
    y: round1(y),
    w: round1(w),
    h: round1(h),
    radius: Number.isFinite(Number(raw.radius)) ? Number(raw.radius) : 14,
    fill: raw.fill || null,
  };
}

function normalizeContent(raw) {
  const src = raw && typeof raw === 'object' ? raw : {};
  const rawBg = String(src.background || '').toLowerCase();
  const background = rawBg === 'plain' ? 'blank' : (['dot', 'grid', 'blank'].includes(rawBg) ? rawBg : 'dot');
  const vp = src.viewport && typeof src.viewport === 'object' ? src.viewport : {};
  const viewport = {
    x: Number.isFinite(Number(vp.x)) ? Number(vp.x) : 0,
    y: Number.isFinite(Number(vp.y)) ? Number(vp.y) : 0,
    zoom: Number.isFinite(Number(vp.zoom)) ? clamp(Number(vp.zoom), MIN_ZOOM, MAX_ZOOM) : 1,
  };

  const strokes = Array.isArray(src.strokes)
    ? src.strokes
        .map((s) => {
          if (!s || typeof s !== 'object') return null;
          const points = normalizePoints(s.points);
          if (points.length === 0) return null;
          const tool = s.tool === 'highlighter' ? 'highlighter' : 'pen';
          return {
            id: s.id || uid('st'),
            tool,
            color: s.color || 'ink',
            width: Number.isFinite(Number(s.width)) ? Number(s.width) : 4,
            opacity: Number.isFinite(Number(s.opacity))
              ? clamp(Number(s.opacity), 0.1, 1)
              : tool === 'highlighter'
              ? 0.34
              : 1,
            points,
          };
        })
        .filter(Boolean)
    : [];

  const shapes = Array.isArray(src.shapes)
    ? src.shapes.map(normalizeShape).filter(Boolean)
    : [];

  return { background, viewport, strokes, shapes };
}

/* ---------- Geometry & Variable-Width Ribbon Engine ---------- */

function dist2(ax, ay, bx, by) {
  const dx = bx - ax;
  const dy = by - ay;
  return dx * dx + dy * dy;
}

function distToSegment(px, py, ax, ay, bx, by) {
  const dx = bx - ax;
  const dy = by - ay;
  const lenSq = dx * dx + dy * dy;
  if (lenSq < 1e-6) return Math.hypot(px - ax, py - ay);
  const t = clamp(((px - ax) * dx + (py - ay) * dy) / lenSq, 0, 1);
  return Math.hypot(px - (ax + t * dx), py - (ay + t * dy));
}

function segmentsIntersect(a1x, a1y, a2x, a2y, b1x, b1y, b2x, b2y) {
  const ccw = (px, py, qx, qy, rx, ry) => (ry - py) * (qx - px) > (qy - py) * (rx - px);
  return (
    ccw(a1x, a1y, b1x, b1y, b2x, b2y) !== ccw(a2x, a2y, b1x, b1y, b2x, b2y) &&
    ccw(a1x, a1y, a2x, a2y, b1x, b1y) !== ccw(a1x, a1y, a2x, a2y, b2x, b2y)
  );
}

function segmentToSegmentDist(a1x, a1y, a2x, a2y, b1x, b1y, b2x, b2y) {
  if (segmentsIntersect(a1x, a1y, a2x, a2y, b1x, b1y, b2x, b2y)) return 0;
  return Math.min(
    distToSegment(a1x, a1y, b1x, b1y, b2x, b2y),
    distToSegment(a2x, a2y, b1x, b1y, b2x, b2y),
    distToSegment(b1x, b1y, a1x, a1y, a2x, a2y),
    distToSegment(b2x, b2y, a1x, a1y, a2x, a2y)
  );
}

/**
 * Sample smoothed points along a freehand stroke using quadratic midpoint interpolation
 * and return an outline polygon (left side forward, right side backward) for natural tapered pen rendering.
 */
function buildTaperedStrokeOutline(points, baseWidth) {
  const n = points.length;
  if (n === 0) return null;
  if (n === 1) {
    return { dot: true, x: points[0][0], y: points[0][1], r: Math.max(1.2, (baseWidth * (points[0][2] || 1)) / 2) };
  }

  // Build smoothed spine samples: [x, y, radius]
  const spine = [];
  const pushSample = (x, y, p) => {
    if (spine.length > 0) {
      const prev = spine[spine.length - 1];
      if (dist2(prev[0], prev[1], x, y) < 0.36) return;
    }
    spine.push([x, y, Math.max(0.6, (baseWidth * p) / 2)]);
  };

  pushSample(points[0][0], points[0][1], points[0][2] || 1);
  if (n === 2) {
    const steps = Math.max(2, Math.min(12, Math.ceil(Math.hypot(points[1][0] - points[0][0], points[1][1] - points[0][1]) / 4)));
    for (let i = 1; i <= steps; i++) {
      const t = i / steps;
      const x = points[0][0] + (points[1][0] - points[0][0]) * t;
      const y = points[0][1] + (points[1][1] - points[0][1]) * t;
      const p = (points[0][2] || 1) + ((points[1][2] || 1) - (points[0][2] || 1)) * t;
      pushSample(x, y, p);
    }
  } else {
    let prevMidX = points[0][0];
    let prevMidY = points[0][1];
    let prevMidP = points[0][2] || 1;
    for (let i = 1; i < n - 1; i++) {
      const cx = points[i][0];
      const cy = points[i][1];
      const cp = points[i][2] || 1;
      const midX = (cx + points[i + 1][0]) * 0.5;
      const midY = (cy + points[i + 1][1]) * 0.5;
      const midP = (cp + (points[i + 1][2] || 1)) * 0.5;
      const segLen = Math.hypot(cx - prevMidX, cy - prevMidY) + Math.hypot(midX - cx, midY - cy);
      const steps = Math.max(2, Math.min(8, Math.ceil(segLen / 5)));
      for (let s = 1; s <= steps; s++) {
        const t = s / steps;
        const u = 1 - t;
        const x = u * u * prevMidX + 2 * u * t * cx + t * t * midX;
        const y = u * u * prevMidY + 2 * u * t * cy + t * t * midY;
        const p = u * u * prevMidP + 2 * u * t * cp + t * t * midP;
        pushSample(x, y, p);
      }
      prevMidX = midX;
      prevMidY = midY;
      prevMidP = midP;
    }
    const last = points[n - 1];
    pushSample(last[0], last[1], last[2] || 1);
  }

  if (spine.length < 2) {
    return { dot: true, x: points[0][0], y: points[0][1], r: Math.max(1.2, (baseWidth * (points[0][2] || 1)) / 2) };
  }

  // Subtle organic taper on stroke tail if stroke is long enough
  const m = spine.length;
  const left = [];
  const right = [];

  for (let i = 0; i < m; i++) {
    const prev = spine[Math.max(0, i - 1)];
    const next = spine[Math.min(m - 1, i + 1)];
    let tx = next[0] - prev[0];
    let ty = next[1] - prev[1];
    const len = Math.hypot(tx, ty) || 1;
    tx /= len;
    ty /= len;
    const nx = -ty;
    const ny = tx;

    let r = spine[i][2];
    if (m >= 6) {
      if (i === 0) r *= 0.78;
      else if (i === 1) r *= 0.9;
      if (i === m - 1) r *= 0.65;
      else if (i === m - 2) r *= 0.84;
    }

    left.push([spine[i][0] + nx * r, spine[i][1] + ny * r]);
    right.push([spine[i][0] - nx * r, spine[i][1] - ny * r]);
  }

  // Build rounded start and end semicircle cap points
  const startCap = [];
  const s0 = spine[0];
  const s1 = spine[1];
  const sAngle = Math.atan2(s0[1] - s1[1], s0[0] - s1[0]);
  const sR = Math.hypot(left[0][0] - s0[0], left[0][1] - s0[1]);
  for (let k = 1; k <= 4; k++) {
    const a = sAngle - Math.PI / 2 + (Math.PI * k) / 5;
    startCap.push([s0[0] + Math.cos(a) * sR, s0[1] + Math.sin(a) * sR]);
  }

  const endCap = [];
  const e0 = spine[m - 1];
  const e1 = spine[m - 2];
  const eAngle = Math.atan2(e0[1] - e1[1], e0[0] - e1[0]);
  const eR = Math.hypot(left[m - 1][0] - e0[0], left[m - 1][1] - e0[1]);
  for (let k = 1; k <= 4; k++) {
    const a = eAngle - Math.PI / 2 + (Math.PI * k) / 5;
    endCap.push([e0[0] + Math.cos(a) * eR, e0[1] + Math.sin(a) * eR]);
  }

  const poly = [...left, ...endCap, ...right.reverse(), ...startCap];
  return { dot: false, poly };
}

function getStrokeBBox(stroke) {
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  const pad = stroke.tool === 'highlighter' ? Math.max(8, stroke.width || 16) * 0.55 : stroke.width * 0.8 + 2;
  for (const pt of stroke.points) {
    if (pt[0] < minX) minX = pt[0];
    if (pt[1] < minY) minY = pt[1];
    if (pt[0] > maxX) maxX = pt[0];
    if (pt[1] > maxY) maxY = pt[1];
  }
  if (!Number.isFinite(minX)) return null;
  return { x: minX - pad, y: minY - pad, w: maxX - minX + pad * 2, h: maxY - minY + pad * 2 };
}

function getShapeBBox(shape) {
  if (shape.kind === 'line' || shape.kind === 'arrow') {
    const pad = Math.max(8, shape.width * 2.2);
    const minX = Math.min(shape.x1, shape.x2) - pad;
    const minY = Math.min(shape.y1, shape.y2) - pad;
    const maxX = Math.max(shape.x1, shape.x2) + pad;
    const maxY = Math.max(shape.y1, shape.y2) + pad;
    return { x: minX, y: minY, w: maxX - minX, h: maxY - minY };
  }
  const x = Math.min(shape.x, shape.x + shape.w);
  const y = Math.min(shape.y, shape.y + shape.h);
  const w = Math.abs(shape.w);
  const h = Math.abs(shape.h);
  const pad = shape.kind === 'text' ? 4 : shape.width * 0.6 + 2;
  return { x: x - pad, y: y - pad, w: w + pad * 2, h: h + pad * 2 };
}

function bboxIntersects(a, b) {
  return !(a.x + a.w < b.x || b.x + b.w < a.x || a.y + a.h < b.y || b.y + b.h < a.y);
}

function pointInBBox(px, py, b, pad = 0) {
  return px >= b.x - pad && px <= b.x + b.w + pad && py >= b.y - pad && py <= b.y + b.h + pad;
}

function hitTestStrokeSegment(stroke, ax, ay, bx, by, tol) {
  const pts = stroke.points;
  if (!pts.length) return false;
  const effTol = tol + (stroke.tool === 'highlighter' ? Math.max(8, stroke.width || 16) * 0.5 : stroke.width * 0.65);
  const box = getStrokeBBox(stroke);
  const segBox = {
    x: Math.min(ax, bx) - effTol,
    y: Math.min(ay, by) - effTol,
    w: Math.abs(bx - ax) + effTol * 2,
    h: Math.abs(by - ay) + effTol * 2,
  };
  if (box && !bboxIntersects(box, segBox)) return false;

  if (pts.length === 1) {
    return distToSegment(pts[0][0], pts[0][1], ax, ay, bx, by) <= effTol;
  }
  for (let i = 0; i < pts.length - 1; i++) {
    const d = segmentToSegmentDist(ax, ay, bx, by, pts[i][0], pts[i][1], pts[i + 1][0], pts[i + 1][1]);
    if (d <= effTol) return true;
  }
  return false;
}

function hitTestShapeSegment(shape, ax, ay, bx, by, tol, includeInterior = false) {
  const effTol = tol + (shape.width || 3) * 0.65;
  if (shape.kind === 'line' || shape.kind === 'arrow') {
    return segmentToSegmentDist(ax, ay, bx, by, shape.x1, shape.y1, shape.x2, shape.y2) <= effTol;
  }
  const rx = Math.min(shape.x, shape.x + shape.w);
  const ry = Math.min(shape.y, shape.y + shape.h);
  const rw = Math.abs(shape.w);
  const rh = Math.abs(shape.h);
  if (shape.kind === 'text') {
    const b = { x: rx, y: ry, w: rw, h: rh };
    return (
      pointInBBox(ax, ay, b, tol) ||
      pointInBBox(bx, by, b, tol) ||
      bboxIntersects(b, { x: Math.min(ax, bx), y: Math.min(ay, by), w: Math.abs(bx - ax), h: Math.abs(by - ay) })
    );
  }
  if (shape.kind === 'ellipse') {
    const cx = rx + rw / 2;
    const cy = ry + rh / 2;
    const radX = Math.max(1, rw / 2);
    const radY = Math.max(1, rh / 2);
    const hitPad = includeInterior ? tol : 0;
    for (let s = 0; s <= 4; s++) {
      const t = s / 4;
      const px = ax + (bx - ax) * t;
      const py = ay + (by - ay) * t;
      const norm = Math.hypot((px - cx) / radX, (py - cy) / radY);
      const radialDist = Math.abs(norm - 1) * Math.min(radX, radY);
      if (radialDist <= effTol + 4) return true;
      if ((includeInterior || shape.fill) && Math.hypot((px - cx) / (radX + hitPad), (py - cy) / (radY + hitPad)) <= 1) {
        return true;
      }
    }
    return false;
  }
  // Rounded rectangle: hit perimeter edges (or interior if filled / includeInterior)
  const edges = [
    [rx, ry, rx + rw, ry],
    [rx + rw, ry, rx + rw, ry + rh],
    [rx + rw, ry + rh, rx, ry + rh],
    [rx, ry + rh, rx, ry],
  ];
  for (const [e1x, e1y, e2x, e2y] of edges) {
    if (segmentToSegmentDist(ax, ay, bx, by, e1x, e1y, e2x, e2y) <= effTol + 2) return true;
  }
  const rectBox = { x: rx, y: ry, w: rw, h: rh };
  const hitPad = includeInterior ? tol : 0;
  if ((includeInterior || shape.fill) && (pointInBBox(ax, ay, rectBox, hitPad) || pointInBBox(bx, by, rectBox, hitPad))) {
    return true;
  }
  return false;
}

/* ---------- Canvas2D Drawing Primitives (Shared by Live & Export) ---------- */

function drawRoundedRectPath(ctx2d, x, y, w, h, r) {
  const rad = Math.max(0, Math.min(r, Math.abs(w) / 2, Math.abs(h) / 2));
  ctx2d.beginPath();
  ctx2d.moveTo(x + rad, y);
  ctx2d.lineTo(x + w - rad, y);
  ctx2d.quadraticCurveTo(x + w, y, x + w, y + rad);
  ctx2d.lineTo(x + w, y + h - rad);
  ctx2d.quadraticCurveTo(x + w, y + h, x + w - rad, y + h);
  ctx2d.lineTo(x + rad, y + h);
  ctx2d.quadraticCurveTo(x, y + h, x, y + h - rad);
  ctx2d.lineTo(x, y + rad);
  ctx2d.quadraticCurveTo(x, y, x + rad, y);
  ctx2d.closePath();
}

function drawStroke(ctx2d, stroke, theme, ghostAlpha = 1) {
  const pts = stroke.points;
  if (!pts || pts.length === 0) return;
  const color = resolveColor(stroke.color, theme);

  ctx2d.save();
  if (stroke.tool === 'highlighter') {
    const hlAlpha = theme === 'dark' ? 0.38 : 0.32;
    ctx2d.globalAlpha = (stroke.opacity ?? hlAlpha) * ghostAlpha;
    ctx2d.strokeStyle = color;
    ctx2d.lineWidth = Math.max(8, stroke.width || 16);
    ctx2d.lineCap = 'round';
    ctx2d.lineJoin = 'round';
    ctx2d.beginPath();
    ctx2d.moveTo(pts[0][0], pts[0][1]);
    if (pts.length === 1) {
      ctx2d.lineTo(pts[0][0] + 0.1, pts[0][1] + 0.1);
    } else if (pts.length === 2) {
      ctx2d.lineTo(pts[1][0], pts[1][1]);
    } else {
      for (let i = 1; i < pts.length - 1; i++) {
        const mx = (pts[i][0] + pts[i + 1][0]) * 0.5;
        const my = (pts[i][1] + pts[i + 1][1]) * 0.5;
        ctx2d.quadraticCurveTo(pts[i][0], pts[i][1], mx, my);
      }
      const last = pts[pts.length - 1];
      ctx2d.lineTo(last[0], last[1]);
    }
    ctx2d.stroke();
    ctx2d.restore();
    return;
  }

  // Velocity-sensitive tapered pen
  ctx2d.globalAlpha = (stroke.opacity ?? 1) * ghostAlpha;
  ctx2d.fillStyle = color;
  const outline = buildTaperedStrokeOutline(pts, stroke.width);
  if (!outline) {
    ctx2d.restore();
    return;
  }
  if (outline.dot) {
    ctx2d.beginPath();
    ctx2d.arc(outline.x, outline.y, outline.r, 0, Math.PI * 2);
    ctx2d.fill();
  } else {
    const poly = outline.poly;
    ctx2d.beginPath();
    ctx2d.moveTo(poly[0][0], poly[0][1]);
    for (let i = 1; i < poly.length; i++) {
      ctx2d.lineTo(poly[i][0], poly[i][1]);
    }
    ctx2d.closePath();
    ctx2d.fill();
  }
  ctx2d.restore();
}

function wrapTextLines(ctx2d, text, maxWidth) {
  const paragraphs = String(text || '').split('\n');
  const lines = [];
  for (const para of paragraphs) {
    if (!para) {
      lines.push('');
      continue;
    }
    if (!maxWidth || maxWidth <= 20) {
      lines.push(para);
      continue;
    }
    let current = '';
    for (const ch of para) {
      const test = current + ch;
      if (ctx2d.measureText(test).width > maxWidth && current.length > 0) {
        lines.push(current);
        current = ch;
      } else {
        current = test;
      }
    }
    lines.push(current);
  }
  return lines;
}

function hasExplicitAlpha(colorStr) {
  return /^(rgba|hsla)\s*\(/i.test(String(colorStr || '').trim());
}

function drawShape(ctx2d, shape, theme, ghostAlpha = 1) {
