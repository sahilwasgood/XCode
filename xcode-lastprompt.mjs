// XCode (Windows): print the last user prompt text for a directory (or overall).
// Counterpart of the DB lookup inside scripts/xcode-resume.sh, adapted to the
// OpenCode V2 schema (session_v2/session_message/session_part; directories are
// stored slash-normalized) and to Bun's built-in SQLite (no python3 needed).
// Usage: bun run xcode-lastprompt.mjs <db-path> <directory>
import { Database } from "bun:sqlite";

const [dbPath, rawDir] = process.argv.slice(2);
const dir = rawDir ? rawDir.replace(/\\/g, "/").replace(/\/+$/, "") : "";

function promptFromRow(db, row) {
  if (!row) return "";
  try {
    const j = JSON.parse(row.data);
    if (j && typeof j.text === "string" && j.text) return j.text;
  } catch {}
  try {
    const parts = db.query(
      "SELECT data FROM session_part WHERE message_id=? AND type='text' ORDER BY ordinal ASC"
    ).all(row.id);
    const texts = [];
    for (const p of parts) {
      try {
        const j = JSON.parse(p.data);
        if (j && j.type === "text" && j.text) texts.push(j.text);
      } catch {}
    }
    return texts.join("\n");
  } catch {
    return "";
  }
}

try {
  const db = new Database(dbPath, { readonly: true });
  let row = null;
  if (dir) {
    row = db.query(
      "SELECT m.id, m.data FROM session_message m JOIN session_v2 s ON s.id=m.session_id " +
      "WHERE m.type='user' AND s.directory=? " +
      "ORDER BY (s.time_archived IS NOT NULL) ASC, m.time_created DESC LIMIT 1"
    ).get(dir);
  }
  if (!row) {
    row = db.query(
      "SELECT m.id, m.data FROM session_message m JOIN session_v2 s ON s.id=m.session_id " +
      "WHERE m.type='user' ORDER BY (s.time_archived IS NOT NULL) ASC, m.time_created DESC LIMIT 1"
    ).get();
  }
  process.stdout.write(promptFromRow(db, row));
  db.close();
} catch (e) {
  console.error("xcode-lastprompt: " + (e && e.message ? e.message : e));
  process.exit(1);
}
