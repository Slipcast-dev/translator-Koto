import assert from "node:assert/strict";
import { readFile } from "node:fs/promises";
import { randomUUID } from "node:crypto";
import { test } from "node:test";
import vm from "node:vm";

const root = new URL("../BrowserExtension/", import.meta.url);
const read = (name) => readFile(new URL(name, root), "utf8");
const catalogs = Object.fromEntries(await Promise.all(
  ["en", "ru"].map(async (locale) => [
    locale, JSON.parse(await read("_locales/" + locale + "/messages.json")),
  ]),
));
const manifest = JSON.parse(await read("manifest.json"));
const safariManifest = JSON.parse(await readFile(new URL("../SafariExtension/manifest.json", import.meta.url), "utf8"));
const sharedSource = await read("page-translation.js");

async function loadWorker(source, context) {
  const worker = new vm.SourceTextModule(source, { context });
  const shared = new vm.SourceTextModule(sharedSource, { context });
  await worker.link((specifier) => {
    assert.equal(specifier, "./page-translation.js");
    return shared;
  });
  await worker.evaluate();
}
const identity = JSON.parse(await read("identity.json"));
const html = await read("popup.html");
const sources = Object.fromEntries(await Promise.all(
  ["i18n.js", "popup.js", "background.js"].map(async (name) => [name, await read(name)]),
));

// Минимальный DOM-adapter проверяет действия production popup без браузера.
// Нативный chrome.i18n и реальная вёрстка отдельно проверяются в Chrome.
class Element {
  constructor() {
    this.options = [];
    this.style = {};
    this.value = "";
    this.textContent = "";
    this.dataset = {};
    this.listeners = new Map();
  }
  add(option) {
    this.options.push(option);
    if (this.options.length === 1) this.value = option.value;
  }
  addEventListener(name, listener) { this.listeners.set(name, listener); }
  async trigger(name) { return this.listeners.get(name)?.(); }
}

