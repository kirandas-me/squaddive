// SquadDive's memory graph: sigma.js renders on the GPU (WebGL), graphology holds the graph, ForceAtlas2 lays it out in a
// Web Worker so tens of thousands of nodes stay interactive. Swift drives it through window.SquadDiveGraph and hears back
// through the `squaddive` message handler (select / ready / stats).
import Graph from "graphology";
import Sigma from "sigma";
import forceAtlas2 from "graphology-layout-forceatlas2";
import FA2Layout from "graphology-layout-forceatlas2/worker";
import louvain from "graphology-communities-louvain";

// Apple system colours (dark appearance).
const TYPE_COLORS = {
  person: "#0A84FF", people: "#0A84FF",
  place: "#30D158", city: "#30D158", location: "#30D158",
  org: "#FF9F0A", organisation: "#FF9F0A", organization: "#FF9F0A", company: "#FF9F0A",
  project: "#BF5AF2", task: "#BF5AF2", goal: "#BF5AF2",
  preference: "#FF375F", taste: "#FF375F", routine: "#FF375F", habit: "#FF375F",
  event: "#FFD60A", trip: "#FFD60A", meeting: "#FFD60A", flight: "#FFD60A",
};
const SPARE = ["#64D2FF", "#5E5CE6", "#AC8E68", "#66D4CF", "#FF6961", "#A2845E", "#98989D"];
const typeColor = (t) => {
  const k = (t || "thing").toLowerCase();
  if (TYPE_COLORS[k]) return TYPE_COLORS[k];
  let h = 0; for (const c of k) h = (h * 31 + c.charCodeAt(0)) >>> 0;
  return SPARE[h % SPARE.length];
};
// Follows the app's light/dark setting (WKWebView reports it as prefers-color-scheme).
const darkQuery = matchMedia("(prefers-color-scheme: dark)");
const THEMES = {
  dark: { dim: "#2e2e34", edge: "#4b505c", edgeDim: "#25252a", label: "rgba(255,255,255,.88)", labelDim: "rgba(255,255,255,.28)",
          labelShadow: "rgba(0,0,0,.85)", hoverBg: "rgba(30,30,34,.92)", hoverStroke: "rgba(255,255,255,.16)", hoverText: "#fff",
          ring: "rgba(255,255,255,.85)", edgeLabel: "rgba(255,255,255,.7)", focusEdge: "#64D2FF", past: "#3a3020" },
  light: { dim: "#dcdce2", edge: "#b9bdc7", edgeDim: "#e6e6eb", label: "rgba(0,0,0,.82)", labelDim: "rgba(0,0,0,.28)",
           labelShadow: "rgba(255,255,255,.95)", hoverBg: "rgba(255,255,255,.96)", hoverStroke: "rgba(0,0,0,.1)", hoverText: "#1d1d1f",
           ring: "rgba(0,0,0,.65)", edgeLabel: "rgba(0,0,0,.6)", focusEdge: "#0071E3", past: "#e9dcc4" },
};
const T = () => (darkQuery.matches ? THEMES.dark : THEMES.light);
const EDGE = THEMES.dark.edge;
const typeLabel = (t) => (t || "thing").toLowerCase();

const post = (msg) => { try { window.webkit?.messageHandlers?.squaddive?.postMessage(msg); } catch (_) {} };
const $ = (id) => document.getElementById(id);

const graph = new Graph({ multi: true, type: "directed", allowSelfLoops: false });
let renderer = null;
let layout = null;
let layoutTimer = null;
let hovered = null;
let selected = null;
let neighbours = new Set();
let matches = null;               // Set of node keys matching the search, or null
const hiddenTypes = new Set();

// ---------- Drawing ----------

function roundRect(ctx, x, y, w, h, r) {
  ctx.beginPath();
  ctx.moveTo(x + r, y); ctx.arcTo(x + w, y, x + w, y + h, r); ctx.arcTo(x + w, y + h, x, y + h, r);
  ctx.arcTo(x, y + h, x, y, r); ctx.arcTo(x, y, x + w, y, r); ctx.closePath();
}

