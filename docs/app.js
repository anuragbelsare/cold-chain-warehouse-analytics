/* Cold-chain dashboard: reads data/dashboard.json (exported from the SQL Server views)
   and filters everything client-side. No build step. The figures are computed exactly as before;
   only the presentation (dark control-tower theme, KPI sparklines, reveal on scroll) is new. */
(async function () {
  "use strict";
  const reduce = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
  const charts = {};

  /* Reveal cards on scroll and replay their chart animation when they come into view. */
  const io = !reduce && "IntersectionObserver" in window ? new IntersectionObserver(entries => entries.forEach(e => {
    if (!e.isIntersecting) return;
    e.target.classList.add("in");
    io.unobserve(e.target);
    e.target.querySelectorAll("canvas").forEach(cv => { const c = charts[cv.id]; if (c) { c.reset(); c.update(); } });
  }), { threshold: 0.12, rootMargin: "0px 0px -40px 0px" }) : null;
  document.querySelectorAll(".reveal").forEach(r => (io ? io.observe(r) : r.classList.add("in")));

  const D = await fetch("data/dashboard.json").then(r => r.json());

  const ZONES = { FRZ: "Frozen", CHL: "Chilled", AMB: "Ambient" };
  const RULES = {
    DOCK_IN_MISSING: "Dock-in missing", DOCK_OUT_MISSING: "Dock-out missing",
    GATE_OUT_BEFORE_DOCK_OUT: "Gate-out before dock-out", POSTED_AFTER_GATE_OUT: "Posted after gate-out",
    NOT_POSTED: "Document not posted", GATE_IN_BACKDATED: "Backdated gate entry",
    VEHICLE_OVERLAP: "Vehicle in two sites", LONG_TURNAROUND: "Long turnaround",
    DUPLICATE_PAYMENT: "Duplicate payment", OVERPAID: "Overpaid invoice"
  };
  const BUCKETS = ["Not yet due", "1-30 days", "31-60 days", "61-90 days", "Over 90 days"];
  const whRegion = Object.fromEntries(D.warehouses.map(w => [w[0], w[2]]));
  const whCity = Object.fromEntries(D.warehouses.map(w => [w[0], w[1]]));
  const fyOf = m => (m >= "2025-04" ? "FY2025-26" : "FY2024-25");
  const monthLabel = m => new Date(m + "-01T00:00:00").toLocaleString("en-GB", { month: "short", year: "2-digit" });

  const inr = new Intl.NumberFormat("en-IN", { maximumFractionDigits: 0 });
  const lakh = v => v / 1e5, crore = v => v / 1e7;
  const fmtCr = v => "₹" + crore(v).toFixed(2) + " Cr";
  const fmtL = v => inr.format(Math.round(lakh(v)));
  const pct = (v, d = 1) => (v * 100).toFixed(d) + "%";

  /* ---------- theme ---------- */
  const C = {
    blue: "#5aa2ff", green: "#34d399", amber: "#fbbf24", orange: "#fb923c", red: "#f87171", violet: "#a78bfa", teal: "#2dd4bf",
    ink: "#e8eef7", ink2: "#a9b8cc", ink3: "#8b9bb2", grid: "rgba(148, 163, 184, .10)", axis: "rgba(148, 163, 184, .22)",
    ref: "rgba(203, 213, 225, .55)", gap: "#0d1627", tip: "#16243a"
  };
  const AGE_COLORS = [C.green, C.blue, C.amber, C.orange, C.red];
  const SEV_COLORS = { High: C.red, Medium: C.amber, Low: C.blue };
  Chart.defaults.font.family = getComputedStyle(document.body).fontFamily;
  Chart.defaults.font.size = 11.5;
  Chart.defaults.color = C.ink3;

  /* ---------- filters ---------- */
  const el = id => document.getElementById(id);
  const F = { fy: "All", region: "All", wh: "All", zone: "All" };
  function fillSelect(sel, items, value) {
    sel.innerHTML = items.map(([v, t]) => `<option value="${v}">${t}</option>`).join("");
    sel.value = value;
  }
  function refreshWarehouseOptions() {
    const list = D.warehouses.filter(w => F.region === "All" || w[2] === F.region);
    if (!list.some(w => w[0] === F.wh)) F.wh = "All";
    fillSelect(el("f-wh"), [["All", "All warehouses"], ...list.map(w => [w[0], `${w[1]} (${w[0]})`])], F.wh);
  }
  fillSelect(el("f-fy"), [["All", "Both years"], ["FY2024-25", "FY2024-25"], ["FY2025-26", "FY2025-26"]], F.fy);
  fillSelect(el("f-region"), [["All", "All regions"], ...["North", "South", "East", "West"].map(r => [r, r])], F.region);
  fillSelect(el("f-zone"), [["All", "All zones"], ...Object.entries(ZONES)], F.zone);
  refreshWarehouseOptions();
  el("asof").textContent = "as of " + new Date(D.as_of).toLocaleDateString("en-GB", { day: "2-digit", month: "short", year: "numeric" });
  ["fy", "region", "wh", "zone"].forEach(k => el("f-" + k).addEventListener("change", e => {
    F[k] = e.target.value;
    if (k === "region") refreshWarehouseOptions();
    render();
  }));
  el("f-reset").addEventListener("click", () => {
    Object.assign(F, { fy: "All", region: "All", wh: "All", zone: "All" });
    ["fy", "region", "zone"].forEach(k => (el("f-" + k).value = "All"));
    refreshWarehouseOptions();
    render();
  });

  const okFy = m => F.fy === "All" || fyOf(m) === F.fy;
  const okWh = w => (F.region === "All" || whRegion[w] === F.region) && (F.wh === "All" || w === F.wh);
  const okRegion = w => F.region === "All" || whRegion[w] === F.region;
  const sum = (a, f) => a.reduce((s, x) => s + f(x), 0);
  const groupSum = (rows, keyF, valF) => rows.reduce((m, r) => (m.set(keyF(r), (m.get(keyF(r)) || 0) + valF(r)), m), new Map());

  /* ---------- chart plumbing ---------- */
  let first = true;
  function draw(id, config) {
    if (charts[id]) charts[id].destroy();
    config.options.animation = reduce ? false : { duration: first ? 900 : 300, easing: "easeOutCubic" };
    config.plugins = [glow];
    charts[id] = new Chart(el(id), config);
  }
  /* soft glow under line series */
  const glow = {
    id: "glow",
    beforeDatasetDraw(chart, args) { const g = chart.data.datasets[args.index].glow; if (!g) return; chart.ctx.save(); chart.ctx.shadowColor = g; chart.ctx.shadowBlur = 12; },
    afterDatasetDraw(chart, args) { if (chart.data.datasets[args.index].glow) chart.ctx.restore(); }
  };
  /* gradient that runs across the plot area (bottom to top, or left to right for horizontal bars) */
  const grad = (from, to, horizontal = false) => ctx => {
    const { chart } = ctx, a = chart.chartArea;
    if (!a) return to;
    const g = horizontal ? chart.ctx.createLinearGradient(a.left, 0, a.right, 0) : chart.ctx.createLinearGradient(0, a.bottom, 0, a.top);
    g.addColorStop(0, from); g.addColorStop(1, to);
    return g;
  };
  function baseOptions({ yFmt, xFmt, horizontal = false, stacked = false, legend = false } = {}) {
    const grid = { color: C.grid, drawTicks: false };
    const ticks = { color: C.ink3, padding: 8 };
    const valueAxis = { grid, border: { display: false }, ticks: { ...ticks, callback: v => (yFmt ? yFmt(v) : v) }, stacked, beginAtZero: true };
    const catAxis = { grid: { display: false }, border: { color: C.axis }, ticks: { ...ticks, color: C.ink2, autoSkip: true, maxRotation: 0 }, stacked };
    return {
      responsive: true, maintainAspectRatio: false, indexAxis: horizontal ? "y" : "x",
      interaction: { mode: horizontal ? "nearest" : "index", intersect: false, axis: horizontal ? "y" : "x" },
      plugins: {
        legend: { display: legend, position: "top", align: "end",
                  labels: { color: C.ink2, boxWidth: 10, boxHeight: 10, useBorderRadius: true, borderRadius: 3, padding: 14 } },
        tooltip: { backgroundColor: C.tip, titleColor: C.ink, bodyColor: C.ink2, borderColor: "rgba(148, 163, 184, .28)", borderWidth: 1,
                   padding: 11, boxPadding: 5, cornerRadius: 10, usePointStyle: true, titleFont: { weight: "700" },
                   callbacks: { label: c => ` ${c.dataset.label}: ${xFmt ? xFmt(c.parsed[horizontal ? "x" : "y"]) : c.formattedValue}` } }
      },
      scales: horizontal ? { x: valueAxis, y: catAxis } : { x: catAxis, y: valueAxis }
    };
  }
  const bar = (label, data, color, extra = {}) => ({ label, data, backgroundColor: color, borderColor: C.gap, borderWidth: { top: 0, right: 0, bottom: 0, left: 0 },
    borderRadius: 6, borderSkipped: "start", maxBarThickness: 26, hoverBackgroundColor: color, ...extra });
  const line = (label, data, color, fillFrom, fillTo) => ({ label, data, borderColor: color, backgroundColor: grad(fillFrom, fillTo), fill: "start",
    borderWidth: 2.25, cubicInterpolationMode: "monotone", pointRadius: 0, pointHoverRadius: 5, pointHoverBackgroundColor: color,
    pointHoverBorderColor: "#060b16", pointHoverBorderWidth: 2, glow: color + "99" });
  function table(id, head, rows, numCols = []) {
    el(id).innerHTML = `<table><thead><tr>${head.map((h, i) => `<th class="${numCols.includes(i) ? "num" : ""}">${h}</th>`).join("")}</tr></thead>
      <tbody>${rows.map(r => `<tr>${r.map((c, i) => `<td class="${numCols.includes(i) ? "num" : ""}">${c}</td>`).join("")}</tr>`).join("")}</tbody></table>`;
  }
  /* tiny trend line for a KPI tile */
  function spark(vals) {
    const v = vals.filter(Number.isFinite);
    if (v.length < 2) return "";
    const lo = Math.min(...v), hi = Math.max(...v), pad = (hi - lo) * 0.15 || 1;
    const pts = vals.map((x, i) => [i / (vals.length - 1) * 100, 28 - ((x - lo + pad) / (hi - lo + 2 * pad)) * 26]);
    const d = pts.map((p, i) => (i ? "L" : "M") + p[0].toFixed(2) + "," + p[1].toFixed(2)).join("");
    return `<svg class="spark" viewBox="0 0 100 30" preserveAspectRatio="none" aria-hidden="true"><path class="sa" d="${d}L100,30L0,30Z"/><path class="sl" d="${d}"/></svg>`;
  }

  /* ---------- render ---------- */
  function render() {
    if (!first) el("kpis").classList.add("updated");
    const util = D.utilisation.filter(r => okFy(r[0]) && okWh(r[2]) && (F.zone === "All" || r[4] === F.zone));
    const utilAllZones = D.utilisation.filter(r => okFy(r[0]) && okWh(r[2]));
    const thr = D.throughput.filter(r => okFy(r[0]) && okWh(r[1]));
    const rev = D.revenue.filter(r => okFy(r[0]) && okWh(r[1]));
    const ar = D.ar.filter(r => okWh(r[3]));
    const exc = D.exceptions.filter(r => okFy(r[0]) && okWh(r[4]));
    const capDays = r => r[5] * r[7];

    /* Monthly series shared by the KPI sparklines and the charts */
    const months = [...new Set(util.map(r => r[0]))].sort();
    const pd = groupSum(util, r => r[0], r => r[6]), cd = groupSum(util, r => r[0], capDays);
    const trend = months.map(m => pd.get(m) / cd.get(m));
    const em = groupSum(exc.filter(r => r[3] === "High" && r[1] !== "DUPLICATE_PAYMENT"), r => r[0], r => r[5]);
    const mm = groupSum(thr, r => r[0], r => r[3]);
    const rm2 = [...mm.keys()].sort();
    const rate = rm2.map(m => (em.get(m) || 0) / mm.get(m) * 1000);
    const ab = groupSum(ar, r => r[6], r => r[4]);

    /* KPIs */
    const utilRate = sum(util, r => r[6]) / sum(util, capDays);
    const zoneDays95 = sum(util, r => r[8]);
    const pallets = sum(thr, r => r[4]), moves = sum(thr, r => r[3]);
    const turnaround = sum(thr, r => r[5] * r[3]) / moves;
    const storage = sum(rev, r => r[3]), handling = sum(rev, r => r[4]);
    const perPalletDay = storage / sum(utilAllZones, r => r[6]);
    const arTotal = sum(ar, r => r[4]), ar90 = sum(ar.filter(r => r[6] === "Over 90 days"), r => r[4]);
    const high = sum(exc.filter(r => r[3] === "High" && !["DUPLICATE_PAYMENT"].includes(r[1])), r => r[5]);

    const tm = [...new Set(thr.map(r => r[0]))].sort();
    const palletsM = groupSum(thr, r => r[0], r => r[4]);
    const turnW = groupSum(thr, r => r[0], r => r[5] * r[3]);
    const revM = groupSum(rev, r => r[0], r => r[3] + r[4]), stM = groupSum(rev, r => r[0], r => r[3]);
    const occM = groupSum(utilAllZones, r => r[0], r => r[6]);
    const revMonths = [...revM.keys()].sort();
    const ageShort = ["Not due", "1-30", "31-60", "61-90", "90+"];
    const age = arTotal ? `<div class="agebar" aria-hidden="true">${BUCKETS.map((b, i) => `<i style="flex:${(ab.get(b) || 0) / arTotal};background:${AGE_COLORS[i]}" title="${b}: ${pct((ab.get(b) || 0) / arTotal, 0)}"></i>`).join("")}</div>
      <div class="agelegend" aria-hidden="true">${ageShort.map((b, i) => `<span style="--c:${AGE_COLORS[i]}">${b}</span>`).join("")}</div>` : "";

    const kpis = [
      { c: "blue", ic: "gauge", l: "Space utilisation", v: pct(utilRate), d: `${inr.format(zoneDays95)} zone-days at 95%+ full`, s: trend },
      { c: "green", ic: "box", l: "Pallets handled", v: inr.format(pallets), d: `${inr.format(moves)} vehicle movements`, s: tm.map(m => palletsM.get(m)) },
      { c: "teal", ic: "rupee", l: "Billed revenue", v: fmtCr(storage + handling), d: `${pct(storage / (storage + handling), 0)} storage, rest handling`, s: revMonths.map(m => revM.get(m)) },
      { c: "violet", ic: "db", l: "Storage revenue per pallet-day", v: "₹" + perPalletDay.toFixed(1), d: "all temperature zones", s: revMonths.map(m => stM.get(m) / occM.get(m)) },
      { c: "amber", ic: "wallet", l: "Open receivables", v: fmtCr(arTotal), d: `${pct(ar90 / arTotal || 0, 0)} over 90 days past due`, extra: age },
      { c: "pink", ic: "clock", l: "Avg vehicle turnaround", v: `${Math.floor(turnaround / 60)} h ${Math.round(turnaround % 60)} min`, d: "gate-in to gate-out", s: tm.map(m => turnW.get(m) / mm.get(m)) },
      { c: "red", ic: "alert", l: "High-severity exceptions", v: `${(high / moves * 1000).toFixed(1)}<small> / 1,000</small>`, d: `${inr.format(high)} movements flagged`, s: rate }
    ];
    el("kpis").innerHTML = kpis.map(k => `<div class="kpi c-${k.c}">
      <div class="kpi-top"><span class="kpi-ic"><svg class="ic" aria-hidden="true"><use href="#i-${k.ic}"/></svg></span><span class="kpi-label">${k.l}</span></div>
      <div class="kpi-value">${k.v}</div><div class="kpi-detail">${k.d}</div>${k.s ? spark(k.s) : ""}${k.extra || ""}</div>`).join("");

    /* Utilisation trend */
    const o1 = baseOptions({ yFmt: v => pct(v, 0), xFmt: v => pct(v), legend: true });
    o1.plugins.legend.labels.usePointStyle = true; o1.plugins.legend.labels.pointStyle = "line";
    o1.scales.y.beginAtZero = false; o1.scales.y.suggestedMin = 0.4; o1.scales.y.suggestedMax = 1;
    draw("c-util-trend", { type: "line", options: o1, data: { labels: months.map(monthLabel), datasets: [
      line("Utilisation", trend, C.blue, "rgba(90, 162, 255, 0)", "rgba(90, 162, 255, .30)"),
      { label: "85% threshold", data: months.map(() => 0.85), borderColor: C.ref, borderWidth: 1.5, borderDash: [5, 4],
        pointRadius: 0, pointHoverRadius: 0, backgroundColor: C.ref, fill: false }
    ] } });
    table("t-util-trend", ["Month", "Utilisation"], months.map((m, i) => [monthLabel(m), pct(trend[i])]), [1]);

    /* Utilisation by warehouse (respects region, ignores warehouse filter) */
    const uw = D.utilisation.filter(r => okFy(r[0]) && okRegion(r[2]) && (F.zone === "All" || r[4] === F.zone));
    const wpd = groupSum(uw, r => r[2], r => r[6]), wcd = groupSum(uw, r => r[2], capDays);
    const whs = [...wpd.keys()].map(w => [w, wpd.get(w) / wcd.get(w)]).sort((a, b) => b[1] - a[1]);
    const whFill = grad("rgba(47, 111, 209, .55)", C.blue, true);
    draw("c-util-wh", { type: "bar", options: { ...baseOptions({ horizontal: true, yFmt: v => pct(v, 0), xFmt: v => pct(v) }) },
      data: { labels: whs.map(w => whCity[w[0]]), datasets: [bar("Utilisation", whs.map(w => w[1]),
        ctx => (F.wh !== "All" && whs[ctx.dataIndex] && whs[ctx.dataIndex][0] !== F.wh) ? "rgba(90, 162, 255, .18)" : whFill(ctx))] } });
    table("t-util-wh", ["Warehouse", "City", "Utilisation"], whs.map(w => [w[0], whCity[w[0]], pct(w[1])]), [2]);

    /* Revenue by month */
    const rm = [...new Set(rev.map(r => r[0]))].sort();
    const st = groupSum(rev, r => r[0], r => r[3]), hd = groupSum(rev, r => r[0], r => r[4]);
    draw("c-rev", { type: "bar", options: baseOptions({ stacked: true, legend: true, yFmt: v => inr.format(v), xFmt: v => "₹" + inr.format(Math.round(v)) + " L" }),
      data: { labels: rm.map(monthLabel), datasets: [
        bar("Storage", rm.map(m => lakh(st.get(m))), C.blue, { borderWidth: { top: 2 }, borderSkipped: "start" }),
        bar("Handling", rm.map(m => lakh(hd.get(m))), C.orange, { borderWidth: { bottom: 2 }, borderSkipped: false })
      ] } });
    table("t-rev", ["Month", "Storage (₹ L)", "Handling (₹ L)", "Total (₹ L)"],
      rm.map(m => [monthLabel(m), fmtL(st.get(m)), fmtL(hd.get(m)), fmtL(st.get(m) + hd.get(m))]), [1, 2, 3]);

    /* Revenue by segment */
    const sg = [...groupSum(rev, r => r[2], r => r[3] + r[4])].sort((a, b) => b[1] - a[1]);
    draw("c-seg", { type: "bar", options: baseOptions({ horizontal: true, yFmt: v => inr.format(v), xFmt: v => "₹" + inr.format(Math.round(v)) + " L" }),
      data: { labels: sg.map(s => s[0]), datasets: [bar("Revenue", sg.map(s => lakh(s[1])), grad("rgba(124, 92, 230, .55)", C.violet, true))] } });
    table("t-seg", ["Segment", "Revenue (₹ L)", "Share"], sg.map(s => [s[0], fmtL(s[1]), pct(s[1] / (storage + handling))]), [1, 2]);

    /* Receivables ageing */
    draw("c-ar", { type: "bar", options: baseOptions({ yFmt: v => inr.format(v), xFmt: v => "₹" + inr.format(Math.round(v)) + " L" }),
      data: { labels: BUCKETS, datasets: [bar("Outstanding", BUCKETS.map(b => lakh(ab.get(b) || 0)), AGE_COLORS)] } });
    table("t-ar", ["Bucket", "Outstanding (₹ L)", "Invoices"], BUCKETS.map(b => [b, fmtL(ab.get(b) || 0), ar.filter(r => r[6] === b).length]), [1, 2]);
    const overdue = [...groupSum(ar.filter(r => r[5] > 30), r => r[1], r => r[4])].sort((a, b) => b[1] - a[1]).slice(0, 5);
    el("t-ar-top").innerHTML = overdue.length ? "" : "<p class='note'>No invoices more than 30 days past due.</p>";
    if (overdue.length) table("t-ar-top", ["Most overdue (over 30 days)", "₹ lakh"], overdue.map(o => [o[0], fmtL(o[1])]), [1]);

    /* Exceptions by rule */
    const er = [...groupSum(exc, r => r[1], r => r[5])].sort((a, b) => b[1] - a[1]);
    const sev = Object.fromEntries(D.exceptions.map(r => [r[1], r[3]]));
    draw("c-exc", { type: "bar", options: baseOptions({ horizontal: true, xFmt: v => inr.format(v) }),
      data: { labels: er.map(e => `${RULES[e[0]] || e[0]} (${sev[e[0]]})`), datasets: [bar("Exceptions", er.map(e => e[1]), er.map(e => SEV_COLORS[sev[e[0]]] || C.blue))] } });
    table("t-exc", ["Rule", "Severity", "Exceptions"], er.map(e => [RULES[e[0]] || e[0], sev[e[0]], inr.format(e[1])]), [2]);

    /* Exception rate per 1,000 movements */
    draw("c-exc-rate", { type: "line", options: baseOptions({ xFmt: v => v.toFixed(1) }), data: { labels: rm2.map(monthLabel), datasets: [
      line("Per 1,000 movements", rate, C.red, "rgba(248, 113, 113, 0)", "rgba(248, 113, 113, .26)")] } });
    table("t-exc-rate", ["Month", "High-severity exceptions", "Movements", "Per 1,000"],
      rm2.map((m, i) => [monthLabel(m), inr.format(em.get(m) || 0), inr.format(mm.get(m)), rate[i].toFixed(1)]), [1, 2, 3]);

    /* Register */
    const items = D.exception_items.filter(r => okWh(r[3]) && okFy(r[4].slice(0, 7)));
    el("t-register").innerHTML = items.length ? "" : "<p class='note'>No high-severity items in this slice of the sample.</p>";
    if (items.length) table("t-register", ["Date", "Rule", "Severity", "Movement", "Warehouse", "Detail"],
      items.map(r => [r[4], RULES[r[0]] || r[0], `<span class="sev">${r[1]}</span>`, r[2], `${whCity[r[3]]} (${r[3]})`, r[5]]));
    first = false;
  }

  render();
})();
