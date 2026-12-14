// Drives headless Chromium over the DevTools protocol to test the editing sessions' script (the ping, the other
// sessions it shows, unsaved changes, the release) against a running Juango server:
//   node --experimental-websocket sessions.mjs <base url> <session cookie name> <session key> <edit path> <other user's name>
// Prints one JSON object with the results (cms_browser.jl checks them, and the sessions in the database).
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [base, cookieName, sessionKey, editPath, otherName] = process.argv.slice(2);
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
  const errors = [];
  ws.addEventListener("message", e => {
    const m = JSON.parse(e.data);
    if (m.method === "Runtime.exceptionThrown") errors.push(JSON.stringify(m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text));
  });
  // (count the pings the page sends)
  const pings = [];
  ws.addEventListener("message", e => {
    const m = JSON.parse(e.data);
    if (m.method === "Network.requestWillBeSent" && m.params.request.url.includes("/editing-sessions/ping/")) pings.push(m.params.request.url);
  });
  const host = new URL(base).hostname;
  await s("Network.enable");
  await s("Network.setCookie", { name: cookieName, value: sessionKey, domain: host, path: "/" });

  await s("Page.navigate", { url: base + editPath });
  results.loaded = await waitFor(`document.querySelector("form.w-editing-sessions") !== null && document.querySelector("form[data-edit-form]") !== null`);
  // the first ping shows the other user's session
  results.other_shown = await waitFor(`document.querySelector("#w-editing-sessions").textContent.includes(${JSON.stringify(otherName)})`);
  // more pings follow, at the interval
  results.repeated = await waitFor(`true`, 10) && (await sleep(1500), pings.length >= 2);
  results.pings = pings.length;
  // a change in the edit form: unsaved changes, sent with a ping at once
  const before = pings.length;
  await evaluate(`(() => { const i = document.querySelector("form[data-edit-form] input[type=text], form[data-edit-form] textarea");
    i.value = i.value + " changed"; i.dispatchEvent(new Event("input", {bubbles: true})); return true; })()`);
  results.marked = await evaluate(`document.querySelector("[data-w-session-target='unsavedChanges']").checked`);
  results.pinged_on_change = await waitFor(`true`, 10) && (await sleep(400), pings.length > before);
  // leaving the page releases the session (a beacon: cms_browser.jl sees the session gone)
  await s("Page.navigate", { url: "about:blank" });
  await sleep(800);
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