async function fixture(locale, preferences = { source: "en", target: "ja" }, numberRegion) {
  const language = locale.split(/[-_]/)[0] === "ru" ? "ru" : "en";
  const elements = Object.fromEntries(
    ["source", "target", "selection", "page", "clear", "cancel", "status", "result", "follow"]
      .map((id) => [id, new Element()]),
  );
  const translated = [];
  for (const match of html.matchAll(/<[^>]+data-i18n="([^"]+)"[^>]*>/g)) {
    const id = match[0].match(/\bid="([^"]+)"/)?.[1];
    const element = id ? elements[id] : new Element();
    element.dataset.i18n = match[1];
    translated.push(element);
  }
  const document = {
    documentElement: {},
    getElementById: (id) => elements[id],
    querySelectorAll: () => translated,
    createElement(tag) { assert.equal(tag, "span"); return new Element(); },
  };
  const storageWrites = [];
  const requests = [];
  const state = {
    browserResults: [], unsupported: false, nativeError: null,
    lastAction: null, workerListener: null, applyDOM: false, targets: [],
    nativeText: "<b>translated fixture</b>", inserted: [],
  };
  const nativeListeners = {};
  const chrome = {
    i18n: {
      // Здесь моделируется документированный общий/резервный lookup Chrome.
      // Это не утверждение о проверке нативной локали в настоящем браузере.
      getMessage(key, substitutions = []) {
        const entry = catalogs[language][key] || catalogs.en[key];
        if (!entry) return "";
        let value = entry.message;
        for (const [name, placeholder] of Object.entries(entry.placeholders || {})) {
          const index = Number(placeholder.content.slice(1)) - 1;
          value = value.replaceAll("$" + name.toUpperCase() + "$", substitutions[index]);
        }
        return value;
      },
    },
    storage: { local: {
      async get() { return { ...preferences }; },
      async set(value) { storageWrites.push(value); },
    } },
    tabs: { async query() {
      return [{ id: 7, url: state.unsupported ? "chrome://settings" : "https://fixture.test/" }];
    } },
    scripting: { async executeScript({ target, func, args = [] }) {
      state.targets.push(target);
      if (state.applyDOM && args.length === 3) {
        return [{ result: func(...args) }];
      }
      assert.ok(state.browserResults.length, "Unexpected browser injection");
      let result = state.browserResults.shift();
      if (typeof result === "string") result = {text:result,pageOrigin:"https://fixture.test"};
      if (Array.isArray(result)) result = {segments:result,pageOrigin:"https://fixture.test"};
      return [{ result, documentId:"fixture-document" }];
    } },
    runtime: {
      id: identity.id,
      onMessage: { addListener(listener) { state.workerListener = listener; } },
      connectNative(host) {
        assert.equal(host, "dev.slipcast.koto");
        return {
          onMessage: { addListener(listener) { nativeListeners.message = listener; } },
          onDisconnect: { addListener(listener) { nativeListeners.disconnect = listener; } },
          postMessage(frame) {
            if (frame.type !== "translate") return;
            requests.push(frame);
            queueMicrotask(() => nativeListeners.message({
              v: 1, id: frame.id,
              type: state.nativeError ? "error" : "translated",
              payload: state.nativeError
                ? { code: state.nativeError }
                : { text: state.nativeText },
            }));
          },
        };
      },
      async sendMessage(message) {
        state.lastAction = message;
        return new Promise((resolve) => {
          assert.equal(state.workerListener(message, { id: identity.id }, resolve), true);
        });
      },
    },
  };
  // Регион Intl моделируется отдельно от выбранного каталога ru/en.
  const regionalIntl = Object.create(Intl);
  regionalIntl.NumberFormat = class extends Intl.NumberFormat {
    constructor(localeArg, options) { super(localeArg ?? numberRegion, options); }
  };
  const injectedWindow = { __kotoSlipcastNodes: new Map() };
  const context = vm.createContext({
    chrome, document, Intl: regionalIntl, window: injectedWindow, location: { origin: "https://fixture.test" },
    URL, Map, Set, crypto: { randomUUID },
    setTimeout, clearTimeout, queueMicrotask,
    Option: class { constructor(text, value) { this.text = text; this.value = value; } },
  });
  await loadWorker(sources[manifest.background.service_worker], context);
  const i18n = new vm.SourceTextModule(sources["i18n.js"], { context });
  await i18n.link(() => { throw new Error("Unexpected i18n dependency"); });
  const popup = new vm.SourceTextModule(sources["popup.js"], { context });
  await popup.link((specifier) => {
    assert.equal(specifier, "./i18n.js");
    return i18n;
  });
  await popup.evaluate();
  await Promise.resolve();
  return { elements, translated, document, state, storageWrites, requests, i18n, injectedWindow, context };
}

test("catalogs, manifest, placeholders and extension identity", async () => {
  assert.equal(manifest.background.type, "module");
  assert.equal(safariManifest.background.type, "module");
  assert.equal(safariManifest.version, manifest.version);
  assert.equal(manifest.default_locale, "en");
  assert.equal(manifest.key, identity.key);
  assert.deepEqual(manifest.permissions, ["activeTab", "scripting", "nativeMessaging", "storage"]);
  assert.deepEqual(Object.keys(catalogs.en).sort(), Object.keys(catalogs.ru).sort());
  for (const [key, entry] of Object.entries(catalogs.en)) {
    assert.ok(entry.message && entry.description, key);
    assert.ok(catalogs.ru[key].message && catalogs.ru[key].description, key);
    assert.deepEqual(entry.placeholders || {}, catalogs.ru[key].placeholders || {});
  }
  for (const reference of JSON.stringify(manifest).matchAll(/__MSG_(\w+)__/g)) {
    assert.ok(catalogs.en[reference[1]], reference[1]);
  }
  assert.match(html, /script type="module" src="popup.js"/);
});

