// Enforces the Mac app's site rules in this browser. The Mac app owns rules
// and timing on 127.0.0.1; this worker reports use to it and keeps every tab
// of a site that is not open on the gate page. While the app is unreachable,
// every gated site stays on the gate page.
const api = globalThis.browser ?? globalThis.chrome;
const SERVER = "http://127.0.0.1:47321";
const GATE = api.runtime.getURL("gate.html");

// Last known rules and statuses, refreshed on every server reply.
let sites = [];

async function call(path, body) {
  const response = await fetch(SERVER + path, {
    method: body ? "POST" : "GET",
    headers: body ? { "Content-Type": "application/json" } : undefined,
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!response.ok) throw new Error(`PlusOne ${path} ${response.status}`);
  const reply = await response.json();
  sites = reply.sites;
  return reply;
}

function hostOf(url) {
  try {
    const parsed = new URL(url);
    return parsed.protocol.startsWith("http") ? parsed.hostname.toLowerCase() : null;
  } catch {
    return null;
  }
}

function siteFor(host) {
  if (!host) return null;
  return sites.find((site) => site.domains.some((d) => host === d || host.endsWith("." + d))) ?? null;
}

function gateUrl(target) {
  return `${GATE}?to=${encodeURIComponent(target)}`;
}

// Sends a tab whose site is not open to the gate page.
async function enforceTab(tab) {
  const site = siteFor(hostOf(tab.url ?? tab.pendingUrl ?? ""));
  if (site && site.status.kind !== "open") {
    await api.tabs.update(tab.id, { url: gateUrl(tab.url ?? tab.pendingUrl) });
  }
}

async function enforceAll() {
  const tabs = await api.tabs.query({});
  await Promise.all(tabs.map((tab) => enforceTab(tab).catch(() => {})));
}

async function refresh() {
  try {
    await call("/state");
  } catch {
    // Unreachable app: keep the last known domains, all closed.
    sites = sites.map((site) => ({ ...site, status: { kind: "unreachable" } }));
  }
  await enforceAll();
}

api.tabs.onUpdated.addListener((tabId, change, tab) => {
  if (change.url || change.status === "loading") enforceTab(tab).catch(() => {});
});

api.runtime.onMessage.addListener((message, sender, sendResponse) => {
  (async () => {
    try {
      if (message.type === "use") {
        const site = siteFor(message.host);
        if (!site) return sendResponse({ gated: false });
        if (message.active) await call("/use", { siteId: site.id });
        else await call("/state");
        if (sender.tab) await enforceTab(sender.tab);
        return sendResponse({ gated: true });
      }
      if (message.type === "gate") {
        const host = hostOf(message.to);
        const path = message.action === "start" ? "/countdown/start"
          : message.action === "finish" ? "/countdown/finish" : "/state";
        let site = siteFor(host);
        if (!site) await call("/state");
        site = siteFor(host);
        if (!site) return sendResponse({ site: null });
        const reply = message.action === "poll" ? await call("/state") : await call(path, { siteId: site.id });
        return sendResponse({ site: reply.sites.find((s) => s.id === site.id) ?? null });
      }
      if (message.type === "domains") {
        if (sites.length === 0) await call("/state").catch(() => {});
        return sendResponse({ domains: sites.flatMap((s) => s.domains) });
      }
    } catch {
      sendResponse({ unreachable: true });
    }
  })();
  return true;
});

// Breaks and allowances can close a site while no page is reporting; check
// periodically as a backstop.
api.alarms.create("refresh", { periodInMinutes: 0.5 });
api.alarms.onAlarm.addListener(refresh);
api.runtime.onStartup?.addListener(refresh);
api.runtime.onInstalled?.addListener(refresh);
refresh();