// Labels sit under the node in white with a soft shadow, like Maps pins.
function drawLabel(ctx, d, s) {
  if (!d.label) return;
  const size = s.labelSize, weight = d.highlighted ? "600" : s.labelWeight;
  ctx.font = `${weight} ${size}px ${s.labelFont}`;
  ctx.textAlign = "center";
  ctx.shadowColor = T().labelShadow; ctx.shadowBlur = 4;
  ctx.fillStyle = d.dim ? T().labelDim : T().label;
  ctx.fillText(d.label, d.x, d.y + d.size + size + 2);
  ctx.shadowBlur = 0; ctx.textAlign = "left";
}

// Hover: a dark glass pill with the name and type, plus a ring around the node.
function drawHover(ctx, d, s) {
  const size = s.labelSize + 1;
  const type = graph.hasNode(d.key) ? graph.getNodeAttribute(d.key, "kind") : "";
  ctx.font = `600 ${size}px ${s.labelFont}`;
  const w1 = ctx.measureText(d.label || "").width;
  ctx.font = `500 ${size - 2}px ${s.labelFont}`;
  const w2 = ctx.measureText(type).width;
  const w = Math.max(w1, w2) + 20, h = size * 2 + 14;
  const x = d.x - w / 2, y = d.y - d.size - h - 8;
  ctx.shadowColor = darkQuery.matches ? "rgba(0,0,0,.45)" : "rgba(0,0,0,.15)"; ctx.shadowBlur = 14; ctx.shadowOffsetY = 4;
  ctx.fillStyle = T().hoverBg; roundRect(ctx, x, y, w, h, 9); ctx.fill();
  ctx.shadowBlur = 0; ctx.shadowOffsetY = 0;
  ctx.strokeStyle = T().hoverStroke; ctx.lineWidth = 0.8; roundRect(ctx, x, y, w, h, 9); ctx.stroke();
  ctx.textAlign = "center";
  ctx.fillStyle = T().hoverText; ctx.font = `600 ${size}px ${s.labelFont}`; ctx.fillText(d.label || "", d.x, y + size + 4);
  ctx.fillStyle = d.color; ctx.font = `500 ${size - 2}px ${s.labelFont}`; ctx.fillText(type, d.x, y + size * 2 + 6);
  ctx.textAlign = "left";
  ctx.beginPath(); ctx.arc(d.x, d.y, d.size + 3, 0, Math.PI * 2);
  ctx.strokeStyle = T().ring; ctx.lineWidth = 1.5; ctx.stroke();
}

function focusKey() { return hovered || selected; }

function nodeReducer(node, data) {
  const res = { ...data };
  if (hiddenTypes.has(typeLabel(data.kind))) { res.hidden = true; return res; }
  const f = focusKey();
  if (f) {
    if (node === f) { res.highlighted = true; res.zIndex = 2; res.forceLabel = true; }
    else if (neighbours.has(node)) { res.forceLabel = true; res.zIndex = 1; }
    else { res.color = T().dim; res.label = ""; res.dim = true; res.zIndex = 0; }
  } else if (matches) {
    if (matches.has(node)) { res.forceLabel = true; res.highlighted = true; res.zIndex = 1; }
    else { res.color = T().dim; res.label = ""; res.dim = true; }
  }
  return res;
}

function edgeReducer(edge, data) {
  const res = { ...data };
  const [s, t] = graph.extremities(edge);
  if (hiddenTypes.has(typeLabel(graph.getNodeAttribute(s, "kind"))) || hiddenTypes.has(typeLabel(graph.getNodeAttribute(t, "kind")))) {
    res.hidden = true; return res;
  }
  const f = focusKey();
  res.color = T().edge;
  if (f) {
    if (s === f || t === f) { res.color = T().focusEdge; res.size = 1.6; res.forceLabel = true; res.zIndex = 1; }
    else { res.hidden = graph.size > 4000; res.color = T().edgeDim; res.label = ""; }
  } else {
    res.label = "";
    if (matches && !(matches.has(s) && matches.has(t))) res.color = T().edgeDim;
  }
  if (data.past) { res.color = f && (s === f || t === f) ? "#FF9F0A" : T().past; }
  return res;
}

