// S6: Bun + custom SQLite + sqlite-vec, runnable via `bun spike.ts` or as a compiled binary.
import { Database } from "bun:sqlite";
import { dirname, join } from "node:path";
import { existsSync, rmSync } from "node:fs";

const compiled = import.meta.dir.startsWith("/$bunfs");
const base = compiled ? dirname(process.execPath) : join(import.meta.dir, "vendor");
const sqlitePath = join(base, "libsqlite3.dylib");
const vecPath = join(base, "vec0"); // loadExtension appends .dylib
if (!existsSync(sqlitePath)) throw new Error(`missing ${sqlitePath}`);
Database.setCustomSQLite(sqlitePath);

const dbFile = join(process.env.TMPDIR ?? "/tmp", `s6-${process.pid}.sqlite`);
const db = new Database(dbFile, { create: true });
db.exec("PRAGMA journal_mode=WAL;");
db.loadExtension(vecPath);
const info = db.query("select sqlite_version() s, vec_version() v").get() as any;
console.log(`mode=${compiled ? "compiled" : "bun"} sqlite=${info.s} sqlite-vec=${info.v}`);

const DIM = 384, N = 20_000;
db.exec(`CREATE VIRTUAL TABLE vec_chunks USING vec0(embedding float[${DIM}]);`);
db.exec(`CREATE VIRTUAL TABLE fts_chunks USING fts5(text);`);
const ins = db.prepare("INSERT INTO vec_chunks(rowid, embedding) VALUES (?, ?)");
const insT = db.prepare("INSERT INTO fts_chunks(rowid, text) VALUES (?, ?)");
const rnd = () => { const v = new Float32Array(DIM); for (let i = 0; i < DIM; i++) v[i] = Math.random() - 0.5; return v; };
let t = performance.now();
db.transaction(() => { for (let i = 1; i <= N; i++) { ins.run(i, rnd()); insT.run(i, `chunk ${i} pricing deadline term ${i % 97}`); } })();
const insertMs = performance.now() - t;

const knn = db.prepare(`SELECT rowid, distance FROM vec_chunks WHERE embedding MATCH ? AND k = 10 ORDER BY distance`);
knn.all(rnd()); // warm
const runs = 50; t = performance.now();
for (let i = 0; i < runs; i++) knn.all(rnd());
const knnMs = (performance.now() - t) / runs;
t = performance.now();
const fts = db.query(`SELECT count(*) c FROM fts_chunks WHERE fts_chunks MATCH 'pricing AND term'`).get() as any;
const ftsMs = performance.now() - t;
console.log(JSON.stringify({ vectors: N, dim: DIM, insertMs: Math.round(insertMs), knnTop10AvgMs: +knnMs.toFixed(2), ftsHits: fts.c, ftsMs: +ftsMs.toFixed(2), rssMB: Math.round(process.memoryUsage().rss / 1e6) }));
db.close(); for (const s of ["", "-wal", "-shm"]) rmSync(dbFile + s, { force: true });
