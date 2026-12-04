"use strict";
// WoW Forever AH dashboard. Plain JS, no dependencies.

const $ = (s) => document.querySelector(s);
const WEEKDAYS = ["Man", "Tir", "Ons", "Tor", "Fre", "Lør", "Søn"];
let SUMMARY = null;
let ITEMS = {};
let current = null; // {item, series, range}

// ---------- formatting ----------
function money(c, html = true) {
  if (c === null || c === undefined) return "–";
  c = Math.round(c);
  const g = Math.floor(c / 10000), s = Math.floor((c % 10000) / 100), cu = c % 100;
  const parts = [];
  if (g) parts.push(html ? `<span class="g">${g.toLocaleString("da-DK")}g</span>` : `${g.toLocaleString("da-DK")}g`);
  if (s || g) parts.push(`${s}s`);
  if (!g) parts.push(`${cu}c`);
  return parts.join(" ");
}
const pct = (x, digits = 0) => (x === null || x === undefined ? "–" : `${(x * 100).toFixed(digits)} %`);
const num = (x, d = 0) => (x === null || x === undefined ? "–" : Number(x).toLocaleString("da-DK", { maximumFractionDigits: d }));
const esc = (s) => String(s).replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
const dt = (ts) => new Date(ts * 1000).toLocaleString("da-DK", { weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
const nameCell = (it) => `<span class="q${it.quality ?? 1}">${esc(it.name)}</span>`;

// ---------- tables ----------
function table(el, columns, rows, empty) {
  let sortKey = null, dir = -1;
  function render() {
    const data = sortKey ? [...rows].sort((a, b) => {
      const va = columns.find((c) => c.key === sortKey).sort(a), vb = columns.find((c) => c.key === sortKey).sort(b);
      return (va > vb ? 1 : va < vb ? -1 : 0) * dir;
    }) : rows;
    el.innerHTML = `<thead><tr>${columns.map((c) => `<th data-k="${c.key}">${c.label}${sortKey === c.key ? (dir < 0 ? " ▾" : " ▴") : ""}</th>`).join("")}</tr></thead>
      <tbody>${data.length ? data.slice(0, 500).map((r) => `<tr data-key="${esc(r.key)}">${columns.map((c) => `<td class="${c.cls || ""}">${c.fmt(r)}</td>`).join("")}</tr>`).join("")
      : `<tr><td class="empty" colspan="${columns.length}">${empty}</td></tr>`}</tbody>`;
    el.querySelectorAll("th").forEach((th) => th.onclick = () => {
      const k = th.dataset.k; dir = sortKey === k ? -dir : -1; sortKey = k; render();
    });
    el.querySelectorAll("tbody tr[data-key]").forEach((tr) => tr.onclick = () => openItem(tr.dataset.key));
  }
  render();
}

const col = {
  name: { key: "name", label: "Vare", fmt: (r) => nameCell(ITEMS[r.key]), sort: (r) => ITEMS[r.key].name },
  cur: { key: "cur", label: "Billigste nu", cls: "money", fmt: (r) => money(ITEMS[r.key].cur_min), sort: (r) => ITEMS[r.key].cur_min ?? 0 },
  market: { key: "market", label: "Normalpris", cls: "money", fmt: (r) => money(ITEMS[r.key].market), sort: (r) => ITEMS[r.key].market },
  buy: { key: "buy", label: "Køb under", cls: "money", fmt: (r) => money(ITEMS[r.key].buy_below), sort: (r) => ITEMS[r.key].buy_below },
  sell: { key: "sell", label: "Sælg over", cls: "money", fmt: (r) => money(ITEMS[r.key].sell_above), sort: (r) => ITEMS[r.key].sell_above },
  sold: { key: "sold", label: "Salg/dag", fmt: (r) => num(ITEMS[r.key].sold_per_day, 1), sort: (r) => ITEMS[r.key].sold_per_day },
  gold: { key: "goldday", label: "Omsætning/dag", cls: "money", fmt: (r) => money(ITEMS[r.key].gold_per_day), sort: (r) => ITEMS[r.key].gold_per_day },
  vol: { key: "vol", label: "Udsving", fmt: (r) => pct(ITEMS[r.key].volatility), sort: (r) => ITEMS[r.key].volatility ?? 0 },
  qty: { key: "qty", label: "Udbudt", fmt: (r) => num(ITEMS[r.key].cur_qty), sort: (r) => ITEMS[r.key].cur_qty },
  vs: { key: "vs", label: "Nu vs. normal", fmt: (r) => { const v = ITEMS[r.key].cur_vs_market; return v ? `<span class="${v < 1 ? "good" : "bad"}">${pct(v)}</span>` : "–"; }, sort: (r) => ITEMS[r.key].cur_vs_market ?? 9 },
};

function renderTables(filter = "") {
  const f = filter.trim().toLowerCase();
  const match = (r) => !f || ITEMS[r.key].name.toLowerCase().includes(f) || String(ITEMS[r.key].id) === f;
  const waiting = SUMMARY.hours_of_data < 12 ? `Der er kun ${SUMMARY.hours_of_data} timers data endnu. Anbefalinger kommer efter ca. 12 timer og bliver bedre efter en uge.` : null;
  table($("#t-deals"), [col.name, col.cur, col.buy, col.market,
    { key: "pu", label: "Fortjeneste/stk.", cls: "money good", fmt: (r) => money(r.profit_unit), sort: (r) => r.profit_unit },
    { key: "n", label: "Køb antal", fmt: (r) => `${num(r.suggest_qty)} <span class="sub">af ${num(r.qty_cheap)}</span>`, sort: (r) => r.suggest_qty },
    { key: "pt", label: "Fortjeneste i alt", cls: "money good", fmt: (r) => money(r.profit_total), sort: (r) => r.profit_total },
    { key: "roi", label: "Afkast", fmt: (r) => pct(r.roi), sort: (r) => r.roi }, col.sold],
    SUMMARY.deals.filter(match), waiting || "Ingen gode køb lige nu. Kig igen om en time.");
  table($("#t-sells"), [col.name, col.cur, col.sell, col.market,
    { key: "pr", label: "Over normal", cls: "good", fmt: (r) => `+${pct(r.premium)}`, sort: (r) => r.premium }, col.sold, col.qty],
    SUMMARY.sells.filter(match), waiting || "Ingen varer er dyre lige nu.");
  table($("#t-flips"), [col.name, col.buy, col.sell,
    { key: "sp", label: "Margin/stk.", cls: "money good", fmt: (r) => money(r.spread), sort: (r) => r.spread },
    col.sold, col.vol, col.cur, col.vs],
    SUMMARY.flips.filter(match), waiting || "Ingen kandidater endnu.");
  table($("#t-all"), [col.name, col.cur, col.market, col.buy, col.sell, col.vs, col.sold, col.gold, col.vol, col.qty],
    SUMMARY.items.map((it) => ({ key: it.key })).filter(match), "Ingen varer fundet.");
}

// ---------- tooltip ----------
const tip = $("#tooltip");
function showTip(evt, html) {
  tip.innerHTML = html; tip.hidden = false;
  const w = tip.offsetWidth, h = tip.offsetHeight;
  let x = evt.clientX + 14, y = evt.clientY + 14;
  if (x + w > innerWidth - 8) x = evt.clientX - w - 14;
  if (y + h > innerHeight - 8) y = evt.clientY - h - 14;
  tip.style.left = `${x}px`; tip.style.top = `${y}px`;
}
const hideTip = () => { tip.hidden = true; };

// ---------- charts (SVG) ----------
const NS = "http://www.w3.org/2000/svg";
function svgEl(tag, attrs = {}, parent) {
  const e = document.createElementNS(NS, tag);
  for (const k in attrs) e.setAttribute(k, attrs[k]);
  if (parent) parent.appendChild(e);
  return e;
}
function niceTicks(lo, hi, n = 4) {
  if (lo === hi) { hi = lo + 1; }
  const step0 = (hi - lo) / n, mag = 10 ** Math.floor(Math.log10(step0));
  const step = [1, 2, 2.5, 5, 10].map((m) => m * mag).find((s) => s >= step0);
  const ticks = [];
  for (let v = Math.ceil(lo / step) * step; v <= hi + 1e-9; v += step) ticks.push(v);
  return ticks;
}
function shortMoney(c) {
  if (c >= 10000) return `${+(c / 10000).toFixed(c >= 1e6 ? 0 : 1)}g`;
  if (c >= 100) return `${+(c / 100).toFixed(1)}s`;
  return `${Math.round(c)}c`;
}

/** Line chart. series: [{name, color, pts:[[x,y]]}], refs: [{name, color, value}] */
function lineChart(el, series, refs, { xFmt, yFmt, tipFmt, yZero = false }) {
  el.innerHTML = "";
  const legend = document.createElement("div");
  legend.className = "legend";
  legend.innerHTML = [...series.map((s) => `<span style="--c:${s.color}">${s.name}</span>`),
    ...refs.map((r) => `<span class="dash" style="--c:${r.color}">${r.name}</span>`)].join("");
  if (series.length + refs.length > 1) el.before ? el.parentNode.insertBefore(legend, el) : 0;
  const W = el.clientWidth || 600, H = el.clientHeight || 200, m = { l: 52, r: 12, t: 8, b: 22 };
  const svg = svgEl("svg", { viewBox: `0 0 ${W} ${H}`, role: "img" }, el);
  const all = series.flatMap((s) => s.pts).filter((p) => p[1] !== null);
  if (!all.length) { svgEl("text", { x: W / 2, y: H / 2, "text-anchor": "middle" }, svg).textContent = "Ingen data"; return; }
  const xs = all.map((p) => p[0]), ys = all.map((p) => p[1]).concat(refs.map((r) => r.value).filter((v) => v != null));
  const x0 = Math.min(...xs), x1 = Math.max(...xs);
  let y0 = yZero ? 0 : Math.min(...ys), y1 = Math.max(...ys);
  const pad = (y1 - y0) * 0.08 || y1 * 0.1 || 1; y1 += pad; if (!yZero) y0 = Math.max(0, y0 - pad);
  const sx = (x) => m.l + ((x - x0) / (x1 - x0 || 1)) * (W - m.l - m.r);
  const sy = (y) => H - m.b - ((y - y0) / (y1 - y0 || 1)) * (H - m.t - m.b);
  for (const t of niceTicks(y0, y1)) {
    svgEl("line", { x1: m.l, x2: W - m.r, y1: sy(t), y2: sy(t), stroke: "var(--grid)" }, svg);
    svgEl("text", { x: m.l - 6, y: sy(t) + 4, "text-anchor": "end" }, svg).textContent = yFmt(t);
  }
  const nx = Math.max(2, Math.floor((W - m.l - m.r) / 110));
  for (let i = 0; i <= nx; i++) {
    const x = x0 + ((x1 - x0) * i) / nx;
    svgEl("text", { x: sx(x), y: H - 5, "text-anchor": i === 0 ? "start" : i === nx ? "end" : "middle" }, svg).textContent = xFmt(x);
  }
  for (const r of refs) {
    if (r.value == null) continue;
    svgEl("line", { x1: m.l, x2: W - m.r, y1: sy(r.value), y2: sy(r.value), stroke: r.color, "stroke-width": 1.5, "stroke-dasharray": "5 4", opacity: 0.85 }, svg);
  }
  for (const s of series) {
    let d = "", pen = false;
    for (const [x, y] of s.pts) {
      if (y === null) { pen = false; continue; }
      d += `${pen ? "L" : "M"}${sx(x).toFixed(1)},${sy(y).toFixed(1)}`; pen = true;
    }
    svgEl("path", { d, fill: "none", stroke: s.color, "stroke-width": 2, "stroke-linejoin": "round", "stroke-linecap": "round" }, svg);
  }
  // hover: crosshair + dots + tooltip
  const cross = svgEl("line", { y1: m.t, y2: H - m.b, stroke: "var(--text-secondary)", "stroke-width": 1, visibility: "hidden" }, svg);
  const dots = series.map((s) => svgEl("circle", { r: 4, fill: s.color, stroke: "var(--surface-1)", "stroke-width": 2, visibility: "hidden" }, svg));
  const hit = svgEl("rect", { x: m.l, y: m.t, width: W - m.l - m.r, height: H - m.t - m.b, fill: "transparent" }, svg);
  const xsSorted = [...new Set(xs)].sort((a, b) => a - b);
  hit.addEventListener("mousemove", (evt) => {
    const rect = svg.getBoundingClientRect();
    const px = ((evt.clientX - rect.left) / rect.width) * W;
    const xv = x0 + ((px - m.l) / (W - m.l - m.r)) * (x1 - x0);
    let best = xsSorted[0];
    for (const x of xsSorted) if (Math.abs(x - xv) < Math.abs(best - xv)) best = x;
    cross.setAttribute("x1", sx(best)); cross.setAttribute("x2", sx(best)); cross.setAttribute("visibility", "visible");
    const rows = series.map((s, i) => {
      const p = s.pts.find((q) => q[0] === best);
      if (p && p[1] !== null) { dots[i].setAttribute("cx", sx(best)); dots[i].setAttribute("cy", sy(p[1])); dots[i].setAttribute("visibility", "visible"); }
      else dots[i].setAttribute("visibility", "hidden");
      return `<div class="row"><span><span class="sw" style="--c:${s.color}"></span>${s.name}</span><span>${p && p[1] !== null ? tipFmt(p[1]) : "–"}</span></div>`;
    });
    showTip(evt, `<div><b>${xFmt(best, true)}</b></div>${rows.join("")}`);
  });
  hit.addEventListener("mouseleave", () => { hideTip(); cross.setAttribute("visibility", "hidden"); dots.forEach((d) => d.setAttribute("visibility", "hidden")); });
}

/** Bar chart. values may contain null. baseline: draw bars from this value (e.g. 1 for 100 %). */
function barChart(el, labels, values, { fmt, tipFmt, baseline = 0, color = "var(--series-1)", highlight = {} }) {
  el.innerHTML = "";
  const W = el.clientWidth || 400, H = el.clientHeight || 170, m = { l: 46, r: 8, t: 10, b: 22 };
  const svg = svgEl("svg", { viewBox: `0 0 ${W} ${H}`, role: "img" }, el);
  const vals = values.filter((v) => v !== null);
  if (!vals.length) { svgEl("text", { x: W / 2, y: H / 2, "text-anchor": "middle" }, svg).textContent = "Ikke nok data endnu"; return; }
  let lo = Math.min(baseline, ...vals), hi = Math.max(baseline, ...vals);
  const pad = (hi - lo) * 0.1 || 0.05; if (lo < baseline) lo -= pad; hi += pad;
  const sy = (y) => H - m.b - ((y - lo) / (hi - lo)) * (H - m.t - m.b);
  for (const t of niceTicks(lo, hi)) {
    svgEl("line", { x1: m.l, x2: W - m.r, y1: sy(t), y2: sy(t), stroke: "var(--grid)" }, svg);
    svgEl("text", { x: m.l - 6, y: sy(t) + 4, "text-anchor": "end" }, svg).textContent = fmt(t);
  }
  svgEl("line", { x1: m.l, x2: W - m.r, y1: sy(baseline), y2: sy(baseline), stroke: "var(--text-secondary)", "stroke-width": 1 }, svg);
  const n = labels.length, slot = (W - m.l - m.r) / n, bw = Math.max(3, Math.min(36, slot - 2));
  labels.forEach((lab, i) => {
    const cx = m.l + slot * i + slot / 2;
    if (n <= 12 || i % 3 === 0) svgEl("text", { x: cx, y: H - 6, "text-anchor": "middle" }, svg).textContent = lab;
    const v = values[i];
    if (v !== null) {
      const top = Math.min(sy(v), sy(baseline)), h = Math.max(1, Math.abs(sy(v) - sy(baseline)));
      const r = Math.min(4, bw / 2, h);
      const up = v >= baseline;
      const x = cx - bw / 2;
      // rounded on the data end only
      const d = up
        ? `M${x},${top + h}V${top + r}Q${x},${top} ${x + r},${top}H${x + bw - r}Q${x + bw},${top} ${x + bw},${top + r}V${top + h}Z`
        : `M${x},${top}V${top + h - r}Q${x},${top + h} ${x + r},${top + h}H${x + bw - r}Q${x + bw},${top + h} ${x + bw},${top + h - r}V${top}Z`;
      svgEl("path", { d, fill: highlight[i] || color }, svg);
    }
    const hit = svgEl("rect", { x: m.l + slot * i, y: m.t, width: slot, height: H - m.t - m.b, fill: "transparent" }, svg);
    hit.addEventListener("mousemove", (evt) => showTip(evt, `<b>${lab}</b><br>${v === null ? "Ingen data" : tipFmt(v)}`));
    hit.addEventListener("mouseleave", hideTip);
  });
}

// ---------- item detail ----------
async function openItem(key) {
  const it = ITEMS[key];
  if (!it) return;
  const d = $("#detail");
  d.hidden = false;
  $("#d-name").innerHTML = `${nameCell(it)} <a class="sub" href="https://www.wowhead.com/item=${it.id}" target="_blank" rel="noopener">wowhead</a>`;
  const tiles = [
    ["Billigste nu", money(it.cur_min)], ["Normalpris", money(it.market)],
    ["Køb under", money(it.buy_below)], ["Sælg over", money(it.sell_above)],
    ["Salg pr. dag (est.)", num(it.sold_per_day, 1)], ["Udbudt nu", num(it.cur_qty)],
    ["Udsving", pct(it.volatility)], ["Forhandlerpris", it.vendor ? money(it.vendor) : "–"],
  ];
  $("#d-tiles").innerHTML = tiles.map(([l, v]) => `<div class="tile"><div class="label">${l}</div><div class="value money">${v}</div></div>`).join("");
  let series = null;
  if (it.has_chart) {
    try { series = await (await fetch(`data/items/${key.replace(":", "_")}.json`)).json(); } catch (e) { series = null; }
  }
  current = { it, series, range: current?.range || "hourly" };
  drawDetail();
  d.scrollIntoView({ behavior: "smooth", block: "start" });
}

function drawDetail() {
  if (!current) return;
  const { it, series, range } = current;
  document.querySelectorAll("#d-range button").forEach((b) => b.classList.toggle("active", b.dataset.range === range));
  document.querySelectorAll("#detail .legend").forEach((l) => l.remove());
  const rows = series ? series[range] : [];
  const xOf = range === "hourly" ? (r) => r[0] : (r) => Date.parse(r[0] + "T12:00:00Z") / 1000;
  const xFmt = (x, long) => long ? dt(x) : new Date(x * 1000).toLocaleDateString("da-DK", { day: "numeric", month: "short" });
  lineChart($("#c-price"), [
    { name: "Billigste", color: "var(--series-1)", pts: rows.map((r) => [xOf(r), r[1]]) },
    { name: "Markedspris (10 % billigste)", color: "var(--series-2)", pts: rows.map((r) => [xOf(r), r[2]]) },
  ], [
    { name: "Køb under", color: "var(--good)", value: it.buy_below },
    { name: "Sælg over", color: "var(--critical)", value: it.sell_above },
  ], { xFmt, yFmt: shortMoney, tipFmt: (v) => money(v, false) });
  lineChart($("#c-qty"), [{ name: "Antal udbudt", color: "var(--series-1)", pts: rows.map((r) => [xOf(r), r[4]]) }], [],
    { xFmt, yFmt: (v) => num(v), tipFmt: (v) => num(v), yZero: true });
  const relFmt = (v) => `${Math.round(v * 100)} %`;
  const colorize = (vals) => Object.fromEntries(vals.map((v, i) => [i, v !== null && v < 1 ? "var(--good)" : "var(--critical)"]));
  barChart($("#c-item-wd"), WEEKDAYS, it.weekday, { fmt: relFmt, tipFmt: relFmt, baseline: 1, highlight: colorize(it.weekday) });
  barChart($("#c-item-h"), [...Array(24).keys()].map((h) => String(h).padStart(2, "0")), it.hour, { fmt: relFmt, tipFmt: relFmt, baseline: 1, highlight: colorize(it.hour) });
}

function drawPatterns() {
  const p = SUMMARY.market_pattern;
  const relFmt = (v) => `${Math.round(v * 100)} %`;
  const colorize = (vals) => Object.fromEntries(vals.map((v, i) => [i, v !== null && v < 1 ? "var(--good)" : "var(--critical)"]));
  const hours = [...Array(24).keys()].map((h) => String(h).padStart(2, "0"));
  barChart($("#c-wd-price"), WEEKDAYS, p.weekday_price, { fmt: relFmt, tipFmt: (v) => `${relFmt(v)} af normalpris (grøn = billigt, godt at købe)`, baseline: 1, highlight: colorize(p.weekday_price) });
  barChart($("#c-h-price"), hours, p.hour_price, { fmt: relFmt, tipFmt: (v) => `${relFmt(v)} af normalpris`, baseline: 1, highlight: colorize(p.hour_price) });
  const nz = (a) => a.map((v) => (v ? v : null));
  barChart($("#c-wd-sold"), WEEKDAYS, nz(p.weekday_sold), { fmt: shortMoney, tipFmt: (v) => money(v, false) });
  barChart($("#c-h-sold"), hours, nz(p.hour_sold), { fmt: shortMoney, tipFmt: (v) => money(v, false) });
}

// ---------- boot ----------
async function boot() {
  try {
    SUMMARY = await (await fetch("data/summary.json", { cache: "no-store" })).json();
  } catch (e) {
    $("#meta").textContent = "Ingen data endnu. Første kørsel af collectoren er ikke færdig.";
    return;
  }
  ITEMS = Object.fromEntries(SUMMARY.items.map((it) => [it.key, it]));
  const last = SUMMARY.last_snapshot ? new Date(SUMMARY.last_snapshot).toLocaleString("da-DK", { dateStyle: "medium", timeStyle: "short" }) : "–";
  const house = SUMMARY.house ? `${SUMMARY.house}` : `${SUMMARY.ruleset || ""} ${SUMMARY.faction}`;
  $("#meta").textContent = `${SUMMARY.region.toUpperCase()} · ${house} · seneste data ${last} · ${SUMMARY.hours_of_data} timers historik · ${num(SUMMARY.auctions)} auktioner · ${num(SUMMARY.items.length)} varer`;
  renderTables();
  drawPatterns();
  $("#search").addEventListener("input", (e) => renderTables(e.target.value));
  document.querySelectorAll(".tabs button").forEach((b) => b.onclick = () => {
    document.querySelectorAll(".tabs button").forEach((x) => x.classList.toggle("active", x === b));
    document.querySelectorAll(".panel").forEach((p) => p.classList.toggle("active", p.id === `panel-${b.dataset.tab}`));
    if (b.dataset.tab === "patterns") drawPatterns();
  });
  document.querySelectorAll("#d-range button").forEach((b) => b.onclick = () => { current.range = b.dataset.range; drawDetail(); });
  $("#d-close").onclick = () => { $("#detail").hidden = true; current = null; };
  let t; addEventListener("resize", () => { clearTimeout(t); t = setTimeout(() => { drawPatterns(); drawDetail(); }, 150); });
}
boot();