function refreshNeighbours() {
  const f = focusKey();
  neighbours = new Set(f && graph.hasNode(f) ? graph.neighbors(f) : []);
}

// ---------- Layout ----------

function stopLayout() {
  clearTimeout(layoutTimer);
  if (layout) { try { layout.kill(); } catch (_) {} layout = null; }
  $("layout").style.display = "none";
}

function runLayout(ms) {
  stopLayout();
  if (graph.order < 2) return;
  const settings = forceAtlas2.inferSettings(graph);
  settings.barnesHutOptimize = graph.order > 400;
  settings.scalingRatio = graph.order > 2000 ? 6 : 10;
  settings.adjustSizes = graph.order < 3000;
  settings.edgeWeightInfluence = 0.6;
  $("layout").style.display = "flex";
  try {
    layout = new FA2Layout(graph, { settings, getEdgeWeight: "weight" });
    layout.start();
  } catch (e) {
    // No workers available: lay out on the main thread in small slices so the view stays responsive.
    let left = Math.max(60, Math.min(600, Math.round(150000 / Math.max(graph.order, 1))));
    const step = () => {
      forceAtlas2.assign(graph, { iterations: 10, settings });
      left -= 10;
      if (left > 0) layoutTimer = setTimeout(step, 16); else $("layout").style.display = "none";
    };
    step();
    return;
  }
  const dur = ms ?? Math.min(12000, 3500 + graph.order * 1.5);
  layoutTimer = setTimeout(stopLayout, dur);
}

// ---------- Data ----------

// Initial positions: one sector of the circle per community, so the force layout starts close to its answer.
function seedPositions(newNodes) {
  if (!newNodes.length) return;
  let comm = {};
  try { comm = louvain(graph, { resolution: 1 }); } catch (_) {}
  const ids = [...new Set(Object.values(comm))];
  const angleOf = {}; ids.forEach((c, i) => (angleOf[c] = (i / Math.max(ids.length, 1)) * Math.PI * 2));
  const R = Math.sqrt(graph.order) * 10;
  for (const n of newNodes) {
    // A new node next to a placed neighbour starts beside it.
    const placed = graph.neighbors(n).find((m) => !newNodes.includes(m) || graph.getNodeAttribute(m, "x") !== undefined);
    if (placed && graph.getNodeAttribute(placed, "x") !== undefined) {
      graph.mergeNodeAttributes(n, { x: graph.getNodeAttribute(placed, "x") + (Math.random() - 0.5) * 8,
                                     y: graph.getNodeAttribute(placed, "y") + (Math.random() - 0.5) * 8 });
      continue;
    }
    const a = (angleOf[comm[n]] ?? Math.random() * Math.PI * 2) + (Math.random() - 0.5) * 0.9;
    const r = R * (0.35 + Math.random() * 0.65);
    graph.mergeNodeAttributes(n, { x: Math.cos(a) * r, y: Math.sin(a) * r });
  }
}

