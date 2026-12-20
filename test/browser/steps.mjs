// Drives headless Chromium over the DevTools protocol through a list of steps on a running Juango server:
//   node --experimental-websocket steps.mjs <base url> <steps.json> [<session cookie name> <session key>]
// Each step is {"name", and one of: "navigate": path | "eval": expression | "waitFor": expression (with "ms") |
// "files": [paths] with "selector" (sets a file input's files, as a user choosing them)}; a step's result is kept under
// its name. Prints one JSON object of the results, with "errors" (the page's uncaught exceptions), for the Julia test.
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [base, stepsFile, cookieName, sessionKey] = process.argv.slice(2);
const steps = JSON.parse(readFileSync(stepsFile, "utf8"));
const profile = mkdtempSync(join(tmpdir(), "juango-chromium-"));
const chrome = spawn(process.env.CHROMIUM || "chromium", ["--headless=new", "--disable-gpu", "--no-first-run",
  "--remote-debugging-port=0", `--user-data-dir=${profile}`, "about:blank"], { stdio: ["ignore", "ignore", "pipe"] });

const endpoint = await new Promise((resolve, reject) => {
  let err = "";
  chrome.stderr.on("data", d => {
    err += d;
    const m = err.match(/DevTools listening on (ws:\/\/\S+)/);
    if (m) resolve(m[1]);
  });
  chrome.on("exit", code => reject(new Error("chromium exited: " + code + "\n" + err)));
  setTimeout(() => reject(new Error("chromium didn't start\n" + err)), 20000);
});

const ws = new WebSocket(endpoint);
await new Promise(r => ws.addEventListener("open", r, { once: true }));
let nextId = 0;
const pending = new Map();
ws.addEventListener("message", e => {
  const m = JSON.parse(e.data);
  if (m.id && pending.has(m.id)) { pending.get(m.id)(m); pending.delete(m.id); }
});
function cmd(method, params = {}, sessionId) {
  const id = ++nextId;
  ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }));
  return new Promise((resolve, reject) => pending.set(id, m => m.error ? reject(new Error(method + ": " + m.error.message)) : resolve(m.result)));
}
const sleep = ms => new Promise(r => setTimeout(r, ms));

const results = {};
try {
  const { targetId } = await cmd("Target.createTarget", { url: "about:blank" });
  const { sessionId } = await cmd("Target.attachToTarget", { targetId, flatten: true });
  const s = (method, params) => cmd(method, params, sessionId);
  async function evaluate(expression) {
    const r = await s("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error("evaluate: " + JSON.stringify(r.exceptionDetails));
    return r.result.value;
  }
  async function waitFor(expression, ms = 8000) {
    const t0 = Date.now();
    while (Date.now() - t0 < ms) {
      try { if (await evaluate(expression)) return true; } catch (e) { /* (the page is changing) */ }
      await sleep(50);
    }
    return false;
  }
  await s("Page.enable");
  await s("Runtime.enable");
  await s("DOM.enable");
  const errors = [];
  ws.addEventListener("message", e => {
    const m = JSON.parse(e.data);
    if (m.method === "Runtime.exceptionThrown") errors.push(JSON.stringify(m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text));
  });
  if (cookieName) {
    await s("Network.enable");
    await s("Network.setCookie", { name: cookieName, value: sessionKey, domain: new URL(base).hostname, path: "/" });
  }
  for (const step of steps) {
    if (step.navigate !== undefined) {
      await s("Page.navigate", { url: base + step.navigate });
      results[step.name] = await waitFor(`document.readyState === "complete"`);
    } else if (step.files !== undefined) {
      const { root } = await s("DOM.getDocument", {});
      const { nodeId } = await s("DOM.querySelector", { nodeId: root.nodeId, selector: step.selector });
      await s("DOM.setFileInputFiles", { files: step.files, nodeId });
      results[step.name] = nodeId > 0;
    } else if (step.waitFor !== undefined) {
      results[step.name] = await waitFor(step.waitFor, step.ms || 8000);
    } else {
      results[step.name] = await evaluate(step.eval);
    }
  }
  results.errors = errors;
} catch (e) {
  results.error = String(e && e.stack || e);
} finally {
  console.log(JSON.stringify(results));
  try { ws.close(); } catch (e) {}
  chrome.kill();
  await sleep(200);
  rmSync(profile, { recursive: true, force: true });
}
