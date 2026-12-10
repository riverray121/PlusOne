// Relays between gated pages and the Mac app on 127.0.0.1, which owns rules
// and timing. Pages cannot reach 127.0.0.1 themselves. Whenever the app is
// unreachable, every gated site reads as unreachable, so pages stay covered.
const api = globalThis.browser ?? globalThis.chrome;
const SERVER = "http://127.0.0.1:47321";

// Sites gated before the Mac app has ever been reached.
const FALLBACK_SITES = [
  { id: "fallback-x", name: "X", domains: ["x.com", "twitter.com"] },
  { id: "fallback-youtube", name: "YouTube", domains: ["youtube.com", "youtu.be"] },
];

// Last known rules, kept in storage so they survive the worker being
// suspended and the app being quit.
let sites = [];
const loaded = api.storage.local.get("sites").then((stored) => {
  if (sites.length === 0) sites = stored.sites?.length ? stored.sites : FALLBACK_SITES;
});

async function call(path, body) {
  const response = await fetch(SERVER + path, {
    method: body ? "POST" : "GET",
    headers: body ? { "Content-Type": "application/json" } : undefined,
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!response.ok) throw new Error(`PlusOne ${path} ${response.status}`);
  const reply = await response.json();
  sites = reply.sites;
  api.storage.local.set({ sites: sites.map(({ id, name, domains }) => ({ id, name, domains })) });
  return reply;
}

function siteFor(host) {
  return sites.find((site) => site.domains.some((d) => host === d || host.endsWith("." + d))) ?? null;
}

// One message type: a page reports whether it is in use and, optionally, an
// action; the reply is its site's current status, or null when the page's
// host is not gated.
async function handle(message) {
  await loaded;
  const host = String(message.host ?? "").toLowerCase();
  let site = siteFor(host);
  if (!site) {
    await call("/state").catch(() => {});
    site = siteFor(host);
    if (!site) return { site: null };
  }
  try {
    let reply;
    if (message.action === "start") reply = await call("/countdown/start", { siteId: site.id });
    else if (message.active) reply = await call("/use", { siteId: site.id });
    else reply = await call("/state");
    const current = reply.sites.find((s) => s.id === site.id) ?? null;
    return { site: current };
  } catch {
    return { site: { ...site, status: { kind: "unreachable" } } };
  }
}

api.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (message?.type !== "plusone") return false;
  handle(message).then(sendResponse, () => sendResponse({ site: null }));
  return true;
});