function setData(data) {
  const nodes = data.nodes || [], edges = data.edges || [];
  const keep = new Set(nodes.map((n) => n.key));
  graph.forEachNode((n) => { if (!keep.has(n)) graph.dropNode(n); });
  graph.clearEdges();
  const fresh = [];
  for (const n of nodes) {
    const attrs = { label: n.name, kind: typeLabel(n.type), color: typeColor(n.type), weight: n.weight ?? 0.5,
                    confidence: n.confidence ?? 0.8, summary: n.summary || "" };
    if (graph.hasNode(n.key)) graph.mergeNodeAttributes(n.key, attrs);
    else { graph.addNode(n.key, attrs); fresh.push(n.key); }
  }
  for (const e of edges) {
    if (e.from === e.to || !graph.hasNode(e.from) || !graph.hasNode(e.to)) continue;
    graph.addDirectedEdge(e.from, e.to, { label: e.relation, past: !!e.past, size: e.past ? 0.6 : 0.9,
                                          color: EDGE, weight: e.past ? 0.3 : 1, type: "arrow" });
  }
  // Size: how connected and how much it matters.
  // Big graphs get smaller dots so structure shows instead of a solid disc.
  const scale = graph.order > 5000 ? 0.4 : graph.order > 1000 ? 0.6 : 1;
  graph.forEachNode((n, a) => {
    const deg = graph.degree(n);
    graph.setNodeAttribute(n, "size", Math.max(1.5, Math.min(22, 3 + Math.sqrt(deg) * 1.7 + (a.weight || 0) * 3) * scale));
  });
  seedPositions(fresh);
  buildLegend();
  $("empty").style.display = graph.order ? "none" : "grid";
  $("empty").textContent = data.emptyText || "The graph grows as you talk to your agents.";
  updateStats();
  if (!renderer) createRenderer();
  else renderer.refresh();
  if (fresh.length) runLayout(fresh.length === graph.order ? undefined : 2500);
  if (selected && !graph.hasNode(selected)) select(null);
}

function updateStats() {
  const visible = graph.filterNodes((n, a) => !hiddenTypes.has(a.kind)).length;
  $("stats").textContent = `${visible.toLocaleString()} nodes · ${graph.size.toLocaleString()} links`;
  post({ type: "stats", nodes: graph.order, edges: graph.size });
}

function buildLegend() {
  const counts = {};
  graph.forEachNode((_, a) => { counts[a.kind] = (counts[a.kind] || 0) + 1; });
  const el = $("legend"); el.innerHTML = "";
  Object.entries(counts).sort((a, b) => b[1] - a[1]).slice(0, 12).forEach(([kind, n]) => {
    const chip = document.createElement("span");
    chip.className = "chip glass" + (hiddenTypes.has(kind) ? " off" : "");
    chip.innerHTML = `<i style="background:${typeColor(kind)}"></i>${kind}<b>${n.toLocaleString()}</b>`;
    chip.title = hiddenTypes.has(kind) ? `Show ${kind}` : `Hide ${kind}`;
    chip.onclick = () => {
      hiddenTypes.has(kind) ? hiddenTypes.delete(kind) : hiddenTypes.add(kind);
      buildLegend(); updateStats(); renderer?.refresh();
    };
    el.appendChild(chip);
  });
}

// ---------- Interaction ----------

function select(key, fly) {
  selected = key && graph.hasNode(key) ? key : null;
  refreshNeighbours();
  renderer?.refresh({ skipIndexation: true });
  post({ type: "select", key: selected });
  if (selected && fly) flyTo(selected);
}

function flyTo(key) {
  if (!renderer || !graph.hasNode(key)) return;
  const d = renderer.getNodeDisplayData(key);
  if (d) renderer.getCamera().animate({ x: d.x, y: d.y, ratio: Math.min(renderer.getCamera().ratio, 0.35) }, { duration: 550 });
}

function search(q) {
  q = (q || "").trim().toLowerCase();
  if (!q) { matches = null; renderer?.refresh({ skipIndexation: true }); return 0; }
  matches = new Set();
  graph.forEachNode((n, a) => {
    if (a.label.toLowerCase().includes(q) || a.kind.includes(q) || (a.summary || "").toLowerCase().includes(q)) matches.add(n);
  });
  renderer?.refresh({ skipIndexation: true });
  if (matches.size === 1) flyTo([...matches][0]);
  return matches.size;
}

