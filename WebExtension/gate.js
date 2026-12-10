// The gate between a visitor and a gated site: runs the opening countdown,
// or shows how long a break or spent allowance has left, then continues to
// the page that was requested.
const api = globalThis.browser ?? globalThis.chrome;
const target = new URLSearchParams(location.search).get("to") ?? "";
const title = document.getElementById("title");
const timer = document.getElementById("timer");
const detail = document.getElementById("detail");
const openApp = document.getElementById("open-app");

const clock = (seconds) => {
  const s = Math.max(0, Math.ceil(seconds));
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const r = String(s % 60).padStart(2, "0");
  return h > 0 ? `${h}:${String(m).padStart(2, "0")}:${r}` : `${m}:${r}`;
};

async function ask(action) {
  try {
    return await api.runtime.sendMessage({ type: "gate", action, to: target });
  } catch {
    return { unreachable: true };
  }
}

function show(heading, time, text) {
  title.textContent = heading;
  timer.textContent = time;
  detail.textContent = text;
}

async function tick() {
  const reply = await ask("poll");
  openApp.hidden = !reply.unreachable;
  if (reply.unreachable) {
    show("PlusOne for Mac isn't running.", "", "Open PlusOne to continue. This page continues on its own once it's open.");
    return setTimeout(tick, 3000);
  }
  const site = reply.site;
  if (!site) return location.replace(target);
  const s = site.status;
  if (s.kind === "open") return location.replace(target);
  if (s.kind === "closed") {
    await ask("start");
    return setTimeout(tick, 250);
  }
  if (s.kind === "countingDown") {
    show(`Opening ${site.name}`, clock(s.remaining), "The page opens when the timer ends. Leaving this tab doesn't stop it.");
    if (s.remaining <= 0.25) {
      await ask("finish");
      return setTimeout(tick, 100);
    }
    return setTimeout(tick, Math.min(1000, s.remaining * 1000));
  }
  if (s.kind === "onBreak") {
    show(`${site.name} is on a break`, clock(s.remaining), "You've used it for a while. It opens again when the break ends.");
    return setTimeout(tick, 1000);
  }
  if (s.kind === "allowanceSpent") {
    show(`${site.name} is done for this hour`, clock(s.remaining), "You've used this hour's allowance. It resets at the top of the hour.");
    return setTimeout(tick, 1000);
  }
  show("One moment.", "", "");
  setTimeout(tick, 1000);
}

tick();