for (const locale of ["en", "ru", "en-GB", "ru-RU", "de-DE"]) {
  test("popup and worker behavior: " + locale, async () => {
    const f = await fixture(locale);
    const ru = locale.startsWith("ru");
    assert.equal(f.document.documentElement.lang, ru ? "ru" : "en");
    assert.equal(f.document.documentElement.dir, "ltr");
    assert.equal(f.elements.selection.textContent, ru ? "Перевести выделение" : "Translate selection");
    assert.equal(f.elements.source.options[0].text, ru ? "Определить язык" : "Detect language");
    assert.equal(f.elements.target.options.find((o) => o.value === "de").text, ru ? "немецкий" : "German");
    assert.equal(f.elements.source.value, "en");
    assert.equal(f.elements.target.value, "ja");
    assert.equal(f.storageWrites.length, 0, "Changing UI language must not rewrite the pair");
    assert.equal(f.elements.source.options.length, 20);
    assert.equal(f.elements.target.options.length, 19);

    f.state.browserResults = ["synthetic selection"];
    await f.elements.selection.trigger("click");
    assert.equal(f.elements.result.textContent, "<b>translated fixture</b>");
    assert.equal(f.elements.result.lang, "ja");
    assert.equal(f.elements.status.textContent, ru ? "Готово" : "Done");
    assert.equal(f.requests[0].payload.source, "en");
    assert.equal(f.requests[0].payload.target, "ja");

    f.state.browserResults = [[{ id: 0, text: "A" }, { id: 1, text: "B" }], 2];
    await f.elements.page.trigger("click");
    assert.equal(f.elements.status.textContent, ru
      ? "Переведены 2 видимых фрагмента." : "Translated 2 visible fragments.");

    f.state.browserResults = [undefined];
    await f.elements.clear.trigger("click");
    assert.equal(f.elements.status.textContent, ru ? "Перевод убран" : "Translation removed");
    await f.elements.cancel.trigger("click");
    assert.equal(f.elements.status.textContent, ru ? "Отменено" : "Cancelled");

    f.state.unsupported = true;
    await f.elements.selection.trigger("click");
    assert.equal(f.elements.status.textContent, ru
      ? "На этой странице перевод недоступен." : "Translation is unavailable on this page.");
    f.state.unsupported = false;
    f.state.nativeError = "models_missing";
    f.state.browserResults = ["synthetic selection"];
    await f.elements.selection.trigger("click");
    assert.match(f.elements.status.textContent, ru ? /Языковые ресурсы Apple/ : /Apple language resources/);

    f.elements.target.value = "de";
    await f.elements.target.trigger("change");
    assert.equal(f.storageWrites.length, 1);
    assert.equal(f.storageWrites[0].source, "en");
    assert.equal(f.storageWrites[0].target, "de");
  });
}

for (const locale of ["en", "ru"]) {
  test("error coverage, fallback and plural forms: " + locale, async () => {
    const f = await fixture(locale);
    const api = f.i18n.namespace;
    for (const key of Object.keys(catalogs.en).filter((k) => k.startsWith("error_"))) {
      const code = key.slice("error_".length);
      assert.equal(api.errorMessage(code), catalogs[locale][key].message);
    }
    assert.equal(api.errorMessage("unexpected_private_detail"), catalogs[locale].error_bridge_error.message);
    assert.equal(api.message("absent_key"), catalogs[locale].error_bridge_error.message);
    assert.equal(api.completionMessage({ status: "page_translated", count: -1 }),
      catalogs[locale].error_bridge_error.message);
    const expected = locale === "ru"
      ? ["Переведено 0 видимых фрагментов.", "Переведён 1 видимый фрагмент.",
         "Переведены 2 видимых фрагмента.", "Переведено 5 видимых фрагментов.",
         "Переведён 21 видимый фрагмент.", "Переведены 22 видимых фрагмента."]
      : ["Translated 0 visible fragments.", "Translated 1 visible fragment.",
         "Translated 2 visible fragments.", "Translated 5 visible fragments.",
         "Translated 21 visible fragments.", "Translated 22 visible fragments."];
    for (const [index, count] of [0, 1, 2, 5, 21, 22].entries()) {
      assert.equal(api.completionMessage({ status: "page_translated", count }), expected[index]);
    }
  });
}

