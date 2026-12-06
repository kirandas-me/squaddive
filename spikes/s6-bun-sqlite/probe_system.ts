import { Database } from "bun:sqlite";
import * as sqliteVec from "sqlite-vec";
const db = new Database(":memory:");
console.log("sqlite_version", db.query("select sqlite_version() v").get());
try { sqliteVec.load(db); console.log("system sqlite: loadExtension OK", db.query("select vec_version() v").get()); }
catch (e) { console.log("system sqlite: loadExtension FAILED:", String(e)); }
