// Drives headless Chromium over the DevTools protocol to test the CMS editor's script (blocks, rich text, tabs)
// against a running Juango server:
//   node --experimental-websocket editor.mjs <base url> <session cookie name> <session key> <add page path>
// Prints one JSON object with the results (cms_browser.jl checks them, and the page saved in the database).
import { spawn } from "node:child_process";
import { mkdtempSync, rmSync } from "node:fs";
import { tmpdir } from "node:os";
import { join } from "node:path";

const [base, cookieName, sessionKey, addPath, inlineAddPath, panelsAddPath, blocksAddPath] = process.argv.slice(2);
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
  const click = sel => evaluate(`(() => { const b = ${sel}; b.click(); return true; })()`);
  await s("Page.enable");
  await s("Runtime.enable");
  const errors = [];
  ws.addEventListener("message", e => {
    const m = JSON.parse(e.data);
    if (m.method === "Runtime.exceptionThrown") errors.push(JSON.stringify(m.params.exceptionDetails.exception?.description || m.params.exceptionDetails.text));
  });
  const host = new URL(base).hostname;
  await s("Network.enable");
  await s("Network.setCookie", { name: cookieName, value: sessionKey, domain: host, path: "/" });

  // (the formset events, counted from the start of each page: w-formset:ready comes as the page loads)
  await s("Page.addScriptToEvaluateOnNewDocument", { source: `window.__formsetEvents = [];
    ["ready", "added", "removed"].forEach(n => document.addEventListener("w-formset:" + n, e => window.__formsetEvents.push(n + ":" + e.detail.formsetPrefix)));` });
  await s("Page.navigate", { url: base + addPath });
  results.loaded = await waitFor(`document.querySelector("form#page-edit-form") !== null && document.body.classList.contains("js")`);

  // tabs: the second tab's panel shows when its link is clicked
  await click(`document.querySelectorAll(".tab-link")[1]`);
  results.tabs = await evaluate(`(() => { const ps = document.querySelectorAll(".tab-panel");
    return getComputedStyle(ps[1]).display !== "none" && getComputedStyle(ps[0]).display === "none"; })()`);
  await click(`document.querySelectorAll(".tab-link")[0]`);

  await evaluate(`document.querySelector("input[name=title]").value = "Browser page"`);
  const add = type => click(`document.querySelector(".block-stream[data-prefix=body] > .sequence-add [data-type=${type}]")`);
  const kids = `Array.from(document.querySelector(".block-stream[data-prefix=body] > .sequence-children").children).filter(c => !c.hidden)`;
  // two text blocks, A then B; B moved up; A deleted
  await add("text");
  await add("text");
  results.added = await evaluate(`${kids}.length === 2 && document.querySelector("input[name=body-count]").value === "2"`);
  await evaluate(`document.querySelector("input[name='body-0-value']").value = "A"`);
  await evaluate(`document.querySelector("input[name='body-1-value']").value = "B"`);
  await click(`${kids}[1].querySelector(".sequence-up")`);
  results.moved = await evaluate(`${kids}[0].querySelector("input[name='body-1-value']") !== null &&
    document.querySelector("input[name='body-1-order']").value === "0" && document.querySelector("input[name='body-0-order']").value === "1"`);
  await click(`${kids}[1].querySelector(".sequence-delete")`);
  results.deleted = await evaluate(`document.querySelector("input[name='body-0-deleted']").value === "1" && ${kids}.length === 1`);
  // rich text: the editor's HTML goes to its hidden textarea
  await add("rich_text");
  await evaluate(`(() => { const c = document.querySelector("[name='body-2-value']").closest(".richtext-editor").querySelector(".rt-content");
    c.innerHTML = "<p>Hi <b>there</b></p>"; c.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
  results.richtext = await evaluate(`document.querySelector("textarea[name='body-2-value']").value === "<p>Hi <b>there</b></p>"`);
  // a nested stream (books): its own children, with prefixes under the new child's
  await add("books");
  results.nested_prefix = await evaluate(`document.querySelector(".block-stream[data-prefix='body-3-value']") !== null`);
  await click(`document.querySelector(".block-stream[data-prefix='body-3-value'] > .sequence-add [data-type=title]")`);
  results.nested_added = await evaluate(`document.querySelector("input[name='body-3-value-0-value']") !== null &&
    document.querySelector("input[name='body-3-value-0-type']").value === "title" && document.querySelector("input[name='body-3-value-count']").value === "1"`);
  await evaluate(`document.querySelector("input[name='body-3-value-0-value']").value = "Dune"`);
  // a struct block
  await add("product");
  await evaluate(`document.querySelector("input[name='body-4-value-name']").value = "Shoes"`);
  await evaluate(`document.querySelector("input[name='body-4-value-price']").value = "10"`);
  // an image chooser: the modal lists the library's images, and choosing one fills the block's hidden input
  await add("photo");
  await click(`document.querySelector("input[name='body-5-value']").closest(".chooser").querySelector(".chooser-choose")`);
  await waitFor(`document.querySelector(".cms-modal a.image-choice[title='Browser kitten']") !== null`);
  await click(`document.querySelector(".cms-modal a.image-choice[title='Browser kitten']")`);
  results.image_chosen = await waitFor(`document.querySelector(".cms-modal") === null && document.querySelector("input[name='body-5-value']").value !== "" &&
    document.querySelector("input[name='body-5-value']").closest(".chooser").querySelector(".chooser-title").textContent === "Browser kitten"`);
  // a document chooser: the same, with the document library
  await add("doc");
  await click(`document.querySelector("input[name='body-6-value']").closest(".chooser").querySelector(".chooser-choose")`);
  await waitFor(`document.querySelector(".cms-modal a.document-choice") !== null`);
  await click(`document.querySelector(".cms-modal a.document-choice")`);
  results.document_chosen = await waitFor(`document.querySelector(".cms-modal") === null && document.querySelector("input[name='body-6-value']").value !== "" &&
    document.querySelector("input[name='body-6-value']").closest(".chooser").querySelector(".chooser-title").textContent === "Browser report"`);
  // a snippet chooser: the model's chooser modal, a snippet chosen from its listing
  await add("advert");
  await click(`document.querySelector("input[name='body-7-value']").closest(".chooser").querySelector(".chooser-choose")`);
  const advertLink = `Array.from(document.querySelectorAll(".cms-modal a.snippet-choice")).find(a => a.textContent === "Browser advert")`;
  await waitFor(`${advertLink} !== undefined`);
  await click(advertLink);
  results.snippet_chosen = await waitFor(`document.querySelector(".cms-modal") === null && document.querySelector("input[name='body-7-value']").value !== "" &&
    document.querySelector("input[name='body-7-value']").closest(".chooser").querySelector(".chooser-title").textContent === "Browser advert"`);

  await click(`document.querySelector("button[name=action-save]")`);
  results.saved = await waitFor(`location.pathname.endsWith("/edit/") && document.querySelector("form#page-edit-form") !== null`);
  results.edit_path = await evaluate("location.pathname");
  // the edit page shows the stream back, and a block added there numbers after the existing ones
  results.reshown = await evaluate(`${kids}.length === 7 && document.querySelector("input[name=body-count]").value === "7"`);
  await add("text");
  results.renumbered = await evaluate(`document.querySelector("input[name='body-7-value']") !== null && document.querySelector("input[name=body-count]").value === "8"`);
  // an image in rich text: the chooser, then the format step (a form posted from the modal), then an embed in the editor
  await click(`document.querySelector("textarea[name='body-1-value']").closest(".richtext-editor").querySelector(".rt-tool[data-command=image]")`);
  await waitFor(`document.querySelector(".cms-modal a.image-choice") !== null`);
  await click(`document.querySelector(".cms-modal a.image-choice")`);
  await waitFor(`document.querySelector(".cms-modal form [name='image-chooser-insertion-alt_text']") !== null`);
  await evaluate(`(() => { const f = document.querySelector(".cms-modal form");
    const r = f.querySelector("[name='image-chooser-insertion-format'][value=left]") || f.querySelector("[name='image-chooser-insertion-format']");
    if (r.tagName === "SELECT") r.value = "left"; else r.checked = true;
    f.querySelector("[name='image-chooser-insertion-alt_text']").value = "A kitten";
    f.requestSubmit(); return true; })()`);
  results.richtext_image = await waitFor(`document.querySelector(".cms-modal") === null &&
    /data-embedtype="image"[^>]*|alt="A kitten"/.test(document.querySelector("textarea[name='body-1-value']").value) &&
    document.querySelector("textarea[name='body-1-value']").value.indexOf("A kitten") >= 0`);
  // a document link in rich text: words selected, the "Document" tool, a document chosen in the modal
  await evaluate(`(() => { const c = document.querySelector("textarea[name='body-1-value']").closest(".richtext-editor").querySelector(".rt-content");
    c.focus(); const r = document.createRange(); const t = Array.from(c.querySelector("p").childNodes).find(n => n.nodeType === 3 && n.textContent === "Hi ");
    r.selectNodeContents(t);
    const sel = window.getSelection(); sel.removeAllRanges(); sel.addRange(r); return true; })()`);
  await click(`document.querySelector("textarea[name='body-1-value']").closest(".richtext-editor").querySelector(".rt-tool[data-command=documentlink]")`);
  await waitFor(`document.querySelector(".cms-modal a.document-choice") !== null`);
  await click(`document.querySelector(".cms-modal a.document-choice")`);
  results.richtext_document = await waitFor(`document.querySelector(".cms-modal") === null &&
    /<a [^>]*data-linktype="document"[^>]*>Hi <[/]a>/.test(document.querySelector("textarea[name='body-1-value']").value) &&
    /data-id="[0-9]+"/.test(document.querySelector("textarea[name='body-1-value']").value)`);
  results.richtext_value = await evaluate(`document.querySelector("textarea[name='body-1-value']").value`);

  // an InlinePanel (max 3 children): A, B and C added, B's rich text typed, B moved up, C deleted, then saved; then A
  // dragged back above B and saved again
  if (inlineAddPath) {
    await s("Page.navigate", { url: base + inlineAddPath });
    await waitFor(`document.querySelector("form#page-edit-form") !== null && document.querySelector("#id_items-ADD") !== null`);
    await evaluate(`document.querySelector("input[name=title]").value = "Inline page"`);
    const ikids = `Array.from(document.querySelector("#id_items-FORMS").children).filter(c => !c.hidden)`;
    for (let i = 0; i < 3; i++) await click(`document.querySelector("#id_items-ADD")`);
    results.inline_added = await evaluate(`${ikids}.length === 3 && document.querySelector("input[name='items-TOTAL_FORMS']").value === "3" &&
      document.querySelector("input[name='items-2-ORDER']").value === "3"`);
    results.inline_max = await evaluate(`document.querySelector("#id_items-ADD").disabled === true`);
    await evaluate(`document.querySelector("input[name='items-0-caption']").value = "A"`);
    await evaluate(`document.querySelector("input[name='items-1-caption']").value = "B"`);
    await evaluate(`document.querySelector("input[name='items-2-caption']").value = "C"`);
    await evaluate(`(() => { const c = document.querySelector("#inline_child_items-1 .richtext-editor .rt-content");
      c.innerHTML = "<p>Bee <b>body</b></p>"; c.dispatchEvent(new Event("input", { bubbles: true })); return true; })()`);
    results.inline_richtext = await evaluate(`document.querySelector("textarea[name='items-1-body']").value === "<p>Bee <b>body</b></p>"`);
    await click(`document.querySelector("#inline_child_items-1 [data-inline-panel-child-move-up]")`);
    results.inline_moved = await evaluate(`${ikids}[0].id === "inline_child_items-1" &&
      document.querySelector("input[name='items-1-ORDER']").value === "1" && document.querySelector("input[name='items-0-ORDER']").value === "2"`);
    await click(`document.querySelector("#inline_child_items-2 [data-inline-panel-child-delete]")`);
    results.inline_deleted = await evaluate(`document.querySelector("input[name='items-2-DELETE']").value === "1" && ${ikids}.length === 2 &&
      document.querySelector("#id_items-ADD").disabled === false`);
    await click(`document.querySelector("button[name=action-save]")`);
    results.inline_saved = await waitFor(`location.pathname.endsWith("/edit/") && document.querySelector("#id_items-FORMS") !== null`);
    results.inline_reshown = await evaluate(`${ikids}.length === 2 && document.querySelector("input[name='items-0-caption']").value === "B" &&
      document.querySelector("input[name='items-INITIAL_FORMS']").value === "2"`);
    // A (the second child) dragged by its handle above B with the mouse, then saved again
    await evaluate(`document.querySelector("#id_items-FORMS").scrollIntoView({ block: "center" })`);
    const at = await evaluate(`(() => { const h = document.querySelector("#inline_child_items-1 [data-inline-panel-child-drag]").getBoundingClientRect();
      const t = document.querySelector("#inline_child_items-0").getBoundingClientRect();
      return { x: h.left + h.width / 2, y: h.top + h.height / 2, ty: t.top + 2 }; })()`);
    await s("Input.dispatchMouseEvent", { type: "mousePressed", x: at.x, y: at.y, button: "left", buttons: 1, clickCount: 1 });
    for (const y of [at.y - 10, (at.y + at.ty) / 2, at.ty])
      await s("Input.dispatchMouseEvent", { type: "mouseMoved", x: at.x, y, button: "left", buttons: 1 });
    await s("Input.dispatchMouseEvent", { type: "mouseReleased", x: at.x, y: at.ty, button: "left", buttons: 0, clickCount: 1 });
    results.inline_drag_order = await evaluate(`${ikids}.map(c => c.id + ":" + (c.querySelector("input[name$='-ORDER']") || {}).value).join(",")`);
    results.inline_dragged = await evaluate(`${ikids}[0].id === "inline_child_items-1" && ${ikids}[1].id === "inline_child_items-0" &&
      document.querySelector("input[name='items-1-ORDER']").value === "1" && document.querySelector("input[name='items-0-ORDER']").value === "2" &&
      !document.querySelector(".inline-panel-child-dragging")`);
    await click(`document.querySelector("button[name=action-save]")`);
    results.inline_resaved = await waitFor(`document.querySelector("#id_items-FORMS") !== null &&
      document.querySelector("input[name='items-0-caption']")?.value === "A"`);
  }
  // panels (#559): window.wagtail.editHandler, a collapsed MultiFieldPanel, a field's error message, the formset events
  // and a MultipleChooserPanel of images (two ticked in the chooser: two children), then saved
  if (panelsAddPath) {
    await s("Page.navigate", { url: base + panelsAddPath });
    await waitFor(`document.querySelector("form#page-edit-form") !== null && window.wagtail && window.wagtail.editHandler`);
    results.panels_api = await evaluate(`(() => { const h = window.wagtail.editHandler;
      const t = h.getPanelByName("title"); t.getBoundWidget().setValue("Panels page");
      return h.type === "TabbedInterface" && h.prefix === "panel" && h.children[0].type === "ObjectList" && t.type === "FieldPanel" &&
        document.querySelector("input[name=title]").value === "Panels page" && t.getBoundWidget().getValue() === "Panels page" &&
        h.getPanelByName("intro").type === "FieldPanel" && h.getPanelByName("gallery").type === "MultipleChooserPanel" &&
        h.getPanelByName("nonexistent") === null; })()`);
    results.panels_error = await evaluate(`(() => { const p = window.wagtail.editHandler.getPanelByName("cost");
      const none = p.getErrorMessage() === null; p.setErrorMessage("Too dear"); const set = p.getErrorMessage() === "Too dear" && p.element.classList.contains("error");
      p.setErrorMessage(null); return none && set && p.getErrorMessage() === null; })()`);
    const intro = `document.querySelector("input[name=intro]")`;
    results.panels_collapsed = await evaluate(`getComputedStyle(${intro}.closest(".field")).display === "none"`);
    await click(`${intro}.closest("fieldset").querySelector("[data-panel-toggle]")`);
    results.panels_expanded = await evaluate(`getComputedStyle(${intro}.closest(".field")).display !== "none" &&
      ${intro}.closest("fieldset").querySelector("[data-panel-toggle]").getAttribute("aria-expanded") === "true"`);
    await evaluate(`${intro}.value = "Intro"`);
    results.formset_ready = await evaluate(`window.__formsetEvents.indexOf("ready:gallery") >= 0`);
    await click(`document.querySelector("#id_gallery-OPEN_MODAL")`);
    await waitFor(`document.querySelectorAll(".cms-modal input[data-multiple-choice]").length >= 2`);
    await evaluate(`(() => { document.querySelectorAll(".cms-modal input[data-multiple-choice]").forEach((b, i) => { if (i < 2) b.checked = true; });
      document.querySelector(".cms-modal [data-multiple-choice-submit]").click(); return true; })()`);
    const gkids = `Array.from(document.querySelector("#id_gallery-FORMS").children).filter(c => !c.hidden)`;
    results.multiple_chosen = await waitFor(`document.querySelector(".cms-modal") === null && ${gkids}.length === 2 &&
      document.querySelector("input[name='gallery-0-image']").value !== "" && document.querySelector("input[name='gallery-1-image']").value !== "" &&
      document.querySelector("input[name='gallery-0-image']").closest(".chooser").querySelector(".chooser-title").textContent !== ""`);
    results.formset_added = await evaluate(`window.__formsetEvents.filter(e => e === "added:gallery").length === 2`);
    // addForm() (a third child), then deleted
    await evaluate(`window.wagtail.editHandler.getPanelByName("gallery").addForm()`);
    await click(`document.querySelector("#inline_child_gallery-2 [data-inline-panel-child-delete]")`);
    results.formset_removed = await evaluate(`window.__formsetEvents.indexOf("removed:gallery") >= 0 && ${gkids}.length === 2`);
    await click(`document.querySelector("button[name=action-save]")`);
    results.panels_saved = await waitFor(`location.pathname.endsWith("/edit/") && document.querySelector("#id_gallery-FORMS") !== null`);
  }
  // the stream editor (#552): the block picker, inserting between blocks and at the top, duplicating, collapsing with a
  // summary, a StructBlock's settings, a block's preview in the picker; then saved
  if (blocksAddPath) {
    await s("Page.navigate", { url: base + blocksAddPath });
    await waitFor(`document.querySelector("form#page-edit-form") !== null && document.querySelector("[data-block-picker-toggle]") !== null`);
    await evaluate(`document.querySelector("input[name=title]").value = "Blocks page"`);
    const bkids = `Array.from(document.querySelector(".block-stream[data-prefix=body] > .sequence-children").children).filter(c => !c.hidden)`;
    const picker = `document.querySelector(".block-stream[data-prefix=body] [data-block-picker]")`;
    const pick = type => click(`${picker}.querySelector("[data-type=${type}]")`);
    await click(`document.querySelector(".block-stream[data-prefix=body] > .sequence-add > [data-block-picker-toggle]")`);
    results.picker_open = await evaluate(`!${picker}.hidden && Array.from(${picker}.querySelectorAll(".block-picker-group-heading")).map(h => h.textContent).join() === "Text"`);
    await pick("heading");
    results.picker_closed = await evaluate(`${picker}.hidden && ${bkids}.length === 1`);
    await evaluate(`document.querySelector("input[name='body-0-value']").value = "A"`);
    await click(`document.querySelector(".block-stream[data-prefix=body] > .sequence-add > [data-block-picker-toggle]")`);
    await pick("para");
    await evaluate(`document.querySelector("input[name='body-1-value']").value = "C"`);
    // B inserted between A and C
    await click(`document.querySelector(".sequence-child[data-index='0'] > [data-sequence-insert]")`);
    results.picker_at_insert = await evaluate(`!${picker}.hidden && ${picker}.parentNode === document.querySelector(".sequence-child[data-index='0']")`);
    await pick("para");
    await evaluate(`document.querySelector("input[name='body-2-value']").value = "B"`);
    const vals = `${bkids}.map(c => c.querySelector(".sequence-child-body input").value).join()`;
    const orders = `${bkids}.map(c => c.querySelector(":scope > input[name$='-order']").value).join()`;
    results.inserted = await evaluate(`${vals} === "A,B,C" && ${orders} === "0,1,2" && document.querySelector("input[name=body-count]").value === "3"`);
    // B duplicated: a copy after it, at the next position, with no id
    await click(`document.querySelector(".sequence-child[data-index='2'] > .sequence-child-header .sequence-duplicate")`);
    results.duplicated = await evaluate(`${vals} === "A,B,B,C" && ${bkids}[2].dataset.index === "3" &&
      ${bkids}[2].querySelector("input[name='body-3-value']") !== null && ${bkids}[2].querySelector("input[name='body-3-type']").value === "para" &&
      document.querySelector("input[name='body-3-id']").value === "" && ${orders} === "0,1,2,3" && document.querySelector("input[name=body-count]").value === "4"`);
    // a person (a StructBlock with label_format and settings): collapsed, its summary; its settings opened
    await click(`document.querySelector(".block-stream[data-prefix=body] > .sequence-add > [data-block-picker-toggle]")`);
    await pick("person");
    await evaluate(`(() => { for (const [n, v] of [["first_name", "Ada"], ["surname", "Lovelace"]]) {
      const i = document.querySelector("input[name='body-4-value-" + n + "']"); i.value = v; i.dispatchEvent(new Event("input", { bubbles: true })); } return true; })()`);
    const person = `document.querySelector(".sequence-child[data-index='4']")`;
    results.settings_hidden = await evaluate(`${person}.querySelector("[data-block-settings]").hidden === true`);
    await click(`${person}.querySelector("[data-block-settings-toggle]")`);
    results.settings_shown = await evaluate(`${person}.querySelector("[data-block-settings]").hidden === false`);
    await evaluate(`document.querySelector("input[name='body-4-value-email']").value = "ada@example.com"`);
    await click(`${person}.querySelector(":scope > .sequence-child-header > [data-sequence-toggle]")`);
    results.collapsed = await evaluate(`getComputedStyle(${person}.querySelector(":scope > .sequence-child-body")).display === "none" &&
      ${person}.querySelector("[data-block-summary]").textContent === "Lovelace, Ada"`);
    // a block's preview in the picker: its preview page in an iframe, with its description
    await click(`document.querySelector(".block-stream[data-prefix=body] > .sequence-add > [data-block-picker-toggle]")`);
    await evaluate(`${picker}.querySelector("[data-type=quote]").dispatchEvent(new MouseEvent("mouseover", { bubbles: true }))`);
    results.previewed = await waitFor(`(() => { const f = ${picker}.querySelector("[data-block-picker-preview] iframe");
      return f && f.contentDocument && f.contentDocument.querySelector(".my-preview-wrapper") !== null &&
        f.contentDocument.body.textContent.indexOf("Hmm") >= 0 &&
        ${picker}.querySelector(".block-picker-preview-description").textContent === "A quote"; })()`);
    if (!results.previewed) results.preview_debug = await evaluate(`(() => { const pv = ${picker}.querySelector("[data-block-picker-preview]");
      const f = pv.querySelector("iframe"); return { hidden: pv.hidden, html: pv.innerHTML, picker_hidden: ${picker}.hidden,
        doc: f && f.contentDocument ? f.contentDocument.documentElement.outerHTML.slice(0, 500) : null }; })()`);
    await evaluate(`document.dispatchEvent(new KeyboardEvent("keydown", { key: "Escape" }))`);
    // a block inserted at the top
    await click(`document.querySelector(".block-stream[data-prefix=body] > [data-sequence-insert]")`);
    await pick("heading");
    await evaluate(`document.querySelector("input[name='body-5-value']").value = "Top"`);
    results.inserted_top = await evaluate(`${bkids}[0].dataset.index === "5" && ${orders} === "0,1,2,3,4,5"`);
    await click(`document.querySelector("button[name=action-save]")`);
    results.blocks_saved = await waitFor(`location.pathname.endsWith("/edit/") && document.querySelector(".block-stream[data-prefix=body]") !== null`);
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