test("initial auto→ru defaults are independent of UI language", async () => {
  for (const locale of ["en", "ru"]) {
    const f = await fixture(locale, { source: "auto", target: "ru" });
    assert.equal(f.elements.source.value, "auto");
    assert.equal(f.elements.target.value, "ru");
    assert.equal(f.storageWrites.length, 0);
  }
});

test("missing local translation uses the default English catalog", async () => {
  const original = catalogs.ru.done;
  try {
    delete catalogs.ru.done;
    const f = await fixture("ru");
    assert.equal(f.i18n.namespace.message("done"), "Done");
  } finally {
    catalogs.ru.done = original;
  }
});

test("worker rejects foreign senders and tab senders", async () => {
  const f = await fixture("en");
  let responded = false;
  const respond = () => { responded = true; };
  assert.equal(f.state.workerListener({ action: "cancel" }, { id: "foreign" }, respond), false);
  assert.equal(f.state.workerListener(
    { action: "cancel" }, { id: identity.id, tab: { id: 7 } }, respond,
  ), false);
  assert.equal(responded, false);
  assert.equal(f.requests.length, 0);
});

test("number region is independent of popup language", async () => {
  for (const [locale, region, expected] of [
    ["ru", "en-US", "12,345"], ["en", "de-DE", "12.345"],
    ["en", "ru-RU", "12 345"],
  ]) {
    const f = await fixture(locale, undefined, region);
    const text = f.i18n.namespace.completionMessage({
      status: "page_translated", count: 12345,
    }).replaceAll("\u00a0", " ").replaceAll("\u202f", " ");
    assert.ok(text.includes(expected), text);
  }
});

test("page insertion isolates RTL without changing translated text", async () => {
  const f = await fixture("en", { source: "en", target: "ar" });
  f.state.applyDOM = true;
  f.state.nativeText = "مرحبا بالعالم — Hello {name}";
  const parent = {
    insertBefore(element) { f.state.inserted.push(element); },
  };
  f.injectedWindow.__kotoSlipcastNodes.set(0, {
    node: { isConnected: true, textContent: "Hello", parentNode: parent },
    original: "Hello", output: null,
  });
  f.state.browserResults = [[{ id: 0, text: "Hello" }]];
  await f.elements.page.trigger("click");
  assert.equal(f.state.inserted.length, 1);
  const element = f.state.inserted[0];
  assert.equal(element.textContent, f.state.nativeText);
  assert.equal(element.lang, "ar");
  assert.equal(element.dir, "auto");
  assert.equal(element.style.unicodeBidi, "isolate");
  assert.equal(f.elements.status.textContent, "Translated 1 visible fragment.");
});

// tabs.query всё ещё сообщает старый URL; текст уже из нового документа.
// RPC обязан использовать origin снимка, а не исходный URL вкладки.
test("selection navigation uses origin captured with text", async () => {
  const f = await fixture("en");
  f.state.browserResults = [{text:"private mail fixture",pageOrigin:"https://mail.google.com"}];
  await f.elements.selection.trigger("click");
  assert.equal(f.requests[0].payload.pageOrigin,"https://mail.google.com");
});
test("page snapshot origin and destination document stay bound", async () => {
  const f = await fixture("en");
  f.state.browserResults = [{segments:[{id:0,text:"private fixture"}],pageOrigin:"https://mail.google.com"},1];
  await f.elements.page.trigger("click");
  assert.equal(f.requests[0].payload.pageOrigin,"https://mail.google.com");
  assert.deepEqual(Array.from(f.state.targets.at(-1).documentIds),["fixture-document"]);
});
test("unsupported snapshot origin sends no text", async () => {
  const f = await fixture("en");
  f.state.browserResults = [{text:"private fixture",pageOrigin:"null"}];
  await f.elements.selection.trigger("click");
  assert.equal(f.requests.length,0);
});

