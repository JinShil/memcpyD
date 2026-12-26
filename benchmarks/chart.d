/// Offline interactive view. plot.d supplies a title and numeric ranges.
module benchmarks.chart;

enum page = q"HTML
<style>
:root {
  font: 15px/1.45 Lato, system-ui, sans-serif;
  color: #142e45;
  background: #f3f6fa;
  --muted: #51657a;
  --border: #dbe3ec;
  --blue: #075fa4;
}
* { box-sizing: border-box }
body, h1, h2, p { margin: 0 }
main { width: min(1560px, 94%); margin: clamp(20px,5vh,68px) auto 24px }
button, select { color: inherit; font: inherit; cursor: pointer; background: white; border: 0 }
button { font-weight: 700; padding: 0 }
button:disabled { color: #8999a9; cursor: default }
button:not(:disabled):hover, select:hover { color: var(--blue) }
:focus-visible { outline: 3px solid #509aea; outline-offset: 3px }
button svg, .meta svg { width: 18px; height: 18px; stroke: currentColor; stroke-width: 1.8;
  stroke-linejoin: round; stroke-linecap: round; fill: none }
.limits, .ranges, .actions, .meta, .unit, .key { display: flex; align-items: center }
.toolbar { display: grid; grid-template-columns: 1fr auto auto; align-items: center; gap: 14px }
.limits, .ranges { gap: 8px; font-size: 13px; color: var(--muted) }
.limits select { width: 148px }
.toolbar select { color: #142e45; font-variant-numeric: tabular-nums }
#reset { display: flex; align-items: center; gap: 5px; white-space: nowrap; padding: 6px 0 }
#reset:enabled { color: var(--blue) }
#reset:enabled:hover { text-decoration: underline }
header { margin-bottom: 24px }
.meta { color: var(--muted); font-weight: 600; gap: 8px; margin-bottom: 7px }
.meta svg { color: var(--blue); flex-shrink: 0 }
h1 { font-size: clamp(25px, 2.6vw, 38px); line-height: 1.16; letter-spacing: -.03em }
h2 { font-size: 16px }
.panel { display: grid; grid-template-columns: minmax(0,1fr) 355px; background: white;
  border-radius: 16px; border: 1px solid var(--border); box-shadow: 0 4px 14px #173a5f06 }
.chart { padding: 24px 26px 20px; min-width: 0; display: flex; flex-direction: column; container-type: inline-size }
.unit { gap: 6px; white-space: nowrap }
.unit span, th, #bytes { color: var(--muted); font-size: 13px; font-weight: 500 }
select { padding: 7px 10px; font-size: 14px; border: 1px solid var(--border); border-radius: 7px }
#plot { width: 100%; height: clamp(364px, 52vh, 680px); min-height: 350px; flex: 1 0 auto;
  display: block; cursor: crosshair; touch-action: pan-y; user-select: none }
#plot:focus:not(:focus-visible) { outline: none }
#plot text { font-size: 13px; fill: var(--muted) }
#plot .badge { font-weight: bold; fill: white }
#plot .grid { stroke: #e0e7ef; stroke-width: 1 }
#plot .base { stroke: #96a9bb }
#plot .edge { stroke-width: 1.5; stroke-linejoin: round; fill: none }
#plot .fill { fill-opacity: .18 }
#plot .faint { opacity: .12 }
#plot .emphasis .edge { stroke-width: 2.25 }
#plot .emphasis .fill { fill-opacity: .3 }
#plot .dot { stroke-width: 1.5; stroke: white }
#plot .selection { fill: #267dd8; fill-opacity: .14; stroke: var(--blue); pointer-events: none }
.axis { text-align: center; font-size: 14px; margin-top: 8px; font-weight: bold }
.axis span { color: var(--muted); font-weight: 400 }
aside { border-left: 1px solid var(--border); padding: 26px 22px 18px; min-width: 0 }
.size { display: flex; margin: 12px 0 5px; gap: 7px }
.size button { width: 36px; display: grid; place-items: center; border-radius: 7px; border: 1px solid var(--border) }
.size button:enabled:hover, select:hover { background: #f4f8fd; border-color: #aec6db }
.size select { flex: 1; min-width: 0; text-align: center; font-weight: 700; font-size: 15px; padding: 8px }
#bytes { text-align: center; font-variant-numeric: tabular-nums }
table { border-collapse: collapse; width: 100%; margin: 22px 0 10px; font-size: 14px }
caption { caption-side: bottom; padding-top: 10px; font-size: 13px; text-align: left; color: var(--muted) }
th, td { padding: 0; height: 50px; text-align: right; border-bottom: 1px solid #e7edf3; font-variant-numeric: tabular-nums }
th { height: 32px; font-weight: 600 }
tr > :first-child { text-align: left }
td:not(:first-child) { font-weight: 600; min-width: 56px; font-size: 14px }
.with-pairs td { height: 60px }
.pair { display: block; white-space: pre; color: var(--muted); font-size: 12px; line-height: 1.3; font-weight: 500 }
td label { display: flex; align-items: center; gap: 9px; font-weight: 700; cursor: pointer; height: 100% }
input { margin: 0; width: 17px; height: 17px; cursor: pointer; accent-color: var(--color); flex-shrink: 0 }
tr.off { color: #758598 }
tr:not(.off):hover label { color: var(--color) }
.actions { padding-top: 6px; justify-content: flex-start; gap: 22px }
.actions button { color: var(--blue); font-size: 13px; padding: 4px 0 }
.actions button:disabled { color: #8999a9 }
.actions button:enabled:hover { text-decoration: underline }
footer { display: flex; justify-content: space-between; align-items: center; flex-wrap: wrap; gap: 10px;
  padding: 16px 4px; color: var(--muted); font-size: 14px }
.key { gap: 8px }
.key::before { content: ""; width: 22px; height: 8px; border-block: 2px solid #3673a5;
  background: #bdd8ed; flex-shrink: 0; transform: skewY(-12deg) }
kbd { font: inherit; line-height: 1; color: #294561; font-weight: 700 }
[hidden] { display: none !important }
@container (max-width: 790px) {
  .toolbar { grid-template-columns: 1fr auto; gap: 8px }
  .limits { grid-row: 2; grid-column: 1 / -1 }
  .limits select { flex: 1; min-width: 0 }
}
@container (max-width: 370px) {
  #reset span { display: none }
  #reset { padding: 6px }
  .limits, .ranges { gap: 4px }
}
@container (max-width: 330px) {
  .unit { font-size: 14px; gap: 4px }
  .limits { display: grid; grid-template-columns: repeat(2, minmax(0, 1fr)); column-gap: 8px }
  .limits label { grid-row: 1 }
  .limits select { width: 100% }
}
@media (max-width: 1000px) {
  main { width: 96% }
  .panel { grid-template-columns: minmax(0,1fr) 320px }
  .chart, aside { padding: 18px 14px }
  header { margin: 0 6px 16px }
}
@media (max-width: 830px) {
  main { max-width: 730px; width: calc(100% - 24px) }
  .panel { display: block }
  #plot { height: clamp(260px, 45vh, 430px); min-height: 0 }
  aside { border-left: 0; border-top: 1px solid var(--border) }
  table { margin: 12px 0 6px }
  th, td { height: 42px }
  th { height: 26px }
  .with-pairs td { height: 54px }
  .size { max-width: 340px; margin: 0 }
  .inspect { display: flex; align-items: center; justify-content: space-between; gap: 8px; flex-wrap: wrap }
  #bytes { text-align: left; margin-top: 4px }
  .meta { font-size: 13px }
  #plot text { font-size: 12px }
}
@media (max-width: 540px) {
  .chart, aside { padding: 14px 12px }
  .inspect { display: block }
  .inspect h2, .desktop { display: none }
  .size { max-width: none }
  #bytes { text-align: center }
  .toolbar { gap: 4px }
  .toolbar select { font-size: 13px; padding: 6px 4px }
  td label { font-size: 13px; gap: 6px }
  input { width: 16px; height: 16px }
  td:not(:first-child) { min-width: 48px; font-size: 13px }
}
</style>
</head>
<body>
<main>
  <header>
    <p class="meta" id="meta">
      <svg viewBox="0 0 24 24" aria-hidden="true"><rect x="5" y="5" width="14" height="14" rx="2"/><rect x="9" y="9" width="6" height="6"/><path d="M9 2v3m6-3v3M9 19v3m6-3v3M2 9h3m-3 6h3M19 9h3m-3 6h3"/></svg>
      <span></span>
    </p>
    <h1></h1>
  </header>
  <div class="panel">
    <section class="chart" aria-label="Throughput by copy size">
      <div class="toolbar">
        <h2 class="unit">Throughput <span>(GB/s)</span></h2>
        <div class="limits">
          <label for="from">From</label><select id="from"></select>
          <label for="to">To</label><select id="to"></select>
        </div>
        <div class="ranges">
          <select id="window" aria-label="Copy size range">
            <option>All sizes</option>
            <option>Up to 1 KiB</option>
            <option>1 KiB – 1 MiB</option>
            <option>1 MiB and up</option>
            <option>14 – 20 MiB</option>
            <option>20 – 32 MiB</option>
            <option hidden disabled>Custom range</option>
          </select>
          <button id="reset" aria-label="Reset zoom" title="Reset zoom (Esc)" disabled>
            <svg viewBox="0 0 24 24" aria-hidden="true"><path d="M3 11a9 9 0 1 1 2.6 7M3 4v7h7"/></svg>
            <span>Reset zoom</span>
          </button>
        </div>
      </div>
      <svg id="plot" role="slider" tabindex="0" aria-label="Inspect copy size" aria-valuemin="0"
           aria-describedby="help" xmlns="http://www.w3.org/2000/svg"></svg>
      <p class="axis">Copy size <span>(log scale)</span></p>
    </section>
    <aside aria-label="Series and observed bounds">
      <div class="inspect">
        <h2>Copy size</h2>
        <div class="size">
          <button id="prev" aria-label="Previous size"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 6-6 6 6 6"/></svg></button>
          <select id="size" aria-label="Selected copy size"></select>
          <button id="next" aria-label="Next size"><svg viewBox="0 0 24 24" aria-hidden="true"><path d="m9 6 6 6-6 6"/></svg></button>
        </div>
      </div>
      <p id="bytes"></p>
      <table aria-label="Throughput bounds in GB/s">
        <caption hidden>Offsets in bytes <strong>(destination, source)</strong></caption>
        <thead><tr><th>Series</th><th>Lowest</th><th>Highest</th></tr></thead>
        <tbody></tbody>
      </table>
      <div class="actions"><button id="all">Show all</button><button id="none">Hide all</button></div>
    </aside>
  </div>
  <footer>
    <p class="key" id="scope"></p>
    <p id="help"><strong>Drag to zoom.</strong> <span class="desktop">Click to select. </span>Use <kbd>←</kbd> <kbd>→</kbd> to step through sizes and <kbd>Esc</kbd> to reset.</p>
  </footer>
  <noscript>Enable JavaScript to inspect the measurements and switch series.</noscript>
</main>
<script>
"use strict";
const el = id => document.getElementById(id);
const {series, source, stream} = JSON.parse(el("data").textContent);
const plot = el("plot"), size = el("size");
const KiB = 1024, MiB = KiB * KiB, GiB = MiB * KiB;
const special = 32 * MiB - 256;
const heading = document.title.split("·").map(s => s.trim());
document.querySelector("h1").textContent = heading.shift();
el("meta").hidden = !heading.length;
el("meta").querySelector("span").textContent = heading.join("   ·   ");
el("scope").textContent = {
  "16 offset pairs": "Each band spans the lowest and highest rates across 16 source and destination offset pairs.",
  "One rate per size": "One measurement per size. The lower and upper bounds coincide.",
  "Measurements": "Shading spans the lowest and highest measurements at each size."
}[source];

function label(n) {
  if (n >= MiB && n % MiB !== 0 && n % (MiB / 8) === 0) return (n / MiB) + " MiB";
  for (const [unit, name] of [[GiB, "GiB"], [MiB, "MiB"], [KiB, "KiB"]]) {
    const whole = Math.round(n / unit), delta = n - whole * unit;
    if (whole && n >= unit / 2 && Math.abs(delta) <= (unit === KiB ? 1 : 512)) {
      const extra = delta ? (delta < 0 ? " − " : " + ") + Math.abs(delta) + " B" : "";
      return whole + " " + name + extra;
    }
  }
  return n.toLocaleString("en-US") + " B";
}

const allSizes = [...new Set(series.flatMap(s => s.points.map(p => p[0])))].sort((a,b) => a-b);
const filters = [n => true, n => n <= KiB, n => n >= KiB && n <= MiB,
                 n => n >= MiB, n => n >= 14 * MiB && n <= 20 * MiB,
                 n => n >= 20 * MiB && n <= 32 * MiB];
const presets = filters.map(filter => allSizes.filter(filter));
const viewport = el("window"), from = el("from"), to = el("to"), reset = el("reset");
presets.forEach((values, i) => viewport.options[i].disabled = !values.length);
for (const n of allSizes) {
  from.add(new Option(label(n), n));
  to.add(new Option(label(n), n));
}
let selected = allSizes.includes(special) ? special : allSizes[0];
let domain = allSizes, sizes, x, y, guide, index, bottom, drag;
const topEdge = 42;

// Keep the range independent of the series toggles and the inspected point.
function setRange(first, last) {
  domain = allSizes.filter(n => first <= n && n <= last);
  from.value = domain[0];
  to.value = domain[domain.length-1];
  const preset = presets.findIndex(values => values.length === domain.length && values[0] === domain[0]);
  viewport.selectedIndex = preset < 0 ? presets.length : preset;
  reset.disabled = domain.length === allSizes.length;
  render();
}
function resetZoom() {
  setRange(allSizes[0], allSizes[allSizes.length-1]);
}
from.onchange = () => setRange(+from.value, Math.max(+from.value, +to.value));
to.onchange = () => setRange(Math.min(+from.value, +to.value), +to.value);
viewport.onchange = () => {
  const values = presets[viewport.selectedIndex];
  setRange(values[0], values[values.length-1]);
};
reset.onclick = resetZoom;

// Points contain the size and the two rates. Only complete offset sweeps
// include the corresponding lists of (destination, source) pairs.
const table = document.querySelector("table");
const hasPairs = series.some(s => s.points.some(p => p.length === 5));
table.caption.hidden = !hasPairs;
table.classList.toggle("with-pairs", hasPairs);
for (const s of series) {
  s.values = new Map(s.points.map(p => [p[0], p]));
  const row = table.tBodies[0].insertRow();
  row.style.setProperty("--color", s.color);
  const name = document.createElement("label");
  const check = document.createElement("input");
  check.type = "checkbox";
  check.checked = true;
  check.value = s.id;
  name.append(check, s.label);
  row.insertCell().append(name);
  Object.assign(s, {row, check, low: row.insertCell(), high: row.insertCell()});
  check.onchange = render;
  row.onpointerenter = () => highlight(check.checked ? s : null);
  row.onpointerleave = () => highlight(null);
}
function highlight(target) {
  for (const s of series) {
    s.band.classList.toggle("faint", !!target && s !== target);
    s.band.classList.toggle("emphasis", s === target);
  }
}
function toggleAll(show) {
  for (const s of series) s.check.checked = show;
  render();
}
el("all").onclick = () => toggleAll(true);
el("none").onclick = () => toggleAll(false);

function svg(parent, tag, attrs, text) {
  const node = document.createElementNS(plot.namespaceURI, tag);
  for (const [key, value] of Object.entries(attrs)) node.setAttribute(key, value);
  if (text !== undefined) node.textContent = text;
  parent.append(node);
  return node;
}

function ticks(low, high, roundUp) {
  const target = (high - low) / 6;
  const base = 10 ** Math.floor(Math.log10(target));
  const step = base * [1, 2, 2.5, 5, 10].find(n => n * base >= target);
  const first = Math.ceil(low / step), last = roundUp ? Math.ceil(high / step) : Math.floor(high / step);
  return Array.from({length:last-first+1}, (_,i) => Number((step * (first+i)).toPrecision(12)));
}

function render() {
  const w = plot.clientWidth, h = plot.clientHeight;
  if (!w || !h) return;
  cancelDrag();
  plot.replaceChildren();
  const first = domain[0], last = domain[domain.length-1];
  const zoomed = domain.length < allSizes.length;
  // Keep the full view anchored at zero. A zoom fits the visible bands.
  let low = Infinity, high = 0;
  for (const s of series) {
    s.visible = s.points.filter(p => first <= p[0] && p[0] <= last);
    if (zoomed && !s.check.checked) continue;
    for (const p of s.visible) {
      low = Math.min(low, p[1]);
      high = Math.max(high, p[2]);
    }
  }
  if (!Number.isFinite(low)) { low = 0; high = 1; }
  if (!zoomed) low = 0;
  const pad = (high - low || high || 1) * 0.045;
  low = Math.max(0, low - pad);
  high += pad;
  const marks = ticks(low, high, !zoomed);
  if (!zoomed) high = marks[marks.length-1];
  const left = Math.max(37, ...marks.map(v => String(v).length * 8 + 12)), right = w - 29;
  bottom = h - 28;
  const span = Math.log2(last / first);
  x = n => span ? left + Math.log2(n / first) / span * (right-left) : (left+right)/2;
  y = v => bottom - (v-low) / (high-low) * (bottom-topEdge);
  const axes = svg(plot, "g", {id:"axes"});
  svg(axes, "line", {x1:left, x2:right, y1:bottom, y2:bottom, class:"base"});
  for (const v of marks) {
    if (v !== low) svg(axes, "line", {x1:left, x2:right, y1:y(v), y2:y(v), class:"grid"});
    svg(axes, "text", {x:left-10, y:y(v)+4, "text-anchor":"end"}, v);
  }
  // Retain the endpoints, then fit the streaming threshold and powers of two.
  const used = [];
  function tick(n) {
    if (n < first || n > last) return;
    const text = label(n), half = Math.max(25, text.length*3.6);
    const cx = Math.max(half, Math.min(x(n), w-half));
    if (used.some(t => Math.abs(cx-t.cx) < half+t.half+16)) return;
    used.push({cx,half});
    svg(axes, "line", {x1:x(n), x2:x(n), y1:topEdge, y2:bottom, class:"grid"});
    svg(axes, "text", {x:cx, y:bottom+21, "text-anchor":"middle"}, text);
  }
  tick(first);
  tick(last);
  if (viewport.selectedIndex === 4) {
    for (const m of [17, 16, 18, 19, 15]) tick(m * MiB);
    for (let m = 14.5; m < 20; m += 1) tick(m * MiB);
  } else if (viewport.selectedIndex === 5) {
    tick(stream);
    for (const m of [24, 28, 22, 26, 30, 21, 23, 27, 29, 31]) tick(m * MiB);
  }
  tick(2 ** Math.floor(Math.log2(last)));
  tick(stream);
  const stride = Math.max(1, Math.ceil(span * 66 / (right-left)));
  for (let b = Math.ceil(Math.log2(first)); b <= Math.log2(last); b += stride) tick(2 ** b);
  if (zoomed) for (const n of domain) tick(n);

  for (const s of series) {
    const g = s.band = svg(plot, "g", {"data-series":s.id, fill:s.color});
    if (!s.visible.length) continue;
    const line = col => s.visible.map(p => x(p[0]) + "," + y(p[col]));
    const high = line(2), low = line(1);
    if (high.length === 1) {
      const [n, a, b] = s.visible[0];
      svg(g, "line", {x1:x(n), x2:x(n), y1:y(a), y2:y(b), stroke:s.color,
                      "stroke-width":5, "stroke-linecap":"round"});
    } else {
      svg(g, "polygon", {class:"fill", points:high.concat(low.slice().reverse()).join(" ")});
      for (const [bound, points] of [["lower",low],["upper",high]])
        svg(g, "polyline", {class:"edge "+bound, points:points.join(" "), stroke:s.color});
    }
  }
  guide = svg(plot, "g", {id:"cursor"});
  svg(plot, "text", {id:"empty", x:(left+right)/2, y:h/2, "text-anchor":"middle"});
  refresh();
}

function refresh() {
  const shown = series.filter(s => s.check.checked);
  el("all").disabled = shown.length === series.length;
  el("none").disabled = shown.length === 0;
  for (const s of series) {
    s.row.classList.toggle("off", !s.check.checked);
    s.band.style.display = s.check.checked ? "" : "none";
  }
  highlight(null);
  sizes = domain.filter(n => shown.some(s => s.values.has(n)));
  el("empty").textContent = sizes.length ? "" : shown.length ? "No samples in this size range" : "Select a series to plot";
  size.replaceChildren(...sizes.map(n => new Option(label(n), n)));
  size.disabled = !sizes.length;
  plot.setAttribute("aria-disabled", !sizes.length);
  plot.setAttribute("aria-valuemax", Math.max(0, sizes.length-1));
  if (sizes.length && !sizes.includes(selected)) selected = sizes[nearest(x(selected))];
  inspect(sizes.indexOf(selected));
}

function nearest(px) {
  let best = 0;
  for (let i = 1; i < sizes.length; ++i)
    if (Math.abs(x(sizes[i])-px) < Math.abs(x(sizes[best])-px)) best = i;
  return best;
}
function showBound(cell, rate, pairs) {
  const text = rate.toFixed(rate < 1 ? 4 : 2);
  cell.textContent = text;
  let offsets = "";
  if (pairs) {
    const detail = document.createElement("span");
    detail.className = "pair";
    detail.textContent = pairs.map(([dst, src]) => "(" + dst + ", " + src + ")").join("\n");
    cell.append(detail);
    offsets = " at " + pairs.map(([dst, src]) =>
      "destination " + dst + " B, source " + src + " B").join(" and ");
  }
  cell.title = rate + " GB/s" + offsets;
  return text + " GB/s" + offsets;
}
function badge(px, caption) {
  const width = Math.min(plot.clientWidth, caption.length * 7.3 + 22);
  const cx = Math.max(width/2, Math.min(px, plot.clientWidth - width/2));
  svg(guide, "rect", {x:cx-width/2, y:5, width, height:26, rx:5, fill:"#183d60"});
  svg(guide, "text", {x:cx, y:22.5, class:"badge", "text-anchor":"middle"}, caption);
}
function inspect(i) {
  index = i;
  size.selectedIndex = i;
  el("prev").disabled = i <= 0;
  el("next").disabled = i === sizes.length-1;
  const n = sizes[i];
  el("bytes").textContent = n ? n.toLocaleString("en-US") + (n === 1 ? " byte" : " bytes") : "—";
  plot.setAttribute("aria-valuenow", Math.max(0,i));
  const summary = [n ? label(n) : "No visible size"];
  guide.replaceChildren();
  if (n) {
    const px = x(n);
    svg(guide, "line", {x1:px, x2:px, y1:32, y2:bottom, stroke:"#36556f", "stroke-dasharray":"4 4"});
    badge(px, label(n));
  }
  for (const s of series) {
    const p = s.check.checked && s.values.get(n);
    if (!p) {
      s.low.textContent = s.high.textContent = "—";
      s.low.title = s.high.title = s.check.checked ? "No measurement for this size" : "Hidden";
      continue;
    }
    const [, low, high, lowPairs, highPairs] = p;
    summary.push(s.label, "lowest " + showBound(s.low, low, lowPairs),
                 "highest " + showBound(s.high, high, highPairs));
    for (const v of [low, high])
      svg(guide, "circle", {cx:x(n), cy:y(v), r:3.6, fill:s.color, class:"dot"});
  }
  plot.setAttribute("aria-valuetext", summary.join(", "));
}
function select(i) {
  if (i >= 0 && i < sizes.length) {
    selected = sizes[i];
    inspect(i);
  }
}
function pointer(event) {
  return nearest(event.clientX - plot.getBoundingClientRect().left);
}
function cancelDrag() {
  if (!drag) return;
  const {id} = drag;
  drag = null;
  if (plot.hasPointerCapture(id)) plot.releasePointerCapture(id);
  inspect(sizes.indexOf(selected));
}
plot.onpointerdown = e => {
  if (!sizes.length || !e.isPrimary || e.button !== 0) return;
  plot.setPointerCapture(e.pointerId);
  drag = {id:e.pointerId, start:e.clientX, size:sizes[pointer(e)]};
};
function draggedRange(e) {
  const end = sizes[pointer(e)];
  if (Math.abs(e.clientX - drag.start) < 5 || end === drag.size) return null;
  return [Math.min(drag.size, end), Math.max(drag.size, end)];
}
plot.onpointermove = e => {
  if (!sizes.length || !e.isPrimary) return;
  if (drag) {
    if (e.pointerId !== drag.id) return;
    const range = draggedRange(e);
    if (!range) return inspect(pointer(e));
    const [first,last] = range;
    guide.replaceChildren();
    svg(guide, "rect", {class:"selection", x:x(first), y:topEdge,
      width:x(last)-x(first), height:bottom-topEdge});
    badge((x(first)+x(last))/2, label(first) + " – " + label(last));
    return;
  }
  if (e.pointerType === "touch") return;
  const i = pointer(e);
  if (i !== index) inspect(i);
};
plot.onpointerup = e => {
  if (e.pointerId !== drag?.id) return;
  const range = draggedRange(e);
  drag = null;
  if (range) setRange(...range);
  else select(pointer(e));
};
plot.onpointercancel = plot.onlostpointercapture = e => {
  if (e.pointerId === drag?.id) cancelDrag();
};
plot.onpointerleave = () => { if (!drag) inspect(sizes.indexOf(selected)); };
document.onkeydown = e => {
  if (e.key === "Escape") {
    if (drag) cancelDrag();
    else resetZoom();
  }
};
plot.onkeydown = e => {
  if (drag) return;
  const keys = {ArrowLeft:index-1, ArrowRight:index+1, ArrowDown:index-1, ArrowUp:index+1, Home:0, End:sizes.length-1};
  if (Object.hasOwn(keys,e.key)) {
    e.preventDefault();
    select(keys[e.key]);
  }
};
size.onchange = () => select(size.selectedIndex);
el("prev").onclick = () => select(index-1);
el("next").onclick = () => select(index+1);
resetZoom();
new ResizeObserver(render).observe(plot);
</script>
</body>
</html>
HTML";
