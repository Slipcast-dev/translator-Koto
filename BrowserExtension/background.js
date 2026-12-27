import { createPageTranslation } from "./page-translation.js";

// MV3 worker хранит только текущие запросы. Текст не записывается в storage или журнал.
const HOST = "dev.slipcast.koto";
let nativePort = null;
const pending = new Map();

function connection() {
  if (nativePort) return nativePort;
  const port = chrome.runtime.connectNative(HOST);
  nativePort = port;
  port.onMessage.addListener((frame) => {
    if (!frame || frame.v !== 1 || typeof frame.id !== "string") return;
    const job = pending.get(frame.id);
    if (!job) return;
    pending.delete(frame.id);
    clearTimeout(job.timer);
    if (frame.type === "translated" && typeof frame.payload?.text === "string") job.resolve(frame.payload.text);
    else job.reject(new Error(frame.payload?.code || "bridge_error"));
  });
  port.onDisconnect.addListener(() => {
    // Читаем lastError, но не выводим потенциально содержащую пути строку в console.
    void chrome.runtime.lastError;
    if (nativePort === port) nativePort = null;
    for (const job of pending.values()) { clearTimeout(job.timer); job.reject(new Error("connection_lost")); }
    pending.clear();
  });
  return port;
}
function translate(text, source, target, pageOrigin) {
  if (!text.trim() || text.length > 20000 || pending.size >= 4) return Promise.reject(new Error("invalid_or_busy"));
  const id = crypto.randomUUID();
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      pending.delete(id);
      try { nativePort?.postMessage({v:1,id:crypto.randomUUID(),type:"cancel",payload:{requestID:id}}); } catch {}
      reject(new Error("timeout"));
    }, 250000);
    pending.set(id, {resolve,reject,timer});
    try { connection().postMessage({v:1,id,type:"translate",payload:{text,source,target,pageOrigin}}); }
    catch { clearTimeout(timer); pending.delete(id); reject(new Error("native_host_unavailable")); }
  });
}
function cancelRequests() {
  for (const [id, job] of pending) {
    try { nativePort?.postMessage({v:1,id:crypto.randomUUID(),type:"cancel",payload:{requestID:id}}); } catch {}
    clearTimeout(job.timer);
    job.reject(new Error("cancelled"));
  }
  pending.clear();
}
async function execute(tabId, func, args=[], documentId) {
  const target = documentId ? {tabId,documentIds:[documentId]} : {tabId};
  const results = await chrome.scripting.executeScript({target,func,args});
  return results[0]?.result;
}
async function activeTab() {
  const [tab] = await chrome.tabs.query({active:true,currentWindow:true});
  if (!tab?.id || !/^https?:\/\//i.test(tab.url || "")) throw new Error("unsupported_page");
  return {tabId:tab.id};
}
// Origin и текст читаются синхронно в одном document. URL из tabs.query
// мог устареть до injection; documentId также закрепляет последующее добавление перевода.
async function snapshot(tabId, func, args=[]) {
  const [injection] = await chrome.scripting.executeScript({target:{tabId},func,args});
  const value = injection?.result;
  if (!injection?.documentId || !value || !/^https?:\/\//i.test(value.pageOrigin || "")) {
    throw new Error("unsupported_page");
  }
  return {...value,documentId:injection.documentId};
}
const act = createPageTranslation({translate, cancelRequests, execute, activeTab, snapshot, maxConcurrent: 4});
chrome.runtime.onMessage.addListener((message,sender,respond) => {
  // Команды принимает только собственный popup; content scripts не получают native RPC.
  if (sender.id !== chrome.runtime.id || sender.tab) return false;
  act(message).then(respond).catch(error => respond({ok:false,error:String(error.message)}));
  return true;
});