test("explicit source batches short fragments into one request", async () => {
  const f = await fixture("en");
  f.state.nativeText = "один\nдва";
  f.state.browserResults = [[{ id: 0, text: "one" }, { id: 1, text: "two\n  lines" }], 2];
  await f.elements.page.trigger("click");
  assert.equal(f.requests.length, 1);
  assert.equal(f.requests[0].payload.text, "one\ntwo lines");
});

test("automatic source never merges fragments of possibly different languages", async () => {
  const f = await fixture("en", { source: "auto", target: "ru" });
  f.state.browserResults = [[{ id: 0, text: "one" }, { id: 1, text: "zwei" }], 2];
  await f.elements.page.trigger("click");
  assert.deepEqual(f.requests.map((r) => r.payload.text), ["one", "zwei"]);
});

test("scroll following translates new text and stops after cancel", async () => {
  const f = await fixture("en", { source: "en", target: "ru" });
  const waits = [];
  // Таймер наблюдения управляется тестом; остальные таймеры (таймаут запроса) настоящие.
  f.context.setTimeout = (callback, delay) => delay === 1200 ? waits.push(callback) : setTimeout(callback, delay);
  const settle = () => new Promise((resolve) => setImmediate(resolve));
  f.elements.follow.checked = true;
  f.state.browserResults = [[{ id: 0, text: "first" }], 1];
  await f.elements.page.trigger("click");
  assert.match(f.elements.status.textContent, /while you scroll/);
  assert.equal(waits.length, 1);

  f.state.browserResults = [{ segments: [{ id: 1, text: "scrolled" }], pageOrigin: "https://fixture.test" }, 1];
  waits.shift()();
  await settle();
  assert.deepEqual(f.requests.map((r) => r.payload.text), ["first", "scrolled"]);
  assert.deepEqual(Array.from(f.state.targets.at(-1).documentIds), ["fixture-document"]);
  assert.equal(waits.length, 1);

  await f.elements.cancel.trigger("click");
  waits.shift()();
  await settle();
  assert.equal(f.requests.length, 2);
  assert.equal(waits.length, 0, "cancel ends the watcher without further page reads");
});

test("scroll following stops when the document is replaced", async () => {
  const f = await fixture("en", { source: "en", target: "ru" });
  const waits = [];
  f.context.setTimeout = (callback, delay) => delay === 1200 ? waits.push(callback) : setTimeout(callback, delay);
  f.elements.follow.checked = true;
  f.state.browserResults = [[{ id: 0, text: "first" }], 1];
  await f.elements.page.trigger("click");
  f.state.browserResults = [{ segments: [], pageOrigin: "https://fixture.test", gone: true }];
  waits.shift()();
  await new Promise((resolve) => setImmediate(resolve));
  assert.equal(waits.length, 0);
});

const safariSource = await readFile(new URL("../SafariExtension/" + safariManifest.background.service_worker, import.meta.url), "utf8");

