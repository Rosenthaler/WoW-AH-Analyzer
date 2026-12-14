"use strict";
// WoW Forever AH dashboard. Plain JS, no dependencies.

const $ = (s) => document.querySelector(s);
const WEEKDAYS = ["Man", "Tir", "Ons", "Tor", "Fre", "Lør", "Søn"];
const HOURS = [...Array(24).keys()].map((h) => String(h).padStart(2, "0"));
let SUMMARY = null;
let ITEMS = {};
const TIP_SHARDS = 64;
const TIPS = {};      // item id -> tooltip data, filled shard by shard
const SHARDS = {};    // shard -> promise
function loadTip(id) {
  const n = id % TIP_SHARDS;
  if (!SHARDS[n]) SHARDS[n] = fetch(`data/tt/${n}.json`).then((r) => r.json()).then((d) => Object.assign(TIPS, d)).catch(() => null);
  return SHARDS[n];
}
const SERIES = {};   // key -> promise of item history
let current = null;  // {it, series, range}

// ---------- formatting ----------
function money(c, html = true) {
  if (c === null || c === undefined) return html ? '<span class="muted">–</span>' : "–";
  c = Math.round(c);
  const g = Math.floor(c / 10000), s = Math.floor((c % 10000) / 100), cu = c % 100;
  if (!html) return [g ? `${g.toLocaleString("da-DK")}g` : "", g || s ? `${s}s` : "", !g ? `${cu}c` : ""].filter(Boolean).join(" ");
  let out = "";
  if (g) out += `<span class="coin g">${g.toLocaleString("da-DK")}</span>`;
  if (g || s) out += `<span class="coin s">${s}</span>`;
  if (!g) out += `<span class="coin c">${cu}</span>`;
  return `<span class="money">${out}</span>`;
}
const pct = (x, digits = 0) => (x === null || x === undefined ? "–" : `${(x * 100).toFixed(digits)} %`);
const num = (x, d = 0) => (x === null || x === undefined ? "–" : Number(x).toLocaleString("da-DK", { maximumFractionDigits: d }));
const esc = (s) => String(s ?? "").replace(/[&<>"]/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));
const dt = (ts) => new Date(ts * 1000).toLocaleString("da-DK", { weekday: "short", day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" });
function ago(iso) {
  if (!iso) return "–";
  const m = Math.round((Date.now() - Date.parse(iso)) / 60000);
  if (m < 1) return "lige nu";
  if (m < 60) return `${m} min siden`;
  const h = Math.floor(m / 60);
  return h < 24 ? `${h} t ${m % 60} min siden` : `${Math.floor(h / 24)} dage siden`;
}
function iconHtml(it, big = false) {
  const q = `q${it.quality ?? 1}`;
  return it.icon ? `<img class="icon ${big ? "big" : ""} ${q}" src="${esc(it.icon)}" alt="" loading="lazy" onerror="this.replaceWith(Object.assign(document.createElement('span'),{className:this.className}))">`
    : `<span class="icon ${big ? "big" : ""} ${q}"></span>`;
}
const sellTo = (to) => to === "vendor" ? '<span class="pill vendor">Forhandler</span>'
  : to === "disenchant" ? '<span class="pill de" title="Disenchant den og sælg materialerne på AH">Disenchant</span>' : '<span class="pill ah">AH</span>';
const nameCell = (it) => `<span class="item" data-tip="${esc(it.key)}">${iconHtml(it)}<span class="iname q${it.quality ?? 1}">${esc(it.name)}</span></span>`;

// ---------- tables ----------
function table(el, columns, rows, empty, defaultSort = null) {
  let sortKey = defaultSort, dir = -1;
  function render() {
    const c = columns.find((x) => x.key === sortKey);
    const data = c ? [...rows].sort((a, b) => {
      const va = c.sort(a), vb = c.sort(b);
      return (va > vb ? 1 : va < vb ? -1 : 0) * dir;
    }) : rows;
    el.innerHTML = `<thead><tr>${columns.map((x) => `<th data-k="${x.key}">${x.label}${sortKey === x.key ? (dir < 0 ? " ▾" : " ▴") : ""}</th>`).join("")}</tr></thead>
      <tbody>${data.length ? data.slice(0, 400).map((r) => `<tr data-key="${esc(r.key)}">${columns.map((x) => `<td class="${x.cls || ""}">${x.fmt(r)}</td>`).join("")}</tr>`).join("")
      : `<tr><td class="empty" colspan="${columns.length}">${empty}</td></tr>`}${data.length > 400
        ? `<tr><td class="empty" colspan="${columns.length}">Viser 400 af ${num(data.length)} varer. Brug søgefeltet for at finde resten.</td></tr>` : ""}</tbody>`;
    el.querySelectorAll("th").forEach((th) => th.onclick = () => {
      const k = th.dataset.k; dir = sortKey === k ? -dir : -1; sortKey = k; render();
    });
    el.querySelectorAll("tbody tr[data-key]").forEach((tr) => tr.onclick = () => openItem(tr.dataset.key));
  }
  render();
}

const I = (r) => ITEMS[r.key];
const days = (d) => d === null || d === undefined ? "–" : d < 1 ? "under 1 dag" : `${num(d, d < 10 ? 1 : 0)} dage`;
function bestText(b, labels, prefix = "") {
  if (!b) return null;
  return `Billigst ${prefix}${labels[b.buy]}, dyrest ${prefix}${labels[b.sell]} <span class="muted">(+${pct(b.gain)})</span>`;
}
const HOUR_LABELS = HOURS.map((h) => `${h}`);
// Name/icon for a reagent: an AH item, or one only a vendor sells.
let RECIPES = null;   // every recipe, losses included (loaded on first search)
function matInfo(id) {
  return ITEMS[String(id)] || { id, ...(SUMMARY.reagents?.[id] || RECIPES?.items?.[id] || { name: `Item ${id}` }) };
}
function matsHtml(mats) {
  return `<span class="mats">${mats.map(([id, n, unit, src]) => {
    const m = matInfo(id);
    const title = unit == null ? "Ingen pris: hverken på AH eller hos en forhandler" : `${money(unit, false)} pr. stk. hos ${src === "vendor" ? "forhandler" : "AH"}`;
    return `<span class="mat"${ITEMS[String(id)] ? ` data-tip="${id}"` : ` title="${esc(title)}"`}>${iconHtml(m)}<span class="n">${n}×</span><span class="q${m.quality ?? 1}">${esc(m.name)}</span>${src === "vendor" ? ' <span class="pill vendor">F</span>' : ""}</span>`;
  }).join("")}</span>`;
}
const col = {
  name: { key: "name", label: "Vare", fmt: (r) => nameCell(I(r)), sort: (r) => I(r).name },
  cur: { key: "cur", label: "Billigste nu", fmt: (r) => money(I(r).cur_min), sort: (r) => I(r).cur_min ?? 0 },
  market: { key: "market", label: "Normalpris", fmt: (r) => money(I(r).market), sort: (r) => I(r).market },
  buy: { key: "buy", label: "Køb under", fmt: (r) => money(I(r).buy_below), sort: (r) => I(r).buy_below },
  sell: { key: "sell", label: "Sælg over", fmt: (r) => money(I(r).sell_above), sort: (r) => I(r).sell_above },
  sold: { key: "sold", label: "Salg/dag", fmt: (r) => num(I(r).sold_per_day, 1), sort: (r) => I(r).sold_per_day },
  gold: { key: "goldday", label: "Omsætning/dag", fmt: (r) => money(I(r).gold_per_day), sort: (r) => I(r).gold_per_day },
  vol: { key: "vol", label: "Udsving", fmt: (r) => pct(I(r).volatility), sort: (r) => I(r).volatility ?? 0 },
  qty: { key: "qty", label: "Udbudt", fmt: (r) => num(I(r).cur_qty), sort: (r) => I(r).cur_qty },
  vendor: { key: "vendor", label: "Forhandler betaler", fmt: (r) => money(I(r).vendor || null), sort: (r) => I(r).vendor || 0 },
  supply: { key: "supply", label: "Udbud rækker", fmt: (r) => days(I(r).supply_days), sort: (r) => I(r).supply_days ?? 1e9 },
  bestH: { key: "besth", label: "Bedste tidspunkt", fmt: (r) => I(r).best_hour ? `<span class="when">${bestText(I(r).best_hour, HOUR_LABELS, "kl. ")}</span>` : '<span class="muted">–</span>', sort: (r) => I(r).best_hour?.gain ?? 0 },
  vs: { key: "vs", label: "Nu vs. normal", fmt: (r) => { const v = I(r).cur_vs_market; return v ? `<span class="pill ${v < 1 ? "good" : "bad"}">${v < 1 ? "" : "+"}${pct(v - 1)}</span>` : "–"; }, sort: (r) => I(r).cur_vs_market ?? 9 },
};

function renderTables() {
  const f = $("#search").value.trim().toLowerCase();
  const cls = $("#cls-filter").value;
  const match = (r) => !f || I(r).name.toLowerCase().includes(f) || String(I(r).id) === f;
  const sh = SUMMARY.sales_hours ?? SUMMARY.hours_of_data;
  const waiting = sh < 12 ? `Salgstallene samles stadig med den nye metode (${sh} af 12 timer). Anbefalinger kommer efter ca. 12 timer og bliver bedre efter en uge.` : null;
  const deals = SUMMARY.deals.filter(match), sells = SUMMARY.sells.filter(match), flips = SUMMARY.flips.filter(match);
  const all = SUMMARY.items.map((it) => ({ key: it.key })).filter((r) => match(r) && (!cls || I(r).cls === cls));
  $("#n-deals").textContent = deals.length || ""; $("#n-sells").textContent = sells.length || "";
  $("#n-flips").textContent = flips.length || ""; $("#n-all").textContent = all.length ? num(all.length) : "";
  table($("#t-deals"), [col.name, col.cur, col.buy, col.market,
    { key: "pu", label: "Fortjeneste/stk.", cls: "good", fmt: (r) => money(r.profit_unit), sort: (r) => r.profit_unit },
    { key: "n", label: "Køb antal", fmt: (r) => `${num(r.suggest_qty)} <span class="muted">af ${num(r.qty_cheap)}</span>`, sort: (r) => r.suggest_qty },
    { key: "pt", label: "Fortjeneste i alt", fmt: (r) => money(r.profit_total), sort: (r) => r.profit_total },
    { key: "roi", label: "Afkast", fmt: (r) => `<span class="pill good">${pct(r.roi)}</span>`, sort: (r) => r.roi },
    { key: "to", label: "Sælg til", fmt: (r) => sellTo(r.sell_to), sort: (r) => r.sell_to || "" }, col.sold,
    { key: "days", label: "Salgstid", fmt: (r) => r.sell_to === "vendor" ? '<span class="muted">straks</span>' : r.sell_to === "disenchant" ? '<span class="muted">materialer</span>' : days(r.days), sort: (r) => r.days ?? 0 }],
    deals, waiting || "Ingen gode køb lige nu. Kig igen om lidt.");
  table($("#t-sells"), [col.name, col.cur, col.sell, col.market,
    { key: "pr", label: "Over normal", fmt: (r) => `<span class="pill good">+${pct(r.premium)}</span>`, sort: (r) => r.premium }, col.sold, col.qty],
    sells, waiting || "Ingen varer er dyre lige nu.");
  table($("#t-flips"), [col.name, col.buy, col.sell,
    { key: "sp", label: "Margin/stk.", cls: "good", fmt: (r) => money(r.spread), sort: (r) => r.spread },
    col.sold, col.supply, col.cur, col.vs, col.bestH],
    flips, waiting || "Ingen kandidater endnu.");
  renderCrafts(match);
  renderDisenchant(match);
  table($("#t-all"), [col.name, col.cur, col.market, col.buy, col.sell, col.vendor, col.vs, col.sold, col.supply, col.gold, col.qty],
    all, "Ingen varer fundet.");
}

// ---------- crafting ----------
function chosenProfs() {
  try { return JSON.parse(localStorage.getItem("profs") || "null"); } catch (e) { return null; }
}
function renderProfFilter() {
  const profs = [...new Set((SUMMARY.crafts || []).map((c) => c.skill))].sort();
  const chosen = chosenProfs();
  $("#prof-filter").innerHTML = profs.length ? profs.map((p) =>
    `<label><input type="checkbox" value="${esc(p)}" ${!chosen || chosen.includes(p) ? "checked" : ""}> ${esc(p)}</label>`).join("")
    + `<label>Mit niveau højst <input id="prof-level" type="number" min="1" max="300" placeholder="alle" value="${esc(localStorage.getItem("proflevel") || "")}"></label>`
    + '<span class="muted">Dit valg gemmes i browseren</span>' : '<span class="muted">Ingen opskrifter endnu.</span>';
  $("#prof-filter").querySelectorAll("input").forEach((cb) => cb.onchange = () => {
    localStorage.setItem("profs", JSON.stringify([...$("#prof-filter").querySelectorAll("input:checked")].map((x) => x.value)));
    renderTables();
  });
  const lvl = $("#prof-level");
  if (lvl) lvl.oninput = () => { localStorage.setItem("proflevel", lvl.value); renderTables(); };
}
const SRC = { T: "Træner", V: "Opskrift fra forhandler", D: "Opskrift fra drop", Q: "Quest" };
const srcText = (s) => [...new Set((s || "").split(""))].map((c) => SRC[c]).filter(Boolean).join(" / ");
function renderCrafts(match) {
  const chosen = chosenProfs();
  const f = $("#search").value.trim().toLowerCase();
  const maxLvl = parseInt(localStorage.getItem("proflevel") || "", 10);
  const rows = (SUMMARY.crafts || []).filter((c) => (!chosen || chosen.includes(c.skill)) && ITEMS[c.key] &&
    (!maxLvl || !c.learn || c.learn <= maxLvl) &&
    (match(c) || (f && c.mats.some(([id]) => matInfo(id).name.toLowerCase().includes(f)))));
  $("#n-crafts").textContent = rows.length || "";
  table($("#t-crafts"), [col.name,
    { key: "lv", label: "Fag og niveau", fmt: (r) => `<b>${esc(r.skill)}${r.learn ? ` ${r.learn}` : ""}</b>${r.src ? `<br><span class="muted">${esc(srcText(r.src))}</span>` : ""}${r.cooldown ? '<br><span class="pill vendor" title="Kan kun craftes cirka én gang om dagen">Cooldown</span>' : ""}`, sort: (r) => r.learn ?? 0 },
    { key: "m", label: "Materialer", fmt: (r) => matsHtml(r.mats), sort: (r) => r.mats.length },
    { key: "c", label: "Materialepris", fmt: (r) => money(r.cost), sort: (r) => r.cost },
    { key: "v", label: "Salgsværdi", fmt: (r) => money(r.value) + (r.n !== 1 ? ` <span class="muted">(${num(r.n, 1)} stk.)</span>` : ""), sort: (r) => r.value },
    { key: "p", label: "Fortjeneste/craft", cls: "good", fmt: (r) => money(r.profit), sort: (r) => r.profit },
    { key: "r", label: "Afkast", fmt: (r) => `<span class="pill good">${pct(r.roi)}</span>`, sort: (r) => r.roi },
    col.sold, col.supply,
    { key: "pd", label: "Fortjeneste/dag", fmt: (r) => money(r.profit_day), sort: (r) => r.profit_day }],
    rows, SUMMARY.crafts?.length ? "Ingen rentable opskrifter for de valgte fag." : "Opskrifterne hentes stadig fra Wowhead. Kig igen om en time eller to.", "pd");
}

function deMatsHtml(mats) {
  return `<span class="mats">${mats.map(([id, lo, hi, chance, price]) => {
    const m = matInfo(id), sold = ITEMS[String(id)]?.sold_per_day;
    const title = `${price ? money(price, false) + " pr. stk." : "ingen AH-pris"}${sold != null ? `, sælger ${num(sold, 1)}/dag` : ""}`;
    return `<span class="mat"${ITEMS[String(id)] ? ` data-tip="${id}"` : ""} title="${esc(title)}">${iconHtml(m)}<span class="n">${lo === hi ? lo : `${lo}-${hi}`}×</span><span class="q${m.quality ?? 1}">${esc(m.name)}</span> <span class="muted">${num(chance * 100, 1)} %</span></span>`;
  }).join("")}</span>`;
}
function renderDisenchant(match) {
  const onlyLiquid = $("#de-liquid")?.checked ?? true;
  const skill = parseInt($("#de-skill")?.value || localStorage.getItem("deskill") || "", 10);
  const rows = (SUMMARY.de_buys || []).filter((r) => ITEMS[r.key] && match(r) && (!onlyLiquid || r.mats_ok)
    && (!skill || !r.skill || r.skill <= skill));
  $("#n-de").textContent = rows.length || "";
  // How many of each material the whole list would give, against what sells a day.
  const total = {};
  for (const r of rows) for (const [id, lo, hi, chance] of r.mats) total[id] = (total[id] || 0) + r.suggest_qty * chance * (lo + hi) / 2;
  const flood = Object.entries(total).filter(([, n]) => n >= 1).sort((a, b) => b[1] - a[1]).map(([id, n]) => {
    const m = matInfo(id), sold = ITEMS[id]?.sold_per_day;
    const days = sold ? n / sold : null;
    return `<span class="mat">${iconHtml(m)}<span class="q${m.quality ?? 1}">${esc(m.name)}</span> ca. ${num(n)} stk.${sold ? ` <span class="${days > 2 ? "loss" : "muted"}">(${num(days, 1)} dages salg)</span>` : ""}</span>`;
  });
  $("#de-total").innerHTML = flood.length ? `<b>Køber du hele listen, får du</b> <span class="mats">${flood.join("")}</span>` : "";
  table($("#t-de"), [col.name, col.cur,
    { key: "sk", label: "Kræver", fmt: (r) => r.skill ? `<span class="muted">Ench.</span> ${r.skill}` : "–", sort: (r) => r.skill ?? 0 },
    { key: "dv", label: "Disenchant giver", fmt: (r) => money(r.de_value), sort: (r) => r.de_value },
    { key: "lim", label: "Betal højst", fmt: (r) => money(r.limit), sort: (r) => r.limit },
    { key: "n", label: "Køb antal", fmt: (r) => `${num(r.suggest_qty)} <span class="muted">af ${num(r.qty_cheap)}</span>`, sort: (r) => r.suggest_qty },
    { key: "c", label: "Pris i alt", fmt: (r) => money(r.cost), sort: (r) => r.cost },
    { key: "pu", label: "Fortjeneste/stk.", cls: "good", fmt: (r) => money(r.profit_unit), sort: (r) => r.profit_unit },
    { key: "pt", label: "Fortjeneste i alt", cls: "good", fmt: (r) => money(r.profit_total), sort: (r) => r.profit_total },
    { key: "roi", label: "Afkast", fmt: (r) => `<span class="pill good">${pct(r.roi)}</span>`, sort: (r) => r.roi },
    { key: "m", label: "Materialer (chance)", fmt: (r) => deMatsHtml(r.mats) + (r.mats_ok ? "" : '<br><span class="pill bad">Materialerne sælger langsomt</span>'), sort: (r) => r.mats.length }],
    rows, SUMMARY.de_buys ? "Ingen items er billige nok til at disenchante med fortjeneste lige nu. Kig igen om lidt." : "Disenchant-listen kommer ved næste opdatering.", "pt");
}

// ---------- recipe search (every recipe, profit or loss) ----------
let recipeLoad = null;
function loadRecipes() {
  if (!recipeLoad) recipeLoad = fetch(`data/recipes.json`).then((r) => r.json()).then((d) => { RECIPES = d; }).catch(() => { RECIPES = { recipes: [], items: {} }; });
  return recipeLoad;
}
const signedMoney = (c) => c == null ? '<span class="muted">–</span>' : c < 0 ? `<span class="loss">−${money(-c)}</span>` : `<span class="good">${money(c)}</span>`;
function productCell(r) {
  if (ITEMS[r.key]) return nameCell(ITEMS[r.key]);
  const m = matInfo(r.key);
  return `<span class="item">${iconHtml(m)}<span class="iname q${m.quality ?? 1}">${esc(m.name)}</span></span>`;
}
async function renderRecipeSearch() {
  const q = $("#recipe-q").value.trim().toLowerCase();
  $("#recipe-wrap").hidden = q.length < 2;
  if (q.length < 2) return;
  await loadRecipes();
  if ($("#recipe-q").value.trim().toLowerCase() !== q) return;  // typed on meanwhile
  const rows = RECIPES.recipes.filter((c) => matInfo(c.key).name.toLowerCase().includes(q)
    || c.mats.some(([id]) => matInfo(id).name.toLowerCase().includes(q)));
  const why = (r) => r.missing?.length ? `Mangler pris på ${r.missing.map((id) => esc(matInfo(id).name)).join(", ")}`
    : r.value == null ? "Varen er ikke på AH og kan ikke sælges til forhandler" : "";
  table($("#t-recipes"), [
    { key: "name", label: "Vare", fmt: productCell, sort: (r) => matInfo(r.key).name },
    { key: "lv", label: "Fag og niveau", fmt: (r) => `<b>${esc(r.skill)}${r.learn ? ` ${r.learn}` : ""}</b>${r.src ? `<br><span class="muted">${esc(srcText(r.src))}</span>` : ""}${r.cooldown ? '<br><span class="pill vendor">Cooldown</span>' : ""}`, sort: (r) => r.learn ?? 0 },
    { key: "m", label: "Materialer", fmt: (r) => matsHtml(r.mats), sort: (r) => r.mats.length },
    { key: "c", label: "Materialepris", fmt: (r) => money(r.cost), sort: (r) => r.cost ?? 0 },
    { key: "v", label: "Salgsværdi", fmt: (r) => r.value == null ? '<span class="muted">–</span>' : money(r.value) + (r.sells_to === "vendor" ? " " + sellTo("vendor") : "") + (r.n !== 1 ? ` <span class="muted">(${num(r.n, 1)} stk.)</span>` : ""), sort: (r) => r.value ?? 0 },
    { key: "p", label: "Fortjeneste / tab pr. craft", fmt: (r) => r.profit == null ? `<span class="muted">${why(r)}</span>` : signedMoney(r.profit), sort: (r) => r.profit ?? -1e12 },
    { key: "r", label: "Afkast", fmt: (r) => r.roi == null ? "–" : `<span class="pill ${r.roi >= 0 ? "good" : "loss"}">${pct(r.roi)}</span>`, sort: (r) => r.roi ?? -1e9 },
    { key: "sold", label: "Salg/dag", fmt: (r) => ITEMS[r.key] ? num(ITEMS[r.key].sold_per_day, 1) : '<span class="muted">ikke på AH</span>', sort: (r) => ITEMS[r.key]?.sold_per_day ?? -1 },
  ], rows, RECIPES.recipes.length ? "Ingen opskrift matcher søgningen." : "Opskrifterne er ikke hentet endnu.", "p");
}

// ---------- chart tooltip ----------
const tip = $("#tooltip");
function place(el, evt) {
  const w = el.offsetWidth, h = el.offsetHeight;
  let x = evt.clientX + 16, y = evt.clientY + 16;
  if (x + w > innerWidth - 8) x = evt.clientX - w - 16;
  if (y + h > innerHeight - 8) y = Math.max(8, innerHeight - h - 8);
  el.style.left = `${x}px`; el.style.top = `${y}px`;
}
function showTip(evt, html) { tip.innerHTML = html; tip.hidden = false; place(tip, evt); }
const hideTip = () => { tip.hidden = true; };

// ---------- item history (lazy, cached) ----------
function loadSeries(key) {
  const it = ITEMS[key];
  if (!it?.has_chart) return Promise.resolve(null);
  if (!SERIES[key]) SERIES[key] = fetch(`data/items/${key.replace(":", "_")}.json`).then((r) => r.json()).catch(() => null);
  return SERIES[key];
}

// ---------- in-game style item tooltip ----------
const itip = $("#itemtip");
let tipKey = null;
function sparkline(rows) {
  const pts = rows.filter((r) => r[2] !== null);
  if (pts.length < 2) return "";
  const xs = pts.map((r) => r[0]), ys = pts.map((r) => r[2]);
  const x0 = Math.min(...xs), x1 = Math.max(...xs), y0 = Math.min(...ys), y1 = Math.max(...ys);
  const W = 296, H = 42;
  const sx = (x) => ((x - x0) / (x1 - x0 || 1)) * W, sy = (y) => H - 3 - ((y - y0) / (y1 - y0 || 1)) * (H - 6);
  const d = pts.map((r, i) => `${i ? "L" : "M"}${sx(r[0]).toFixed(1)},${sy(r[2]).toFixed(1)}`).join("");
  return `<svg viewBox="0 0 ${W} ${H}" preserveAspectRatio="none"><path d="${d}" fill="none" stroke="#ffd100" stroke-width="1.5" vector-effect="non-scaling-stroke"/></svg>`;
}
function itemTipHtml(it, series) {
  const t = TIPS[it.id] || {};
  const lines = (t.tt || []).map(([l, r, kind, color]) =>
    `<div class="line ${kind}"${color ? ` style="color:${color}"` : ""}><span>${esc(l)}</span>${r ? `<span>${esc(r)}</span>` : ""}</div>`).join("");
  const sub = !t.tt && (it.cls || t.subclass) ? `<div class="line">${esc([it.cls, t.subclass].filter(Boolean).join(" · "))}</div>` : "";
  const vendor = it.vendor ? `<div class="line sell"><span>Sælges til forhandler: ${money(it.vendor)}</span></div>` : "";
  const vbuy = it.vendor_buy ? `<div class="kv"><span>Forhandler sælger den for</span><b>${money(it.vendor_buy)}</b></div>` : "";
  const hourly = series?.hourly || [];
  return `<div class="head">${iconHtml(it, true)}<div><div class="tname q${it.quality ?? 1}">${esc(it.name)}</div>${sub}${lines}${vendor}</div></div>
    <hr><div class="ah-title">Auktionshus</div>
    <div class="kv"><span>Billigste nu</span><b>${money(it.cur_min)}</b></div>
    <div class="kv"><span>Normalpris</span><b>${money(it.market)}</b></div>
    <div class="kv"><span>Køb under / sælg over</span><b>${money(it.buy_below)} / ${money(it.sell_above)}</b></div>
    <div class="kv"><span>Salg pr. dag (est.)</span><b>${num(it.sold_per_day, 1)}</b></div>
    <div class="kv"><span>Udbudt nu</span><b>${num(it.cur_qty)}${it.supply_days ? ` <span class="muted">(${days(it.supply_days)} salg)</span>` : ""}</b></div>
    ${it.best_hour ? `<div class="kv"><span>Tid på døgnet</span><b class="when">${bestText(it.best_hour, HOUR_LABELS, "kl. ")}</b></div>` : ""}
    ${it.best_day ? `<div class="kv"><span>Ugedag</span><b class="when">${bestText(it.best_day, WEEKDAYS)}</b></div>` : ""}
    ${it.de_value ? `<div class="kv"><span>Disenchant giver ca.</span><b>${money(it.de_value)}</b></div>` : ""}
    ${vbuy}${it.vendor_buy ? '<div class="warn">Kan købes hos en forhandler, så den bliver ikke anbefalet over den pris.</div>' : ""}${it.quality === 0 ? '<div class="warn">Grå vare: bliver aldrig anbefalet.</div>' : ""}
    ${series === undefined ? '<div class="loading">Henter prisgraf …</div>' : hourly.length > 1 ? `<div class="spark">${sparkline(hourly)}</div><div class="loading">Markedsværdi, seneste ${Math.round(hourly.length / 24) || 1} dage</div>` : ""}`;
}
function showItemTip(key, evt) {
  const it = ITEMS[key];
  if (!it) return;
  tipKey = key;
  itip.innerHTML = itemTipHtml(it, undefined); itip.hidden = false; place(itip, evt);
  let series;
  loadTip(it.id).then(() => { if (tipKey === key) itip.innerHTML = itemTipHtml(it, series); });
  loadSeries(key).then((s) => { series = s; if (tipKey === key) itip.innerHTML = itemTipHtml(it, s); });
}
document.addEventListener("mouseover", (e) => {
  const el = e.target.closest?.("[data-tip]");
  if (el) showItemTip(el.dataset.tip, e);
});
document.addEventListener("mousemove", (e) => { if (!itip.hidden) place(itip, e); });
document.addEventListener("mouseout", (e) => {
  const el = e.target.closest?.("[data-tip]");
  if (el && !el.contains(e.relatedTarget)) { itip.hidden = true; tipKey = null; }
});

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


// ---------- budget planner ----------
function buildPlan(budget, maxShare, minRoi) {
  const cut = SUMMARY.ah_cut ?? 0.05;
  const lots = [];
  for (const d of SUMMARY.deals) {
    const it = ITEMS[d.key];
    if (!it || !d.lots) continue;
    const net = d.sell_net ?? it.market * (1 - cut);
    for (const [unit, n] of d.lots) {
      const roi = (net - unit) / unit;
      if (roi >= minRoi) lots.push({ key: d.key, unit, n, cost: unit * n, profit: (net - unit) * n, roi, cap: d.suggest_qty, to: d.sell_to });
    }
  }
  lots.sort((a, b) => b.roi - a.roi || a.unit - b.unit);
  let left = budget;
  const per = {};
  for (const lot of lots) {
    const p = per[lot.key] ||= { key: lot.key, qty: 0, auctions: 0, cost: 0, profit: 0, maxUnit: 0, to: lot.to };
    if (lot.cost > left || p.cost + lot.cost > budget * maxShare || p.qty + lot.n > Math.max(lot.cap, 1)) continue;
    p.qty += lot.n; p.auctions += 1; p.cost += lot.cost; p.profit += lot.profit; p.maxUnit = Math.max(p.maxUnit, lot.unit);
    left -= lot.cost;
  }
  return Object.values(per).filter((p) => p.qty).sort((a, b) => b.profit - a.profit);
}

function renderPlan() {
  const gold = parseFloat($("#plan-budget").value);
  const budget = Math.round((gold || 0) * 10000);
  const maxShare = parseFloat($("#plan-share").value), minRoi = parseFloat($("#plan-roi").value);
  localStorage.setItem("plan", JSON.stringify({ gold: $("#plan-budget").value, share: $("#plan-share").value, roi: $("#plan-roi").value }));
  const plan = budget ? buildPlan(budget, maxShare, minRoi) : [];
  const spent = plan.reduce((a, p) => a + p.cost, 0), profit = plan.reduce((a, p) => a + p.profit, 0);
  $("#plan-kpis").innerHTML = budget ? [
    ["Køb for", money(spent), `${pct(spent / budget)} af beløbet`],
    ["Forventet salg", money(spent + profit), "efter AH-gebyr"],
    ["Forventet fortjeneste", `<span class="good">${money(profit)}</span>`, spent ? `${pct(profit / spent)} afkast` : ""],
    ["Varer", num(plan.length), `${num(plan.reduce((a, p) => a + p.auctions, 0))} auktioner`],
  ].map(([l, v, n]) => `<div class="kpi"><div class="label">${l}</div><div class="value">${v}</div><div class="note">${n}</div></div>`).join("") : "";
  const empty = !budget ? "Skriv et beløb i guld ovenfor."
    : (SUMMARY.sales_hours ?? SUMMARY.hours_of_data) < 12 ? `Salgstallene samles stadig (${SUMMARY.sales_hours ?? SUMMARY.hours_of_data} af 12 timer). Anbefalinger kommer efter ca. 12 timer.`
    : !SUMMARY.deals.length ? "Ingen varer er billige nok lige nu. Kig igen om lidt."
    : "Ingen køb passer til beløbet og afkastet. Prøv et større beløb eller et lavere afkast.";
  table($("#t-plan"), [col.name,
    { key: "q", label: "Køb", fmt: (r) => `${num(r.qty)} stk. <span class="muted">(${num(r.auctions)} auk.)</span>`, sort: (r) => r.qty },
    { key: "mu", label: "Betal højst pr. stk.", fmt: (r) => money(r.maxUnit), sort: (r) => r.maxUnit },
    { key: "c", label: "Pris i alt", fmt: (r) => money(r.cost), sort: (r) => r.cost },
    { key: "s", label: "Sælg til pr. stk.", fmt: (r) => r.to === "vendor" ? `${money(I(r).vendor)} ${sellTo(r.to)}` : r.to === "disenchant" ? `${money(I(r).de_value)} ${sellTo(r.to)}` : money(I(r).market), sort: (r) => I(r).market },
    { key: "p", label: "Fortjeneste", cls: "good", fmt: (r) => money(r.profit), sort: (r) => r.profit },
    { key: "r", label: "Afkast", fmt: (r) => `<span class="pill good">${pct(r.profit / r.cost)}</span>`, sort: (r) => r.profit / r.cost },
    col.sold], plan, empty);
}

// ---------- item detail drawer ----------
async function openItem(key) {
  const it = ITEMS[key];
  if (!it) return;
  itip.hidden = true;
  $("#detail").hidden = false; $("#detail-backdrop").hidden = false;
  document.body.style.overflow = "hidden";
  await loadTip(it.id);
  const t = TIPS[it.id] || {};
  $("#d-title").innerHTML = `${iconHtml(it, true)}<div><h2 class="q${it.quality ?? 1}" data-tip="${esc(key)}">${esc(it.name)}</h2>
    <div class="meta">${esc([it.cls, t.subclass, t.req ? `kræver level ${t.req}` : null].filter(Boolean).join(" · "))}
    · <a href="https://www.wowhead.com/forever/item=${it.id}${it.key.includes(":") ? `?bonus=${it.key.split(":")[1]}` : ""}" target="_blank" rel="noopener">Wowhead</a></div></div>`;
  const tiles = [
    ["Billigste nu", money(it.cur_min)], ["Normalpris", money(it.market)],
    ["Køb under", money(it.buy_below)], ["Sælg over", money(it.sell_above)],
    ["Salg pr. dag (est.)", num(it.sold_per_day, 1)], ["Omsætning pr. dag", money(it.gold_per_day)],
    ["Udbudt nu", num(it.cur_qty)], ["Udbuddet rækker", days(it.supply_days)], ["Udsving", pct(it.volatility)],
    ["Bedste tid på døgnet", bestText(it.best_hour, HOUR_LABELS, "kl. ") || '<span class="muted">ikke nok data endnu</span>'],
    ["Bedste ugedag", bestText(it.best_day, WEEKDAYS) || '<span class="muted">kræver ca. en uges data</span>'],
    ["Forhandler betaler", money(it.vendor || null)],
    ["Disenchant giver ca.", it.de_value ? money(it.de_value) + ' <span class="muted">(materialer på AH, efter gebyr)</span>' : '<span class="muted">kan ikke disenchantes</span>'],
    ["Forhandler sælger for", it.vendor_buy ? money(it.vendor_buy) : '<span class="muted">sælges ikke</span>'],
  ];
  const recipes = (SUMMARY.crafts || []).filter((c) => c.key === key);
  $("#d-crafts").innerHTML = recipes.length ? `<h3>Kan craftes med fortjeneste</h3>${recipes.map((c) =>
    `<div class="tile"><div class="label">${esc(c.skill)}${c.learn ? ` ${c.learn}` : ""}${c.src ? ` (${esc(srcText(c.src))})` : ""}: materialer for ${money(c.cost)}, fortjeneste ${money(c.profit)} pr. craft</div><div>${matsHtml(c.mats)}</div></div>`).join("")}` : "";
  $("#d-tiles").innerHTML = tiles.map(([l, v]) => `<div class="tile"><div class="label">${l}</div><div class="value">${v}</div></div>`).join("");
  current = { it, series: null, range: current?.range || "hourly" };
  drawDetail();
  current.series = await loadSeries(key);
  if (current?.it === it) drawDetail();
}
function closeItem() {
  $("#detail").hidden = true; $("#detail-backdrop").hidden = true; document.body.style.overflow = ""; current = null;
}

const relFmt = (v) => `${Math.round(v * 100)} %`;
const colorize = (vals) => Object.fromEntries(vals.map((v, i) => [i, v !== null && v < 1 ? "var(--good)" : "var(--critical)"]));

function drawDetail() {
  if (!current) return;
  const { it, series, range } = current;
  document.querySelectorAll("#d-range button").forEach((b) => b.classList.toggle("active", b.dataset.range === range));
  document.querySelectorAll("#detail .legend").forEach((l) => l.remove());
  const rows = series ? series[range] : [];
  const xOf = range === "hourly" ? (r) => r[0] : (r) => Date.parse(r[0] + "T12:00:00Z") / 1000;
  const xFmt = (x, long) => long ? (range === "hourly" ? dt(x) : new Date(x * 1000).toLocaleDateString("da-DK", { weekday: "short", day: "numeric", month: "short" }))
    : new Date(x * 1000).toLocaleDateString("da-DK", { day: "numeric", month: "short" });
  lineChart($("#c-price"), [
    { name: "Billigste", color: "var(--series-1)", pts: rows.map((r) => [xOf(r), r[1]]) },
    { name: "Markedsværdi (billigste 15-30 %)", color: "var(--series-2)", pts: rows.map((r) => [xOf(r), r[2]]) },
  ], [
    { name: "Køb under", color: "var(--good)", value: it.buy_below },
    { name: "Sælg over", color: "var(--critical)", value: it.sell_above },
  ], { xFmt, yFmt: shortMoney, tipFmt: (v) => money(v, false) });
  lineChart($("#c-qty"), [{ name: "Antal udbudt", color: "var(--series-1)", pts: rows.map((r) => [xOf(r), r[4]]) }], [],
    { xFmt, yFmt: (v) => num(v), tipFmt: (v) => num(v), yZero: true });
  const wd = series?.weekday || Array(7).fill(null), hr = series?.hour || Array(24).fill(null);
  barChart($("#c-item-wd"), WEEKDAYS, wd, { fmt: relFmt, tipFmt: relFmt, baseline: 1, highlight: colorize(wd) });
  barChart($("#c-item-h"), HOURS, hr, { fmt: relFmt, tipFmt: relFmt, baseline: 1, highlight: colorize(hr) });
}

function drawPatterns() {
  const p = SUMMARY.market_pattern;
  barChart($("#c-wd-price"), WEEKDAYS, p.weekday_price, { fmt: relFmt, tipFmt: (v) => `${relFmt(v)} af normalpris`, baseline: 1, highlight: colorize(p.weekday_price) });
  barChart($("#c-h-price"), HOURS, p.hour_price, { fmt: relFmt, tipFmt: (v) => `${relFmt(v)} af normalpris`, baseline: 1, highlight: colorize(p.hour_price) });
  const nz = (a) => a.map((v) => (v ? v : null));
  barChart($("#c-wd-sold"), WEEKDAYS, nz(p.weekday_sold), { fmt: shortMoney, tipFmt: (v) => money(v, false) });
  barChart($("#c-h-sold"), HOURS, nz(p.hour_sold), { fmt: shortMoney, tipFmt: (v) => money(v, false) });
}

function renderKpis() {
  const s = SUMMARY;
  const turnover = s.items.reduce((a, it) => a + (it.gold_per_day || 0), 0);
  const k = [
    ["Seneste scanning", ago(s.last_snapshot), s.last_snapshot ? new Date(s.last_snapshot).toLocaleString("da-DK", { weekday: "short", hour: "2-digit", minute: "2-digit" }) : ""],
    ["Auktioner", num(s.auctions), `${num(s.items.length)} varer`],
    ["Omsætning pr. dag", money(turnover), "estimeret, hele huset"],
    ["Historik", `${num(s.hours_of_data)} scanninger`, s.first_snapshot ? `siden ${new Date(s.first_snapshot).toLocaleDateString("da-DK", { day: "numeric", month: "short" })}` : ""],
  ];
  $("#kpis").innerHTML = k.map(([l, v, n]) => `<div class="kpi"><div class="label">${l}</div><div class="value">${v}</div><div class="note">${n}</div></div>`).join("");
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
  const house = SUMMARY.ruleset ? `${SUMMARY.ruleset} · ${SUMMARY.faction[0].toUpperCase()}${SUMMARY.faction.slice(1)}` : SUMMARY.faction;
  $("#meta").textContent = `WoW Forever · ${SUMMARY.region.toUpperCase()} · ${house}`;
  const classes = [...new Set(SUMMARY.items.map((it) => it.cls).filter(Boolean))].sort();
  $("#cls-filter").innerHTML += classes.map((c) => `<option>${esc(c)}</option>`).join("");
  renderKpis();
  renderProfFilter();
  $("#recipe-q").addEventListener("input", renderRecipeSearch);
  renderTables();
  try {
    const saved = JSON.parse(localStorage.getItem("plan") || "{}");
    if (saved.gold) $("#plan-budget").value = saved.gold;
    if (saved.share) $("#plan-share").value = saved.share;
    if (saved.roi) $("#plan-roi").value = saved.roi;
  } catch (e) { /* ignore */ }
  renderPlan();
  ["#plan-budget", "#plan-share", "#plan-roi"].forEach((id) => $(id).addEventListener("input", renderPlan));
  $("#search").addEventListener("input", () => {
    renderTables();
    const active = document.querySelector(".tabs button.active").dataset.tab;
    const count = { deals: "#n-deals", sells: "#n-sells", flips: "#n-flips", crafts: "#n-crafts", de: "#n-de" }[active];
    if ($("#search").value.trim() && (active === "patterns" || (count && !$(count).textContent))) {
      document.querySelector('.tabs button[data-tab="all"]').click();
    }
  });
  $("#cls-filter").addEventListener("change", renderTables);
  $("#de-liquid").addEventListener("change", renderTables);
  $("#de-skill").value = localStorage.getItem("deskill") || "";
  $("#de-skill").addEventListener("input", () => { localStorage.setItem("deskill", $("#de-skill").value); renderTables(); });
  document.querySelectorAll(".tabs button").forEach((b) => b.onclick = () => {
    document.querySelectorAll(".tabs button").forEach((x) => x.classList.toggle("active", x === b));
    document.querySelectorAll(".panel").forEach((p) => p.classList.toggle("active", p.id === `panel-${b.dataset.tab}`));
    if (b.dataset.tab === "patterns") drawPatterns();
  });
  document.querySelectorAll("#d-range button").forEach((b) => b.onclick = () => { current.range = b.dataset.range; drawDetail(); });
  $("#d-close").onclick = closeItem;
  $("#detail-backdrop").onclick = closeItem;
  addEventListener("keydown", (e) => { if (e.key === "Escape") closeItem(); });
  let t; addEventListener("resize", () => { clearTimeout(t); t = setTimeout(() => { if ($("#panel-patterns").classList.contains("active")) drawPatterns(); drawDetail(); }, 150); });
  setInterval(renderKpis, 60000);
}
boot();