function createRenderer() {
  renderer = new Sigma(graph, $("stage"), {
    renderEdgeLabels: true,
    enableEdgeEvents: false,
    hideEdgesOnMove: false,
    defaultEdgeType: "arrow",
    labelFont: '-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif',
    labelSize: 11, labelWeight: "500",
    labelColor: { color: T().label },
    edgeLabelFont: '-apple-system, BlinkMacSystemFont, "SF Pro Text", system-ui, sans-serif',
    edgeLabelSize: 10, edgeLabelColor: { color: T().edgeLabel },
    labelDensity: 0.9, labelGridCellSize: 90, labelRenderedSizeThreshold: 7,
    minCameraRatio: 0.02, maxCameraRatio: 12,
    zIndex: true,
    defaultDrawNodeLabel: drawLabel,
    defaultDrawNodeHover: drawHover,
    nodeReducer, edgeReducer,
  });
  renderer.on("enterNode", ({ node }) => { hovered = node; refreshNeighbours(); renderer.refresh({ skipIndexation: true }); document.body.style.cursor = "pointer"; });
  renderer.on("leaveNode", () => { hovered = null; refreshNeighbours(); renderer.refresh({ skipIndexation: true }); document.body.style.cursor = ""; });
  renderer.on("clickNode", ({ node }) => select(node === selected ? null : node));
  renderer.on("doubleClickNode", ({ node, preventSigmaDefault }) => { preventSigmaDefault(); select(node, true); });
  renderer.on("clickStage", () => select(null));

  // Drag a node to pin it where you put it.
  let dragging = null;
  renderer.on("downNode", ({ node }) => { dragging = node; stopLayout(); graph.setNodeAttribute(node, "highlighted", true); });
  renderer.getMouseCaptor().on("mousemovebody", (e) => {
    if (!dragging) return;
    const p = renderer.viewportToGraph(e);
    graph.mergeNodeAttributes(dragging, { x: p.x, y: p.y, fixed: true });
    e.preventSigmaDefault(); e.original.preventDefault(); e.original.stopPropagation();
  });
  const drop = () => { if (dragging) graph.removeNodeAttribute(dragging, "highlighted"); dragging = null; };
  renderer.getMouseCaptor().on("mouseup", drop);
  renderer.getMouseCaptor().on("mouseleave", drop);

  const cam = renderer.getCamera();
  $("zin").onclick = () => cam.animatedZoom({ duration: 250 });
  $("zout").onclick = () => cam.animatedUnzoom({ duration: 250 });
  $("fit").onclick = () => cam.animatedReset({ duration: 400 });
  $("relayout").onclick = () => { graph.forEachNode((n) => graph.removeNodeAttribute(n, "fixed")); runLayout(); };
}

window.SquadDiveGraph = {
  graph, fa2: forceAtlas2, setData, search, focus: (k) => select(k, true), select: (k) => select(k, false),
  // For stress tests and demos: n random nodes in clustered communities.
  synthetic(n = 10000, m = 2) {
    const types = ["person", "place", "org", "project", "event", "preference", "topic"];
    const nodes = [], edges = [], clusters = Math.max(4, Math.round(Math.sqrt(n) / 3));
    for (let i = 0; i < n; i++) nodes.push({ key: "n" + i, name: "Node " + i, type: types[i % types.length], weight: Math.random() });
    for (let i = 1; i < n; i++) for (let j = 0; j < m; j++) {
      const sameCluster = Math.random() < 0.85;
      let t = sameCluster ? (i % clusters) + clusters * Math.floor(Math.random() * Math.floor(i / clusters + 1)) : Math.floor(Math.random() * i);
      if (t >= i) t = Math.floor(Math.random() * i);
      edges.push({ from: "n" + i, to: "n" + t, relation: "related to" });
    }
    setData({ nodes, edges });
  },
};

post({ type: "ready" });

// Repaint when the app switches between light and dark.
darkQuery.addEventListener("change", () => {
  if (!renderer) return;
  renderer.setSetting("labelColor", { color: T().label });
  renderer.setSetting("edgeLabelColor", { color: T().edgeLabel });
  renderer.refresh({ skipIndexation: true });
});
