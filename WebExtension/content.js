// Gates the page in place: while its site is not open, a full-window cover
// shows the countdown, break or spent allowance and media is paused. The page
// is never navigated away, which keeps the extension clear of tab
// redirection. While the site is open, use is reported every few seconds:
// the tab counts as used while visible in a focused window, or while it
// plays media.
(() => {
  if (!location.protocol.startsWith("http")) return;
  const api = globalThis.browser ?? globalThis.chrome;
  const host = location.hostname.toLowerCase();

  let cover = null;
  let parts = null;
  let timer = null;
  let started = false;

  const media = () => [...document.querySelectorAll("video, audio")];
  const playing = () => media().some((m) => !m.paused && !m.ended && m.readyState > 2);
  const active = () => (document.visibilityState === "visible" && document.hasFocus()) || playing();

  const clock = (seconds) => {
    const s = Math.max(0, Math.ceil(seconds));
    const h = Math.floor(s / 3600);
    const m = Math.floor((s % 3600) / 60);
    const r = String(s % 60).padStart(2, "0");
    return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${r}` : `${m}:${r}`;
  };

  function showCover(heading, time, text, offerApp) {
    if (!cover) {
      cover = document.createElement("plusone-gate");
      const root = cover.attachShadow({ mode: "closed" });
      root.innerHTML = `
        <style>
          :host { all: initial; position: fixed; inset: 0; z-index: 2147483647; display: flex;
            align-items: center; justify-content: center; text-align: center;
            background: #f5f5f7; color: #1d1d1f;
            font-family: -apple-system, BlinkMacSystemFont, "Helvetica Neue", sans-serif; }
          @media (prefers-color-scheme: dark) { :host { background: #000; color: #f5f5f7; } }
          .brand { opacity: 0.6; font-size: 15px; letter-spacing: 0.04em; margin: 0 0 12px; }
          h1 { font-size: 32px; margin: 0 0 16px; }
          .time { font-size: 72px; font-weight: 600; font-variant-numeric: tabular-nums; margin: 0 0 12px; }
          .detail { opacity: 0.7; font-size: 17px; max-width: 480px; margin: 0 auto; }
          a { display: inline-block; margin-top: 24px; padding: 10px 20px; border-radius: 10px;
            background: #0071e3; color: #fff; text-decoration: none; font-size: 17px; }
        </style>
        <div>
          <p class="brand">PlusOne</p>
          <h1></h1>
          <p class="time"></p>
          <p class="detail"></p>
          <a href="plusone://open" hidden>Open PlusOne</a>
        </div>`;
      parts = {
        heading: root.querySelector("h1"),
        time: root.querySelector(".time"),
        detail: root.querySelector(".detail"),
        app: root.querySelector("a"),
      };
      // Swallow input so the page underneath cannot be used.
      for (const type of ["click", "keydown", "wheel", "touchstart"]) {
        cover.addEventListener(type, (event) => {
          if (event.composedPath()[0] !== parts.app) event.stopPropagation();
        }, true);
      }
    }
    if (!cover.isConnected) (document.documentElement ?? document).appendChild(cover);
    parts.heading.textContent = heading;
    parts.time.textContent = time;
    parts.detail.textContent = text;
    parts.app.hidden = !offerApp;
    media().forEach((m) => m.pause());
  }

  function hideCover() {
    cover?.remove();
  }

  function schedule(ms) {
    clearTimeout(timer);
    timer = setTimeout(tick, ms);
  }

  async function ask(action) {
    try {
      return await api.runtime.sendMessage({ type: "plusone", host, active: !cover?.isConnected && active(), action });
    } catch {
      return null;
    }
  }

  async function tick() {
    const reply = await ask();
    if (reply === null) return schedule(3000);
    const site = reply.site;
    if (!site) return hideCover();
    const s = site.status;
    switch (s.kind) {
      case "open":
        started = false;
        hideCover();
        return schedule(5000);
      case "closed":
        showCover(`Opening ${site.name}`, "", "");
        if (!started) {
          started = true;
          await ask("start");
        }
        return schedule(500);
      case "countingDown":
        started = true;
        showCover(`Opening ${site.name}`, clock(s.remaining), "The page opens when the timer ends.");
        return schedule(Math.min(1000, Math.max(100, s.remaining * 1000)));
      case "onBreak":
        started = false;
        showCover(`${site.name} is on a break`, clock(s.remaining), "You've used it for a while. It opens again when the break ends.");
        return schedule(1000);
      case "allowanceSpent":
        started = false;
        showCover(`${site.name} is done for this hour`, clock(s.remaining), "You've used this hour's allowance. It resets at the top of the hour.");
        return schedule(1000);
      default:
        started = false;
        showCover("PlusOne for Mac isn't running.", "", "Open PlusOne to continue. This page continues on its own once it's open.", true);
        return schedule(3000);
    }
  }

  tick();
})();