// Для модулей обоих расширений проверяем один и тот же реальный код сборщика.
test("visible fixed text survives an offscreen ancestor; paint containment prunes 25,000 nodes", async () => {
  let rangeChecks = 0;
  const makeContainer = (top, bottom, children, style = {}) => ({
    nodeType: 1,
    matches: () => false,
    closest: () => null,
    getBoundingClientRect: () => ({ width: 800, height: bottom - top, top, bottom }),
    children,
    style,
  });
  const makeText = (text, parent, top, bottom) => ({
    nodeType: 3, textContent: text, parentElement: parent, top, bottom,
  });
  const sections = [];
  for (let s = 0; s < 250; s++) {
    const container = makeContainer(-50000 + s * 100, -49900 + s * 100, [], { contain: "paint" });
    for (let i = 0; i < 100; i++) container.children.push(makeText("offscreen", container, -50000, -49900));
    sections.push(container);
  }
  const fixed = makeContainer(100, 200, [], { position: "fixed" });
  fixed.children.push(makeText("Visible fixed text", fixed, 120, 160));
  sections.push(makeContainer(-200, -100, [fixed], { overflow: "visible" }));
  sections.push(makeContainer(-200, -100, [makeContainer(100, 200, [], { position: "absolute" })]));
  const absolute = sections.at(-1).children[0];
  absolute.children.push(makeText("Visible absolute text", absolute, 120, 160));
  const body = makeContainer(0, 800, sections);
  const NodeFilter = { SHOW_ELEMENT: 1, SHOW_TEXT: 4, FILTER_ACCEPT: 1, FILTER_REJECT: 2, FILTER_SKIP: 3 };
  const document = {
    body,
    createTreeWalker(root, whatToShow, filter) {
      function* visit(element) {
        for (const child of element.children) {
          const decision = filter(child);
          if (decision === NodeFilter.FILTER_REJECT) continue;
          if (decision === NodeFilter.FILTER_ACCEPT) yield child;
          if (child.nodeType === 1) yield* visit(child);
        }
      }
      const nodes = visit(root);
      return { nextNode: () => nodes.next().value };
    },
    createRange() {
      let target;
      return {
        selectNodeContents(node) { target = node; },
        getBoundingClientRect() {
          rangeChecks++;
          return { width: 400, height: target.bottom - target.top, top: target.top, bottom: target.bottom };
        },
      };
    },
  };
  const context = vm.createContext({
    document, window: {}, location: { origin: "https://long.test" }, innerHeight: 800, NodeFilter,
    getComputedStyle: (element) => ({ visibility: "visible", display: "block", ...element.style }),
  });
  const shared = new vm.SourceTextModule(sharedSource, { context });
  await shared.link(() => { throw new Error("Unexpected page module dependency"); });
  await shared.evaluate();
  const result = shared.namespace.collectVisible(true);
  assert.deepEqual(Array.from(result.segments, ({text}) => text), ["Visible fixed text", "Visible absolute text"]);
  assert.equal(rangeChecks, 2);
});

test("Safari worker batches explicit source and isolates automatic source", async () => {
  const sent = [];
  let listener = null;
  const browser = {
    tabs: { async query() { return [{ id: 1, url: "https://safari.test/" }]; } },
    scripting: { async executeScript({ args = [] }) {
      if (args.length === 1 && args[0] === true) {
        return [{ result: { segments: [{ id: 0, text: "one" }, { id: 1, text: "two" }], pageOrigin: "https://safari.test" } }];
      }
      return [{ result: 2 }];
    } },
    runtime: {
      id: "safari-ext",
      onMessage: { addListener(fn) { listener = fn; } },
      async sendNativeMessage(host, payload) {
        assert.equal(host, "dev.slipcast.koto.safari");
        sent.push(payload);
        return { ok: true, text: payload.text.includes("\n") ? "один\nдва" : "перевод" };
      },
    },
  };
  const ctx = vm.createContext({
    browser, Map, WeakMap, Set, URL, crypto: { randomUUID }, setTimeout, clearTimeout,
  });
  await loadWorker(safariSource, ctx);
  const call = (msg) => new Promise((resolve) => listener(msg, { id: "safari-ext" }, resolve));
  await call({ action: "page", source: "en", target: "ru", follow: false });
  assert.equal(sent.length, 1);
  assert.equal(sent[0].text, "one\ntwo");
  sent.length = 0;
  await call({ action: "page", source: "auto", target: "ru", follow: false });
  assert.deepEqual(sent.map((m) => m.text), ["one", "two"]);
});
