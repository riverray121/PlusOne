// Reports use of gated sites to the extension every few seconds: a page
// counts as used while its tab is visible in a focused window, or while it
// plays media.
(() => {
  const api = globalThis.browser ?? globalThis.chrome;
  const host = location.hostname.toLowerCase();
  if (!location.protocol.startsWith("http")) return;

  const playing = () =>
    [...document.querySelectorAll("video, audio")].some((m) => !m.paused && !m.ended && m.readyState > 2);
  const active = () => (document.visibilityState === "visible" && document.hasFocus()) || playing();

  let timer = null;
  const report = () => {
    api.runtime.sendMessage({ type: "use", host, active: active() }).then((reply) => {
      if (reply && reply.gated === false && timer) {
        clearInterval(timer);
        timer = null;
      }
    }).catch(() => {});
  };

  api.runtime.sendMessage({ type: "domains" }).then((reply) => {
    const domains = reply?.domains ?? [];
    if (!domains.some((d) => host === d || host.endsWith("." + d))) return;
    report();
    timer = setInterval(report, 5000);
  }).catch(() => {});
})();
