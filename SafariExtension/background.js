import { createPageTranslation } from "./page-translation.js";

// Фоновый скрипт Safari. Отличия от Chrome: Safari не поддерживает connectNative, поэтому каждый
// запрос идёт через sendNativeMessage в обработчик расширения, а тот обращается к мосту Koto.
// documentIds в Safari недоступны: перед вставкой перевода проверяется совпадение origin страницы.
// Текст не записывается в storage или журнал.
const api = globalThis.browser ?? globalThis.chrome;
const HOST = "dev.slipcast.koto.safari";
// Учитываются только запросы текущего поколения: отменённые не должны занимать лимит.
const inflight = new Set();

const knownCodes = new Set([
  "connection_lost", "native_host_unavailable", "timeout", "models_missing", "translation_failed",
  "cloud_not_allowed", "excluded_page", "busy", "duplicate_request", "invalid_request",
  "invalid_language", "bridge_error", "rate_limited",
]);

async function translate(text, source, target, pageOrigin) {
  if (!text.trim() || text.length > 20000 || inflight.size >= 2) throw new Error("invalid_or_busy");
  const ticket = {};
  inflight.add(ticket);
  try {
    const reply = await api.runtime.sendNativeMessage(HOST, {action: "translate", text, source, target, pageOrigin});
    if (reply?.ok && typeof reply.text === "string") return reply.text;
    throw new Error(knownCodes.has(reply?.error) ? reply.error : "bridge_error");
  } catch (error) {
    // Ошибка самого sendNativeMessage означает, что обработчик расширения недоступен.
    throw new Error(knownCodes.has(error?.message) || error?.message === "invalid_or_busy"
      ? error.message : "native_host_unavailable");
  } finally {
    inflight.delete(ticket);
  }
}

function cancelRequests() {
  if (!inflight.size) return;
  inflight.clear();
  // Обработчик закрывает соединения с мостом, и приложение прекращает начатые переводы.
  api.runtime.sendNativeMessage(HOST, {action: "cancel"})?.catch?.(() => {});
}

async function execute(tabId, func, args = []) {
  const results = await api.scripting.executeScript({target: {tabId}, func, args});
  return results[0]?.result;
}
async function activeTab() {
  const [tab] = await api.tabs.query({active: true, currentWindow: true});
  if (!tab?.id || !/^https?:\/\//i.test(tab.url || "")) throw new Error("unsupported_page");
  return {tabId: tab.id};
}
// Origin и текст читаются синхронно в одном документе.
async function snapshot(tabId, func, args = []) {
  const [injection] = await api.scripting.executeScript({target: {tabId}, func, args});
  const value = injection?.result;
  if (!value || !/^https?:\/\//i.test(value.pageOrigin || "")) throw new Error("unsupported_page");
  return value;
}

const act = createPageTranslation({translate, cancelRequests, execute, activeTab, snapshot, maxConcurrent: 2});
api.runtime.onMessage.addListener((message, sender, respond) => {
  // Команды принимает только собственный popup; content scripts не получают native RPC.
  if (sender.id !== api.runtime.id || sender.tab) return false;
  act(message).then(respond).catch(error => respond({ok: false, error: String(error.message)}));
  return true;
});
