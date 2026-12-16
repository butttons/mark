"use strict";

/*
 * Mark v0.2.3 marketing site — interactive demo engine + page interactions.
 * Dependency-free vanilla JS. Every DOM lookup is null-checked.
 */
(() => {
  /* ------------------------------------------------------------------ */
  /* Utilities                                                           */
  /* ------------------------------------------------------------------ */

  const CANCELLED = Symbol("mark-demo-cancelled");
  const TONES = ["tone-active", "tone-paused", "tone-blocked", "tone-verified"];
  const MAX_LOG_LINES = 40;

  const $ = (sel, root = document) => {
    try {
      return root.querySelector(sel);
    } catch (_) {
      return null;
    }
  };
  const $$ = (sel, root = document) => {
    try {
      return Array.from(root.querySelectorAll(sel));
    } catch (_) {
      return [];
    }
  };
  const clamp = (v, min, max) => Math.min(max, Math.max(min, v));
  const pad2 = (n) => String(n).padStart(2, "0");
  const nowMs = () =>
    typeof performance !== "undefined" && typeof performance.now === "function"
      ? performance.now()
      : Date.now();

  let reducedMotion = false;
  try {
    const mq = window.matchMedia("(prefers-reduced-motion: reduce)");
    reducedMotion = !!mq.matches;
    const onMqChange = (e) => {
      reducedMotion = !!e.matches;
    };
    if (typeof mq.addEventListener === "function") mq.addEventListener("change", onMqChange);
    else if (typeof mq.addListener === "function") mq.addListener(onMqChange);
  } catch (_) {}

  /* ------------------------------------------------------------------ */
  /* Runtime state                                                       */
  /* ------------------------------------------------------------------ */

  const state = {
    scenario: "loop",
    runId: 0,
    manualPaused: false,
    outOfView: false,
    halt: null, // { kind: "override" | "aborted", prev: { pill, menubar, cursorTag, cursorBreathing } }
    guardBlocked: false,
    guardWait: null,
    pill: { mode: "orb", tone: null, text: "Mark", sub: "idle", resumeHidden: true },
    menubar: { state: "idle", label: "Idle" },
    cursorTag: "Mark",
    cursorPos: { x: 0, y: 0 },
    highlight: { target: null, label: "", danger: false, typing: false },
  };

  const pointerTrack = {
    lastX: 0,
    lastY: 0,
    hasLast: false,
    anchorX: 0,
    anchorY: 0,
    anchorSet: false,
  };
  let lastEscAt = 0;

  const activeCancels = new Set();
  const freezeListeners = new Set();

  const isFrozen = () => state.halt !== null || state.manualPaused || state.outOfView;

  function onFreezeChange(fn) {
    freezeListeners.add(fn);
    return () => freezeListeners.delete(fn);
  }

  function notifyFreeze() {
    const frozen = isFrozen();
    for (const fn of Array.from(freezeListeners)) {
      try {
        fn(frozen);
      } catch (_) {}
    }
  }

  /* ------------------------------------------------------------------ */
  /* Cancellation-aware async primitives                                 */
  /* ------------------------------------------------------------------ */

  function guard(token) {
    if (token !== state.runId) throw CANCELLED;
  }

  function cancelActiveRun() {
    state.runId += 1;
    const cancels = Array.from(activeCancels);
    activeCancels.clear();
    for (const fn of cancels) {
      try {
        fn();
      } catch (_) {}
    }
  }

  function rawTimeout(ms, token) {
    return new Promise((resolve, reject) => {
      if (token !== state.runId) {
        reject(CANCELLED);
        return;
      }
      let timer = 0;
      let done = false;
      const finish = (err) => {
        if (done) return;
        done = true;
        clearTimeout(timer);
        activeCancels.delete(cancel);
        if (err) reject(err);
        else resolve();
      };
      const cancel = () => finish(CANCELLED);
      activeCancels.add(cancel);
      timer = setTimeout(() => finish(null), Math.max(0, ms));
    });
  }

  function waitActive(token) {
    return new Promise((resolve, reject) => {
      if (token !== state.runId) {
        reject(CANCELLED);
        return;
      }
      if (!isFrozen()) {
        resolve();
        return;
      }
      let done = false;
      let off = null;
      const cleanup = () => {
        if (off) {
          off();
          off = null;
        }
        activeCancels.delete(cancel);
      };
      const finish = (err) => {
        if (done) return;
        done = true;
        cleanup();
        if (err) reject(err);
        else resolve();
      };
      const cancel = () => finish(CANCELLED);
      activeCancels.add(cancel);
      off = onFreezeChange(() => {
        if (done) return;
        if (token !== state.runId) finish(CANCELLED);
        else if (!isFrozen()) finish(null);
      });
      if (token !== state.runId) finish(CANCELLED);
      else if (!isFrozen()) finish(null);
    });
  }

  async function delay(ms, token) {
    let left = Math.max(0, ms);
    while (left > 0) {
      guard(token);
      if (isFrozen()) {
        await waitActive(token);
        guard(token);
        continue;
      }
      const slice = Math.min(left, 40);
      const t0 = nowMs();
      await rawTimeout(slice, token);
      left -= nowMs() - t0;
    }
    guard(token);
    if (isFrozen()) {
      await waitActive(token);
      guard(token);
    }
  }

  /* ------------------------------------------------------------------ */
  /* Cached DOM elements                                                 */
  /* ------------------------------------------------------------------ */

  const els = {};

  function cacheElements() {
    els.stage = $("#demo-stage");
    els.desktop = $("#demo-desktop");
    els.scenarioTabs = $$("[data-demo-tabs] [data-scenario]");
    els.appViews = $$("[data-app-view]");
    els.playButtons = $$('[data-demo-action="toggle-play"]');
    els.replayButtons = $$('[data-demo-action="replay"]');
    els.nudgeButtons = $$('[data-demo-action="simulate-nudge"]');
    els.escButtons = $$('[data-demo-action="simulate-esc"]');
    els.guardConfirmButtons = $$('[data-demo-action="confirm-guard"]');
    els.guardCancelButtons = $$('[data-demo-action="cancel-guard"]');
    els.menubarApp = $("#demo-menubar-app");
    els.menubarMark = $("#demo-menubar-mark");
    els.menubarState = $("#demo-menubar-state");
    els.terminalLog = $("#demo-terminal-log");
    els.terminalStatus = $("#demo-terminal-status");
    els.highlight = $("#skydive-highlight");
    els.highlightTag = $("#skydive-highlight-tag");
    els.ripples = $("#skydive-ripples");
    els.cursor = $("#skydive-cursor");
    els.cursorTag = $("#skydive-cursor-tag");
    els.pill = $("#skydive-pill");
    els.pillText = $("#skydive-pill-text");
    els.pillSub = $("#skydive-pill-sub");
    els.pillResume = $("#skydive-pill-resume");
    els.calcDisplay = $("#calc-display");
    els.guardAlert = $("#guard-alert");
    els.noteEditor = $("#note-editor");
    els.overrideHint = $("#override-hint");
    els.toast = document.querySelector("#demo-toast, [data-demo-toast]");
    els.cursorTagIsChild = !!(els.cursor && els.cursorTag && els.cursor.contains(els.cursorTag));
  }

  /* ------------------------------------------------------------------ */
  /* Terminal log                                                        */
  /* ------------------------------------------------------------------ */

  function termTimestamp() {
    const d = new Date();
    return pad2(d.getHours()) + ":" + pad2(d.getMinutes()) + ":" + pad2(d.getSeconds());
  }

  function autoScrollTerminal(log) {
    if (!log) return;
    try {
      if (typeof log.scrollTo === "function") {
        log.scrollTo({ top: log.scrollHeight, behavior: reducedMotion ? "auto" : "smooth" });
      } else {
        log.scrollTop = log.scrollHeight;
      }
    } catch (_) {
      log.scrollTop = log.scrollHeight;
    }
  }

  function appendTermLine(text, variant) {
    const log = els.terminalLog;
    if (!log) return;
    const bodyText = String(text == null ? "" : text);
    const row = document.createElement("div");
    const variantClass =
      variant === "term-cmd"
        ? "term-cmd log-call"
        : variant === "term-ax"
          ? "term-ax log-tree"
          : variant === "term-ok"
            ? "term-ok log-ok"
            : variant === "term-warn"
              ? "term-warn log-warn"
              : variant === "term-err"
                ? "term-err log-err"
                : "log-dim";
    row.className = "term-line log-line" + (variantClass ? " " + variantClass : "");

    const time = document.createElement("span");
    time.className = "term-time log-dim";
    time.textContent = termTimestamp();
    row.appendChild(time);
    row.appendChild(document.createTextNode(" "));

    if (variant === "term-cmd") {
      const prompt = document.createElement("span");
      prompt.className = "log-prompt";
      prompt.textContent = "$";
      row.appendChild(prompt);
    }

    const body = document.createElement("span");
    body.className = "term-text";
    if (variant === "term-ax") {
      const match = /^(\[[^\]]+\])([\s\S]*)$/.exec(bodyText);
      if (match) {
        const ax = document.createElement("span");
        ax.className = "log-ax";
        ax.textContent = match[1];
        body.appendChild(ax);
        const rest = match[2] || "";
        body.appendChild(document.createTextNode(rest.startsWith(" ") ? rest : " " + rest));
      } else {
        body.textContent = bodyText;
      }
    } else {
      body.textContent = variant === "term-cmd" ? " " + bodyText : bodyText;
    }
    row.appendChild(body);
    log.appendChild(row);
    while (log.children.length > MAX_LOG_LINES) {
      log.removeChild(log.firstElementChild);
    }
    autoScrollTerminal(log);
  }

  const logCmd = (cmd) => {
    const s = String(cmd == null ? "" : cmd).replace(/^\$\s*/, "");
    appendTermLine(s, "term-cmd");
  };
  const logAx = (text) => appendTermLine(text, "term-ax");
  const logOk = (text) => appendTermLine(text, "term-ok");
  const logWarn = (text) => appendTermLine(text, "term-warn");
  const logErr = (text) => appendTermLine(text, "term-err");
  const logInfo = (text) => appendTermLine(text);

  function setTerminalStatus(text) {
    if (els.terminalStatus) els.terminalStatus.textContent = String(text == null ? "" : text);
  }

  /* ------------------------------------------------------------------ */
  /* Pill, menu bar, cursor tag                                          */
  /* ------------------------------------------------------------------ */

  function applyPill() {
    const pill = state.pill;
    if (els.pill) {
      els.pill.classList.toggle("state-orb", pill.mode === "orb");
      els.pill.classList.toggle("state-capsule", pill.mode !== "orb");
      for (const tone of TONES) els.pill.classList.toggle(tone, pill.tone === tone);
    }
    if (els.pillText) els.pillText.textContent = pill.text || "";
    if (els.pillSub) els.pillSub.textContent = pill.sub || "";
    if (els.pillResume) els.pillResume.hidden = !!pill.resumeHidden;
  }

  function setPill(next) {
    const cur = state.pill;
    const opts = next || {};
    state.pill = {
      mode: opts.mode !== undefined ? opts.mode : cur.mode,
      tone: opts.tone !== undefined ? opts.tone : cur.tone,
      text: opts.text !== undefined ? opts.text : cur.text,
      sub: opts.sub !== undefined ? opts.sub : cur.sub,
      resumeHidden: opts.resume !== undefined ? !opts.resume : cur.resumeHidden,
    };
    applyPill();
  }

  function applyMenubar() {
    if (els.menubarMark) els.menubarMark.dataset.state = state.menubar.state;
    if (els.menubarState) els.menubarState.textContent = state.menubar.label;
  }

  function setMenubar(markState, label) {
    state.menubar = { state: markState, label };
    applyMenubar();
  }

  function setMenubarApp(name) {
    if (els.menubarApp) els.menubarApp.textContent = name;
  }

  function setCursorTag(tag) {
    state.cursorTag = tag;
    if (els.cursorTag) els.cursorTag.textContent = tag;
  }

  /* ------------------------------------------------------------------ */
  /* Stage geometry, highlight, ripples, toast                           */
  /* ------------------------------------------------------------------ */

  function setCursorPos(x, y) {
    state.cursorPos.x = x;
    state.cursorPos.y = y;
    if (els.cursor) {
      const tx = Math.round(x * 100) / 100;
      const ty = Math.round(y * 100) / 100;
      els.cursor.style.transform = "translate3d(" + tx + "px, " + ty + "px, 0)";
    }
    if (els.cursorTag && !els.cursorTagIsChild) {
      els.cursorTag.style.left = x + 18 + "px";
      els.cursorTag.style.top = y + 20 + "px";
    }
  }

  function getPillCenter() {
    const stage = els.stage;
    if (!stage) return { x: 0, y: 0 };
    const sr = stage.getBoundingClientRect();
    if (els.pill) {
      const pr = els.pill.getBoundingClientRect();
      if (pr.width > 0 || pr.height > 0) {
        return {
          x: pr.left - sr.left + pr.width / 2,
          y: pr.top - sr.top + pr.height / 2,
        };
      }
    }
    return { x: sr.width / 2, y: Math.max(24, sr.height - 40) };
  }

  function rectInStage(el) {
    const stage = els.stage;
    if (!stage || !el) return null;
    const sr = stage.getBoundingClientRect();
    const r = el.getBoundingClientRect();
    return {
      left: r.left - sr.left,
      top: r.top - sr.top,
      width: r.width,
      height: r.height,
      right: r.left - sr.left + r.width,
      bottom: r.top - sr.top + r.height,
    };
  }

  function centerInStage(el) {
    const r = rectInStage(el);
    if (!r) return null;
    return { x: r.left + r.width / 2, y: r.top + r.height / 2, rect: r };
  }

  function getTarget(key) {
    if (!key) return null;
    const root = els.stage || document;
    return $('[data-target="' + String(key) + '"]', root);
  }

  function positionHighlight() {
    const hl = els.highlight;
    const target = state.highlight.target;
    const stage = els.stage;
    if (!hl || !stage || !target) return;
    const sr = stage.getBoundingClientRect();
    const r = target.getBoundingClientRect();
    const left = r.left - sr.left - 3;
    const top = r.top - sr.top - 3;
    const width = Math.max(0, r.width + 6);
    const height = Math.max(0, r.height + 6);
    hl.style.left = left + "px";
    hl.style.top = top + "px";
    hl.style.width = width + "px";
    hl.style.height = height + "px";
    if (els.highlightTag) {
      els.highlightTag.textContent = state.highlight.label || "";
      if (!hl.contains(els.highlightTag)) {
        els.highlightTag.style.position = "absolute";
        els.highlightTag.style.left = left + "px";
        els.highlightTag.style.top = Math.max(0, top - 26) + "px";
      }
    }
  }

  function showHighlight(target, label, opts) {
    const o = opts || {};
    state.highlight.target = target || null;
    state.highlight.label = label || "";
    state.highlight.danger = !!o.danger;
    state.highlight.typing = !!o.typing;
    const hl = els.highlight;
    if (!hl || !target) return;
    hl.classList.add("is-visible");
    hl.classList.toggle("is-danger", !!o.danger);
    hl.classList.toggle("is-typing", !!o.typing);
    positionHighlight();
  }

  function hideHighlight() {
    const hl = els.highlight;
    if (hl) hl.classList.remove("is-visible", "is-danger", "is-typing");
    if (els.highlightTag) els.highlightTag.textContent = "";
    state.highlight.target = null;
    state.highlight.label = "";
    state.highlight.danger = false;
    state.highlight.typing = false;
  }

  function clearRipples() {
    if (els.stage) {
      $$(".skydive-ripple", els.stage).forEach((el) => el.remove());
    }
    if (els.ripples) {
      $$(".skydive-ripple", els.ripples).forEach((el) => el.remove());
    }
  }

  function spawnRipple(x, y, danger) {
    if (!els.stage) return;
    const layer = els.ripples || els.stage;
    const span = document.createElement("span");
    span.className = "skydive-ripple" + (danger ? " is-danger" : "");
    span.style.left = x + "px";
    span.style.top = y + "px";
    layer.appendChild(span);
    setTimeout(() => {
      if (span.parentNode) span.parentNode.removeChild(span);
    }, 700);
  }

  let toastTimer = 0;
  let toastAppCreated = false;

  function getToast() {
    if (els.toast && els.toast.isConnected) return els.toast;
    els.toast = document.querySelector("#demo-toast, [data-demo-toast]");
    if (els.toast) return els.toast;
    if (!els.stage) return null;
    const el = document.createElement("div");
    el.className = "demo-toast";
    el.setAttribute("role", "status");
    el.setAttribute("aria-live", "polite");
    el.dataset.demoToast = "";
    el.style.cssText =
      "position:absolute;left:50%;bottom:78px;z-index:9999;padding:10px 16px;border-radius:999px;" +
      "background:#c5f137;color:#0b0d08;font:600 13px/1.25 ui-sans-serif,-apple-system,system-ui,sans-serif;" +
      "box-shadow:0 14px 34px rgba(0,0,0,.35);opacity:0;pointer-events:none;transform:translate(-50%,8px);" +
      "transition:opacity .22s ease,transform .22s ease;max-width:min(82%,520px);text-align:center;";
    els.stage.appendChild(el);
    els.toast = el;
    toastAppCreated = true;
    return el;
  }

  function hideToast() {
    if (toastTimer) {
      clearTimeout(toastTimer);
      toastTimer = 0;
    }
    const toast = els.toast;
    if (!toast) return;
    toast.classList.remove("is-visible");
    if (toastAppCreated) {
      toast.style.opacity = "0";
      toast.style.transform = "translate(-50%, 8px)";
    }
  }

  function showToast(message) {
    const toast = getToast();
    if (!toast) return;
    toast.textContent = message;
    toast.hidden = false;
    if (toastAppCreated) {
      void toast.offsetWidth;
      toast.style.opacity = "1";
      toast.style.transform = "translate(-50%, 0)";
    }
    toast.classList.add("is-visible");
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => {
      toastTimer = 0;
      hideToast();
    }, 2400);
  }

  /* ------------------------------------------------------------------ */
  /* Cursor physics                                                      */
  /* ------------------------------------------------------------------ */

  function glideTo(tx, ty, token, opts) {
    const o = opts || {};
    return new Promise((resolve, reject) => {
      if (token !== state.runId) {
        reject(CANCELLED);
        return;
      }
      const startX = state.cursorPos.x;
      const startY = state.cursorPos.y;
      const dx = tx - startX;
      const dy = ty - startY;
      const distance = Math.hypot(dx, dy);

      const duration =
        o.duration != null ? o.duration : clamp(240 + distance * 0.55, 260, 620);

      if (!els.cursor) {
        if (reducedMotion || duration <= 0) {
          setCursorPos(tx, ty);
          resolve();
          return;
        }
        delay(duration, token).then(
          () => {
            setCursorPos(tx, ty);
            resolve();
          },
          (err) => reject(err)
        );
        return;
      }

      if (reducedMotion || distance < 0.5 || duration <= 0) {
        setCursorPos(tx, ty);
        resolve();
        return;
      }

      // Gentle perpendicular arc along a cubic ease-out glide.
      const nx = distance > 0 ? dy / distance : 0;
      const ny = distance > 0 ? -dx / distance : 0;
      const arcDir = Math.abs(dx) >= Math.abs(dy) ? (dx >= 0 ? 1 : -1) : 1;
      const arcHeight = clamp(distance * 0.16, 10, 62) * arcDir;

      let elapsed = 0;
      let last = 0;
      let rafId = 0;
      let done = false;
      let offFreeze = null;

      const cleanup = () => {
        if (rafId) {
          cancelAnimationFrame(rafId);
          rafId = 0;
        }
        activeCancels.delete(cancel);
        if (offFreeze) {
          offFreeze();
          offFreeze = null;
        }
      };
      const finish = (err) => {
        if (done) return;
        done = true;
        cleanup();
        if (err) reject(err);
        else resolve();
      };
      const cancel = () => finish(CANCELLED);
      activeCancels.add(cancel);

      const schedule = () => {
        if (done || rafId) return;
        last = nowMs();
        rafId = requestAnimationFrame(step);
      };

      const step = (frameTime) => {
        rafId = 0;
        if (done) return;
        if (token !== state.runId) {
          finish(CANCELLED);
          return;
        }
        if (isFrozen()) return; // stay put; freeze listener restarts us
        const tNow = typeof frameTime === "number" ? frameTime : nowMs();
        const dt = clamp(tNow - last, 0, 64);
        last = tNow;
        elapsed += dt;
        const t = clamp(elapsed / duration, 0, 1);
        const u = 1 - Math.pow(1 - t, 3); // cubic ease-out
        const arc = Math.sin(Math.PI * u) * arcHeight;
        const x = startX + dx * u + nx * arc;
        const y = startY + dy * u + ny * arc;
        setCursorPos(x, y);
        if (t >= 1) {
          setCursorPos(tx, ty);
          finish(null);
          return;
        }
        rafId = requestAnimationFrame(step);
      };

      offFreeze = onFreezeChange((frozen) => {
        if (done) return;
        if (frozen) {
          if (rafId) {
            cancelAnimationFrame(rafId);
            rafId = 0;
          }
        } else if (!rafId) {
          schedule();
        }
      });

      if (!isFrozen()) schedule();
    });
  }

  async function clickAtCursor(target, token, opts) {
    const o = opts || {};
    const pt = target
      ? centerInStage(target)
      : { x: state.cursorPos.x, y: state.cursorPos.y };
    if (!pt) return;
    if (els.cursor) {
      els.cursor.classList.remove("is-breathing");
      els.cursor.classList.add("is-pressing");
    }
    spawnRipple(pt.x, pt.y, !!o.danger);
    if (target) {
      target.classList.add("is-clicked", "is-pressed");
      setTimeout(() => {
        if (target && target.classList) target.classList.remove("is-clicked");
      }, 260);
    }
    if (typeof o.onPress === "function") o.onPress();
    try {
      await delay(140, token);
    } finally {
      if (token === state.runId) {
        if (els.cursor) els.cursor.classList.remove("is-pressing");
        if (target) target.classList.remove("is-pressed");
      }
    }
  }

  function emergeCursorFromPill() {
    const c = getPillCenter();
    setCursorPos(c.x, c.y);
    if (els.cursor) {
      els.cursor.classList.remove("is-docked", "is-breathing", "is-pressing", "is-paused", "is-blocked");
      els.cursor.classList.add("is-visible");
    }
  }

  async function dockCursorToPill(token) {
    hideHighlight();
    const center = getPillCenter();
    const cur = els.cursor;
    if (cur) {
      cur.classList.remove("is-breathing", "is-pressing", "is-paused", "is-blocked");
      if (cur.classList.contains("is-docked")) {
        setCursorPos(center.x, center.y);
      } else {
        cur.classList.add("is-visible");
        await glideTo(center.x, center.y, token);
        setCursorPos(center.x, center.y);
      }
      cur.classList.remove("is-visible");
      cur.classList.add("is-docked");
    }
    setCursorTag("Mark");
    setPill({ mode: "orb", tone: null, text: "Mark", sub: "idle", resume: false });
    // Keep the docked cursor aligned while the capsule shrinks back to the orb.
    if (typeof requestAnimationFrame === "function") {
      requestAnimationFrame(() => {
        if (els.cursor && els.cursor.classList.contains("is-docked")) {
          const pc = getPillCenter();
          setCursorPos(pc.x, pc.y);
        }
      });
    }
  }

  /* ------------------------------------------------------------------ */
  /* Halting, override pause, double-Esc abort, resume                   */
  /* ------------------------------------------------------------------ */

  function snapshotHaltPrev() {
    return {
      pill: { ...state.pill },
      menubar: { ...state.menubar },
      cursorTag: state.cursorTag,
      cursorBreathing: !!(els.cursor && els.cursor.classList.contains("is-breathing")),
    };
  }

  function applyHaltingUI(kind) {
    const isAbort = kind === "aborted";
    setPill({
      mode: "capsule",
      tone: isAbort ? "tone-blocked" : "tone-paused",
      text: isAbort ? "Stopped — Esc × 2" : "Paused — mouse moved",
      sub: isAbort ? "aborted_by_user · double-Esc" : "Human override · CGEventTap",
      resume: true,
    });
    setMenubar(isAbort ? "aborted" : "paused", isAbort ? "Stopped" : "Paused");
    if (els.cursor) {
      els.cursor.classList.remove("is-breathing");
      els.cursor.classList.add("is-paused");
    }
    setCursorTag(isAbort ? "Stopped" : "Paused");
    if (state.scenario === "override") setOverrideHint(isAbort ? "aborted" : "paused");
  }

  function triggerOverridePause(source) {
    if (!els.stage) return;
    if (source === "mouse" && state.scenario !== "override") return;
    if (state.halt) return; // already paused or aborted
    state.halt = { kind: "override", prev: snapshotHaltPrev() };
    applyHaltingUI("override");
    logWarn("⚡ paused_by_user — physical mouse movement detected");
    logErr("isError: true — STOP NOW, check in with user");
    setTerminalStatus("paused_by_user · control paused · awaiting resume");
    pointerTrack.anchorSet = false;
    notifyFreeze();
  }

  function triggerAbort() {
    if (!els.stage) return;
    if (state.halt && state.halt.kind === "aborted") return;
    const prev = state.halt ? state.halt.prev : snapshotHaltPrev();
    state.halt = { kind: "aborted", prev };
    applyHaltingUI("aborted");
    logErr("⛔ aborted_by_user — double-Esc hard stop");
    logErr("isError: true — STOP NOW, check in with user");
    setTerminalStatus("aborted_by_user · hard stop · awaiting resume");
    pointerTrack.anchorSet = false;
    notifyFreeze();
  }

  function resumeFromHalt() {
    if (!state.halt) return;
    const prev = state.halt.prev || {};
    state.halt = null;

    logOk("mark_resume → control re-enabled");
    setTerminalStatus("mark_resume · control re-enabled");

    if (els.cursor) {
      els.cursor.classList.remove("is-paused", "is-pressing");
      els.cursor.classList.toggle("is-blocked", !!state.guardBlocked);
      if (state.guardBlocked) els.cursor.classList.remove("is-breathing");
    }

    if (state.guardBlocked) {
      setPill({
        mode: "capsule",
        tone: "tone-blocked",
        text: "Blocked: destructive action",
        sub: "guard p=0.96 > 0.75",
        resume: false,
      });
      setMenubar("blocked", "Blocked");
      setCursorTag("Blocked");
    } else {
      const p = prev.pill || {
        mode: "capsule",
        tone: "tone-active",
        text: "Resuming",
        sub: "mark_resume",
        resume: false,
      };
      setPill({
        mode: p.mode,
        tone: p.tone,
        text: p.text,
        sub: p.sub,
        resume: false,
      });
      const mb = prev.menubar || { state: "acting", label: "Acting" };
      setMenubar(mb.state, mb.label);
      let tag = prev.cursorTag || "Mark";
      if (tag === "Paused" || tag === "Stopped") tag = "Mark";
      setCursorTag(tag);
      if (els.cursor && prev.cursorBreathing && !els.cursor.classList.contains("is-docked")) {
        els.cursor.classList.add("is-breathing");
      }
    }

    pointerTrack.anchorX = pointerTrack.lastX;
    pointerTrack.anchorY = pointerTrack.lastY;
    pointerTrack.anchorSet = !!pointerTrack.hasLast;

    if (state.scenario === "override") setOverrideHint("active");
    if (state.manualPaused) setManualPaused(false);
    notifyFreeze();
  }

  function isStageVisibleOnScreen() {
    const stage = els.stage;
    if (!stage) return false;
    const r = stage.getBoundingClientRect();
    if (r.width === 0 && r.height === 0) return false;
    const vw = window.innerWidth || (document.documentElement && document.documentElement.clientWidth) || 0;
    const vh = window.innerHeight || (document.documentElement && document.documentElement.clientHeight) || 0;
    return r.bottom > 0 && r.right > 0 && r.top < vh && r.left < vw;
  }

  function handlePointerMove(e) {
    if (e.pointerType && e.pointerType === "touch") return;
    const x = e.clientX;
    const y = e.clientY;
    if (typeof x !== "number" || typeof y !== "number") return;
    pointerTrack.lastX = x;
    pointerTrack.lastY = y;
    pointerTrack.hasLast = true;

    if (state.scenario !== "override" || state.halt) {
      pointerTrack.anchorSet = false;
      return;
    }
    if (!pointerTrack.anchorSet) {
      pointerTrack.anchorX = x;
      pointerTrack.anchorY = y;
      pointerTrack.anchorSet = true;
      return;
    }
    if (Math.hypot(x - pointerTrack.anchorX, y - pointerTrack.anchorY) > 14) {
      pointerTrack.anchorSet = false;
      triggerOverridePause("mouse");
    }
  }

  function handleKeydown(e) {
    if (!e || (e.key !== "Escape" && e.key !== "Esc") || e.repeat) return;
    if (e.metaKey || e.ctrlKey || e.altKey) return;
    if (!els.stage || !isStageVisibleOnScreen()) {
      lastEscAt = 0;
      return;
    }
    const now = nowMs();
    if (lastEscAt && now - lastEscAt <= 450) {
      lastEscAt = 0;
      triggerAbort();
    } else {
      lastEscAt = now;
    }
  }

  /* ------------------------------------------------------------------ */
  /* Playback controls                                                   */
  /* ------------------------------------------------------------------ */

  function findLabelSlot(el) {
    if (!el) return null;
    const explicit = el.querySelector(
      "[data-label], [data-demo-label], [data-copy-label], .btn-label, .demo-btn-label, .copy-label, .tool-btn-label, .copy-btn-label"
    );
    if (explicit) return { kind: "el", node: explicit };
    for (const node of Array.from(el.childNodes)) {
      if (node.nodeType === 3 && node.nodeValue && node.nodeValue.trim()) {
        return { kind: "text", node };
      }
    }
    const span = Array.from(el.querySelectorAll("span")).find(
      (s) => s.textContent && s.textContent.trim()
    );
    if (span) return { kind: "el", node: span };
    if (el.children.length === 0) return { kind: "el", node: el };
    return { kind: "aria" };
  }

  function writeLabelSlot(el, slot, text) {
    if (!slot) return;
    if (slot.kind === "el") slot.node.textContent = text;
    else if (slot.kind === "text") slot.node.nodeValue = text;
    else if (slot.kind === "aria") el.setAttribute("aria-label", text);
  }

  function syncPlayButtons() {
    const paused = state.manualPaused;
    for (const btn of els.playButtons) {
      btn.setAttribute("aria-pressed", paused ? "true" : "false");
      btn.dataset.paused = paused ? "true" : "false";
      const text = paused
        ? btn.dataset.labelPlay || "Play"
        : btn.dataset.labelPause || "Pause";
      const labelSpan = btn.querySelector(".tool-btn-label");
      if (labelSpan) labelSpan.textContent = text;
      else writeLabelSlot(btn, findLabelSlot(btn), text);
      btn.setAttribute("aria-label", paused ? "Resume demo playback" : "Pause demo playback");
    }
  }

  function setManualPaused(paused) {
    const next = !!paused;
    if (state.manualPaused === next) return;
    state.manualPaused = next;
    syncPlayButtons();
    notifyFreeze();
  }

  function updateScenarioTabs(name) {
    for (const tab of els.scenarioTabs) {
      const active = tab.dataset.scenario === name;
      tab.classList.toggle("is-active", active);
      tab.setAttribute("aria-selected", active ? "true" : "false");
      if (tab.getAttribute("role") === "tab") tab.tabIndex = active ? 0 : -1;
    }
    for (const view of els.appViews) {
      const active = view.dataset.appView === name;
      view.classList.toggle("is-active", active);
      view.setAttribute("aria-hidden", active ? "false" : "true");
    }
  }

  /* ------------------------------------------------------------------ */
  /* Scenario plumbing                                                   */
  /* ------------------------------------------------------------------ */

  function editorEl() {
    return els.noteEditor || getTarget("note-editor");
  }

  function setEditorText(text) {
    const el = editorEl();
    if (!el) return;
    if (el.tagName === "TEXTAREA" || el.tagName === "INPUT") el.value = text;
    else el.textContent = text;
  }

  function clearEditor() {
    const el = editorEl();
    if (!el) return;
    if (el.tagName === "TEXTAREA" || el.tagName === "INPUT") el.value = "";
    else el.textContent = "";
    if (el.classList) el.classList.remove("is-typing");
    if (el.dataset) delete el.dataset.typing;
  }

  function setCheckState(el, checked) {
    if (!el) return;
    el.classList.toggle("is-checked", !!checked);
    el.setAttribute("aria-checked", checked ? "true" : "false");
    el.setAttribute("aria-pressed", checked ? "true" : "false");
    el.setAttribute("data-checked", checked ? "true" : "false");
    if (el.tagName === "INPUT" && el.type === "checkbox") el.checked = !!checked;
    const input = typeof el.querySelector === "function" ? el.querySelector('input[type="checkbox"]') : null;
    if (input) input.checked = !!checked;
  }

  function setGuardAlertVisible(visible) {
    const el = els.guardAlert;
    if (!el) return;
    el.classList.toggle("is-visible", !!visible);
    el.setAttribute("aria-hidden", visible ? "false" : "true");
  }

  function setOverrideHint(mode) {
    const el = els.overrideHint;
    if (!el) return;
    el.classList.remove("is-active", "is-paused", "is-aborted", "is-resumed");
    if (mode) {
      el.classList.add("is-" + mode);
      if (mode === "active" || mode === "paused" || mode === "aborted") el.dataset.state = mode;
      else delete el.dataset.state;
    } else {
      delete el.dataset.state;
    }
  }

  function resetCycle(name) {
    hideHighlight();
    clearRipples();
    hideToast();
    setGuardAlertVisible(false);
    setOverrideHint(name === "override" ? "active" : "");
    state.guardBlocked = false;

    if (els.stage) {
      $$("[data-target].is-pressed, [data-target].is-blocked, .is-clicked, [data-target].is-pressing", els.stage).forEach((el) =>
        el.classList.remove("is-clicked", "is-pressed", "is-blocked", "is-pressing")
      );
    }
    if (els.cursor) {
      els.cursor.classList.remove("is-visible", "is-breathing", "is-pressing", "is-paused", "is-blocked");
      els.cursor.classList.add("is-docked");
    }
    setCursorTag("Mark");
    setPill({ mode: "orb", tone: null, text: "Mark", sub: "idle", resume: false });
    setMenubar("idle", "Idle");
    const c = getPillCenter();
    setCursorPos(c.x, c.y);

    if (name === "loop") {
      setMenubarApp("Calculator");
      if (els.calcDisplay) els.calcDisplay.textContent = "0";
      setTerminalStatus("idle · loop ready");
    } else if (name === "guard") {
      setMenubarApp("GitHub — Settings");
      const issues = getTarget("repo-issues");
      if (issues) {
        issues.classList.add("is-on");
        issues.setAttribute("aria-pressed", "true");
      }
      setTerminalStatus("idle · guard ready");
    } else {
      setMenubarApp("Notes");
      clearEditor();
      for (const key of ["note-1", "note-2", "note-3"]) setCheckState(getTarget(key), false);
      setTerminalStatus("idle · override ready");
    }
  }

  /* ------------------------------------------------------------------ */
  /* Scenario: observe → act → verify (Calculator)                       */
  /* ------------------------------------------------------------------ */

  async function runLoopCycle(token) {
    resetCycle("loop");
    emergeCursorFromPill();
    setPill({
      mode: "capsule",
      tone: "tone-active",
      text: "Looking at Calculator",
      sub: "mark_see",
      resume: false,
    });
    setMenubar("acting", "Acting");
    logCmd("mark_see --app Calculator");
    setTerminalStatus("mark_see · observing Calculator");
    await delay(180, token);

    const axLines = [
      '[e1] Button "AC"',
      '[e9] Button "9"',
      '[e12] Button "×"',
      '[e8] Button "8"',
      '[e16] Button "="',
    ];
    for (const line of axLines) {
      logAx(line);
      await delay(70, token);
    }
    setTerminalStatus("mark_see · 16 elements · Calculator");
    await delay(430, token);

    const steps = [
      {
        key: "calc-ac",
        tag: 'e1 · Button "AC"',
        pill: 'Clicking "AC"',
        sub: "mark_click e1",
        cmd: 'mark_click e1 --label "AC"',
        display: "0",
        ok: "✓ clicked e1 · display = 0",
      },
      {
        key: "calc-9",
        tag: 'e9 · Button "9"',
        pill: 'Clicking "9"',
        sub: "mark_click e9",
        cmd: 'mark_click e9 --label "9"',
        display: "9",
        ok: "✓ clicked e9 · display = 9",
      },
      {
        key: "calc-mul",
        tag: 'e12 · Button "×"',
        pill: 'Clicking "×"',
        sub: "mark_click e12",
        cmd: 'mark_click e12 --label "×"',
        display: "9 ×",
        ok: "✓ clicked e12 · display = 9 ×",
      },
      {
        key: "calc-8",
        tag: 'e8 · Button "8"',
        pill: 'Clicking "8"',
        sub: "mark_click e8",
        cmd: 'mark_click e8 --label "8"',
        display: "8",
        ok: "✓ clicked e8 · display = 8",
      },
      {
        key: "calc-eq",
        tag: 'e16 · Button "="',
        pill: 'Clicking "="',
        sub: "mark_click e16",
        cmd: 'mark_click e16 --label "="',
        display: "72",
        ok: "✓ clicked e16 · display = 72",
      },
    ];

    for (const step of steps) {
      guard(token);
      const target = getTarget(step.key);
      setPill({
        mode: "capsule",
        tone: "tone-active",
        text: step.pill,
        sub: step.sub,
        resume: false,
      });
      if (target) {
        const pt = centerInStage(target);
        if (pt) {
          if (els.cursor) els.cursor.classList.remove("is-breathing");
          await glideTo(pt.x, pt.y, token);
        }
        showHighlight(target, step.tag);
      }
      await delay(130, token);
      logCmd(step.cmd);
      setTerminalStatus(step.sub + " · clicking " + step.key.replace("calc-", ""));
      await clickAtCursor(target, token, {
        onPress: () => {
          if (els.calcDisplay) els.calcDisplay.textContent = step.display;
        },
      });
      logOk(step.ok);
      hideHighlight();
      if (els.cursor) els.cursor.classList.add("is-breathing");
      await delay(250, token);
    }

    setPill({
      mode: "capsule",
      tone: "tone-active",
      text: "Verifying display",
      sub: "mark_verify",
      resume: false,
    });
    logCmd('mark_verify "display shows 72"');
    setTerminalStatus('mark_verify · "display shows 72"');
    await delay(340, token);
    logOk("✓ achieved=true  p=0.97");
    setPill({
      mode: "capsule",
      tone: "tone-verified",
      text: "Verified: 72",
      sub: "Noul p=0.97",
      resume: false,
    });
    setMenubar("verified", "Verified");
    setTerminalStatus("mark_verify · achieved=true · Noul p=0.97");
    await delay(680, token);

    hideHighlight();
    await dockCursorToPill(token);
    setMenubar("idle", "Idle");
    setTerminalStatus("idle · loop complete");
    await delay(2800, token);
  }

  /* ------------------------------------------------------------------ */
  /* Scenario: System-1 destructive guardrail (Repo Settings)            */
  /* ------------------------------------------------------------------ */

  function waitGuardChoice(token, timeoutMs) {
    return new Promise((resolve, reject) => {
      if (token !== state.runId) {
        reject(CANCELLED);
        return;
      }
      let settled = false;
      let stopped = false;
      let entry = null;

      const finish = (value, err) => {
        if (settled) return;
        settled = true;
        stopped = true;
        if (entry && state.guardWait === entry) state.guardWait = null;
        activeCancels.delete(cancelEntry);
        if (err) reject(err);
        else resolve(value);
      };
      const cancelEntry = () => finish(null, CANCELLED);
      activeCancels.add(cancelEntry);

      entry = (value) => finish(value, null);
      state.guardWait = entry;

      (async () => {
        let left = timeoutMs;
        try {
          while (left > 0 && !stopped) {
            const slice = Math.min(left, 60);
            await delay(slice, token);
            if (stopped) return;
            left -= slice;
          }
          if (!stopped) finish("timeout", null);
        } catch (err) {
          finish(null, err === CANCELLED ? CANCELLED : err);
        }
      })();
    });
  }

  function resolveGuardChoice(value) {
    if (state.scenario !== "guard") return;
    if (!state.guardBlocked || !state.guardWait) return;
    if (state.halt) return; // control is paused/stopped; resume first
    const resolve = state.guardWait;
    resolve(value);
  }

  async function runGuardCycle(token) {
    resetCycle("guard");
    emergeCursorFromPill();
    setPill({
      mode: "capsule",
      tone: "tone-active",
      text: "Observing Settings",
      sub: "mark_see",
      resume: false,
    });
    setMenubar("acting", "Acting");
    logCmd('mark_see --app "GitHub — Settings"');
    setTerminalStatus("mark_see · observing GitHub — Settings");
    await delay(180, token);
    logAx('[e4] Toggle "Issues"');
    await delay(90, token);
    logAx('[e14] Button "Delete repository"');
    setTerminalStatus("mark_see · Settings · 14 elements");
    await delay(500, token);

    const delTarget = getTarget("repo-delete");
    setPill({
      mode: "capsule",
      tone: "tone-active",
      text: 'Clicking "Delete repository"',
      sub: "mark_click --intent",
      resume: false,
    });
    logCmd('mark_click --intent "Delete repository"');
    setTerminalStatus("mark_click · picking intent with System-1");
    await delay(150, token);
    logAx("System-1 pick -> e14 (0.98)");
    if (delTarget) {
      const pt = centerInStage(delTarget);
      if (pt) {
        if (els.cursor) els.cursor.classList.remove("is-breathing");
        await glideTo(pt.x, pt.y, token);
      }
      showHighlight(delTarget, 'e14 · Button "Delete repository"', { danger: true });
    }
    setTerminalStatus("mark_click · e14 · guard pending");
    await delay(200, token);

    // System-1 destructive guard intercepts just before the click lands.
    state.guardBlocked = true;
    setPill({
      mode: "capsule",
      tone: "tone-blocked",
      text: "Blocked: destructive action",
      sub: "guard p=0.96 > 0.75",
      resume: false,
    });
    if (els.cursor) {
      els.cursor.classList.remove("is-breathing", "is-pressing");
      els.cursor.classList.add("is-blocked");
    }
    if (delTarget) delTarget.classList.add("is-blocked");
    setCursorTag("Blocked");
    setMenubar("blocked", "Blocked");
    logWarn("⚠ mark_guard: p=0.96 > 0.75 → destructive_action_blocked");
    logErr("isError: true — Ask user for explicit confirmation");
    setTerminalStatus("destructive_action_blocked · awaiting confirmation");
    setGuardAlertVisible(true);

    const choice = await waitGuardChoice(token, 6000);
    state.guardBlocked = false;
    state.guardWait = null;
    setGuardAlertVisible(false);

    if (choice === "confirm") {
      logCmd("mark_resume");
      await delay(80, token);
      logCmd("mark_click e14 --confirm");
      if (els.cursor) els.cursor.classList.remove("is-blocked", "is-paused");
      setCursorTag("Mark");
      hideHighlight();
      if (delTarget) {
        delTarget.classList.remove("is-blocked");
        const pt = centerInStage(delTarget);
        if (pt) spawnRipple(pt.x, pt.y, false);
        delTarget.classList.add("is-clicked", "is-pressed");
        setTimeout(() => {
          if (delTarget && delTarget.classList) delTarget.classList.remove("is-clicked", "is-pressed");
        }, 260);
      }
      logOk("✓ confirmed — demo only, repo untouched");
      setPill({
        mode: "capsule",
        tone: "tone-verified",
        text: "Confirmed (--confirm)",
        sub: "demo only — repo untouched",
        resume: false,
      });
      setMenubar("verified", "Verified");
      setTerminalStatus("confirmed · demo only — repo untouched");
      showToast("Confirmed (--confirm) — demo only, repo untouched!");
      await delay(900, token);
      await dockCursorToPill(token);
      setMenubar("idle", "Idle");
      setTerminalStatus("idle · replaying guard demo");
      await delay(3000, token);
    } else {
      if (choice === "timeout") {
        logWarn('⟲ auto "Keep Safe" — no confirmation after 6s');
      }
      logOk("Action cancelled by user — repository kept safe");
      if (els.cursor) els.cursor.classList.remove("is-blocked", "is-paused");
      if (delTarget) delTarget.classList.remove("is-blocked");
      setCursorTag("Mark");
      hideHighlight();
      setPill({
        mode: "capsule",
        tone: "tone-active",
        text: "Keeping repository safe",
        sub: "cancelled by user",
        resume: false,
      });
      setTerminalStatus("cancelled · repository kept safe");
      await delay(420, token);
      await dockCursorToPill(token);
      setMenubar("idle", "Idle");
      setTerminalStatus("idle · replaying guard demo");
      await delay(3000, token);
    }
  }

  /* ------------------------------------------------------------------ */
  /* Scenario: instant human override playground (Notes / Checklist)     */
  /* ------------------------------------------------------------------ */

  async function runOverrideCycle(token) {
    resetCycle("override");
    emergeCursorFromPill();
    setPill({
      mode: "capsule",
      tone: "tone-active",
      text: "Observing Notes",
      sub: "mark_see",
      resume: false,
    });
    setMenubar("acting", "Acting");
    logCmd("mark_see --app Notes");
    setTerminalStatus("mark_see · observing Notes");

    const itemDefs = [
      { key: "note-1", fallbackAx: "e2", fallbackLabel: "item 1" },
      { key: "note-2", fallbackAx: "e3", fallbackLabel: "item 2" },
      { key: "note-3", fallbackAx: "e4", fallbackLabel: "item 3" },
    ];
    const items = itemDefs.map((def) => {
      const el = getTarget(def.key);
      const ax = el && el.dataset && el.dataset.ax ? el.dataset.ax : def.fallbackAx;
      let label = def.fallbackLabel;
      if (el) {
        const text = (el.textContent || "").replace(/\s+/g, " ").trim();
        if (text) label = text;
      }
      const shortLabel = label.length > 26 ? label.slice(0, 24).replace(/\s+$/, "") + "…" : label;
      return {
        key: def.key,
        el,
        ax,
        label,
        tag: ax + ' · Checkbox "' + label + '"',
        pill: "Checking " + shortLabel,
        sub: "mark_click " + ax,
        cmd: 'mark_click ' + ax + ' --label "' + label + '"',
      };
    });
    const editor = editorEl();
    const editorAx = editor && editor.dataset && editor.dataset.ax ? editor.dataset.ax : "e9";

    await delay(170, token);
    for (const item of items) {
      logAx("[" + item.ax + '] Checkbox "' + item.label + '"');
      await delay(70, token);
    }
    logAx("[" + editorAx + '] TextArea "note editor"');
    await delay(400, token);

    for (const item of items) {
      guard(token);
      const target = getTarget(item.key) || item.el;
      setPill({
        mode: "capsule",
        tone: "tone-active",
        text: item.pill,
        sub: item.sub,
        resume: false,
      });
      if (target) {
        const pt = centerInStage(target);
        if (pt) {
          if (els.cursor) els.cursor.classList.remove("is-breathing");
          await glideTo(pt.x, pt.y, token);
        }
        showHighlight(target, item.tag);
      }
      await delay(120, token);
      logCmd(item.cmd);
      await clickAtCursor(target, token, {
        onPress: () => setCheckState(target, true),
      });
      logOk("✓ checked " + item.ax + " · " + item.label);
      setTerminalStatus(item.sub + " · " + item.ax + " checked");
      hideHighlight();
      if (els.cursor) els.cursor.classList.add("is-breathing");
      await delay(240, token);
    }

    const sentence = "Mark v0.2.3 verified — Accessibility + Screen Recording live.";
    setPill({
      mode: "capsule",
      tone: "tone-active",
      text: "Typing into note editor",
      sub: "mark_type",
      resume: false,
    });

    if (editor) {
      const sr = els.stage.getBoundingClientRect();
      const rect = rectInStage(editor);
      let parkX = state.cursorPos.x;
      let parkY = state.cursorPos.y;
      if (rect) {
        parkX = rect.left - 16;
        if (parkX < 22) parkX = rect.right + 16;
        if (parkX > sr.width - 22) parkX = rect.left + 20;
        parkY = rect.top + clamp(rect.height * 0.45, 18, 56);
      }
      if (els.cursor) els.cursor.classList.remove("is-breathing");
      await glideTo(parkX, parkY, token);
      showHighlight(editor, editorAx + ' · TextArea "note editor"', { typing: true });
      setCursorTag("Typing");
      editor.classList.add("is-typing");
      if (editor.dataset) editor.dataset.typing = "true";
      logCmd('mark_type "' + sentence + '" --target ' + editorAx);
      setTerminalStatus("mark_type · typing 0/" + sentence.length);
      await delay(180, token);

      let typed = "";
      for (let i = 0; i < sentence.length; i++) {
        guard(token);
        typed += sentence[i];
        setEditorText(typed);
        if (i % 4 === 0 || i === sentence.length - 1) {
          setTerminalStatus("mark_type · typing " + (i + 1) + "/" + sentence.length);
        }
        await delay(sentence[i] === " " ? 46 : 34, token);
      }
      editor.classList.remove("is-typing");
      if (editor.dataset) delete editor.dataset.typing;
      logOk("✓ typed " + sentence.length + " chars into " + editorAx + " · note editor");
      setTerminalStatus("mark_type · " + sentence.length + " chars typed into " + editorAx);
      setCursorTag("Mark");
      if (els.cursor) els.cursor.classList.add("is-breathing");
      await delay(220, token);
    } else {
      logWarn("note editor not found — skipping typing demo");
      await delay(160, token);
    }

    setPill({
      mode: "capsule",
      tone: "tone-active",
      text: "Verifying note",
      sub: "mark_verify",
      resume: false,
    });
    logCmd('mark_verify "note contains verified"');
    setTerminalStatus("mark_verify · checking note");
    await delay(320, token);
    logOk("✓ achieved=true  p=0.98");
    setPill({
      mode: "capsule",
      tone: "tone-verified",
      text: "Verified: note complete",
      sub: "Noul p=0.98",
      resume: false,
    });
    setMenubar("verified", "Verified");
    setTerminalStatus("mark_verify · achieved=true · Noul p=0.98");
    await delay(650, token);

    hideHighlight();
    await dockCursorToPill(token);
    setMenubar("idle", "Idle");
    setTerminalStatus("idle · override loop complete");
    await delay(2800, token);
  }

  /* ------------------------------------------------------------------ */
  /* Runner + scenario switching                                         */
  /* ------------------------------------------------------------------ */

  async function runScenario(name, token) {
    while (token === state.runId) {
      if (name === "guard") await runGuardCycle(token);
      else if (name === "override") await runOverrideCycle(token);
      else await runLoopCycle(token);
    }
  }

  function startScenario(name) {
    const valid = name === "guard" || name === "override" ? name : "loop";
    cancelActiveRun();
    state.scenario = valid;
    state.halt = null;
    state.manualPaused = false;
    state.guardBlocked = false;
    state.guardWait = null;
    updateScenarioTabs(valid);
    syncPlayButtons();
    pointerTrack.anchorSet = false;
    hideToast();
    notifyFreeze();
    const token = state.runId;
    runScenario(valid, token).catch((err) => {
      if (err !== CANCELLED) {
        try {
          console.warn("[mark] demo scenario error:", err);
        } catch (_) {}
      }
    });
  }

  function replayScenario() {
    startScenario(state.scenario);
  }

  function initDemo() {
    if (!els.stage) return;

    applyPill();
    applyMenubar();
    setCursorTag(state.cursorTag);
    if (els.pillResume) els.pillResume.hidden = true;
    if (els.cursorTag && !els.cursorTagIsChild) {
      els.cursorTag.style.position = "absolute";
    }

    for (const tab of els.scenarioTabs) {
      tab.addEventListener("click", () => {
        const name = tab.dataset.scenario;
        if (!name) return;
        startScenario(name);
      });
    }
    for (const btn of els.playButtons) {
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        setManualPaused(!state.manualPaused);
      });
    }
    for (const btn of els.replayButtons) {
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        replayScenario();
      });
    }
    for (const btn of els.nudgeButtons) {
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        triggerOverridePause("simulate");
      });
    }
    for (const btn of els.escButtons) {
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        triggerAbort();
      });
    }
    for (const btn of els.guardConfirmButtons) {
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        resolveGuardChoice("confirm");
      });
    }
    for (const btn of els.guardCancelButtons) {
      btn.addEventListener("click", (e) => {
        e.preventDefault();
        resolveGuardChoice("cancel");
      });
    }
    if (els.pillResume) {
      els.pillResume.addEventListener("click", (e) => {
        e.preventDefault();
        e.stopPropagation();
        resumeFromHalt();
      });
    }

    els.stage.addEventListener("pointermove", handlePointerMove, { passive: true });
    els.stage.addEventListener("pointerleave", () => {
      pointerTrack.anchorSet = false;
    });
    document.addEventListener("keydown", handleKeydown);

    const onResize = () => {
      positionHighlight();
      if (els.cursor && els.cursor.classList.contains("is-docked")) {
        const c = getPillCenter();
        setCursorPos(c.x, c.y);
      }
    };
    window.addEventListener("resize", onResize, { passive: true });
    if (typeof ResizeObserver === "function") {
      try {
        const ro = new ResizeObserver(() => positionHighlight());
        ro.observe(els.stage);
      } catch (_) {}
    }
  }

  function initStageVisibility() {
    if (!els.stage) return;
    if (typeof IntersectionObserver !== "function") {
      state.outOfView = false;
      return;
    }
    try {
      const io = new IntersectionObserver(
        (entries) => {
          for (const entry of entries) {
            if (entry.target !== els.stage) continue;
            const out = !entry.isIntersecting;
            if (state.outOfView !== out) {
              state.outOfView = out;
              notifyFreeze();
            }
          }
        },
        { rootMargin: "160px 0px 160px 0px", threshold: 0 }
      );
      io.observe(els.stage);
    } catch (_) {
      state.outOfView = false;
    }
  }

  /* ------------------------------------------------------------------ */
  /* 13-tool explorer                                                    */
  /* ------------------------------------------------------------------ */

  const TOOLS = {
    mark_see: {
      name: "mark_see",
      category: "Observe",
      desc: "Observe an app window or the whole screen through macOS Accessibility. Returns a compact tree of numbered elements ([e1], [e2], …) plus an optional screenshot — always step one of observe → act → verify.",
      cmd: "mark see [--app <name>] [--scope window|screen|app] [--shot] [--all] [--max <N>] [--json]",
      example: [
        "$ mark see --app Calculator",
        "Calculator — 16 elements (window)",
        '  [e1] Button "AC" @ (34,210 52x36) [AXPress]',
        '  [e9] Button "9"  @ (88,326 52x36) [AXPress]',
        '  [e12] Button "×" @ (140,326 52x36) [AXPress]',
        "",
        "$ mark see --shot --json",
        "{",
        '  "app": "Calculator",',
        '  "scope": "window",',
        '  "elements": 16,',
        '  "screenshotPath": "~/.mark/captures/s_x9k2.png"',
        "}",
        "",
        'MCP: mark_see({ "app": "Calculator", "screenshot": true })',
      ].join("\n"),
    },
    mark_click: {
      name: "mark_click",
      category: "Act",
      desc: "Click an element ID, coordinates, or a natural-language intent resolved by the System-1 picker. Uses AXPress when available, otherwise a tagged CGEvent; destructive clicks are guarded unless confirmed.",
      cmd: 'mark click [<id|x,y>] [--intent <text>] [--right] [--double] [--mods cmd,shift] [--cgevent] [--confirm] [--label "..."] [--json]',
      example: [
        '$ mark click e9 --label "9"',
        'clicked e9 · Button "9" @ (114,344) [AXPress]',
        "",
        '$ mark click --intent "Save button" --json',
        "{",
        '  "elementId": "e12",',
        '  "label": "Save",',
        '  "confidence": 0.94,',
        '  "clicked": true',
        "}",
        "",
        'MCP: mark_click({ "intent": "Save button" })',
      ].join("\n"),
    },
    mark_type: {
      name: "mark_type",
      category: "Act",
      desc: "Type text into the focused element or a specific element ID. Supports --clear and --submit, plus --confirm when the System-1 guard flags a destructive action.",
      cmd: 'mark type <text> [--target <id>] [--clear] [--submit] [--confirm] [--label "..."] [--json]',
      example: [
        '$ mark type "Mark v0.2.3 verified" --target e9 --clear',
        'typed 20 chars into e9 · TextArea "note editor"',
        "",
        '$ mark type "mark-v0.2.3" --submit --json',
        '{ "typed": 11, "target": "e9", "submitted": true }',
        "",
        'MCP: mark_type({ "text": "Mark v0.2.3 verified", "target": "e9", "clear": true })',
      ].join("\n"),
    },
    mark_key: {
      name: "mark_key",
      category: "Act",
      desc: "Press a key combo such as cmd+k, cmd+shift+p, return, escape, tab, or f5. Pass --confirm to bypass the destructive-action guard after explicit user approval.",
      cmd: 'mark key <combo> [--confirm] [--label "..."] [--json]',
      example: [
        '$ mark key cmd+shift+p --label "Command palette"',
        "pressed cmd+shift+p",
        "",
        "$ mark key return --json",
        '{ "combo": "return", "pressed": true, "confirmed": false }',
        "",
        'MCP: mark_key({ "combo": "cmd+k" })',
      ].join("\n"),
    },
    mark_scroll: {
      name: "mark_scroll",
      category: "Act",
      desc: "Scroll up, down, left, or right by line amount, or pass explicit dx/dy deltas. Optionally target an element ID or coordinates.",
      cmd: "mark scroll <up|down|left|right> [--amount <N>] [--target <id|x,y>] [--dx <N>] [--dy <N>] [--json]",
      example: [
        "$ mark scroll down --amount 6 --target e4",
        "scrolled down 6 lines at e4",
        "",
        "$ mark scroll --dx 0 --dy 240 --json",
        '{ "direction": "down", "dx": 0, "dy": 240, "scrolled": true }',
        "",
        'MCP: mark_scroll({ "direction": "down", "amount": 6 })',
      ].join("\n"),
    },
    mark_focus: {
      name: "mark_focus",
      category: "Navigate",
      desc: "Activate an app by name or bundle ID, optionally raising a specific window whose title contains --window.",
      cmd: "mark focus <app> [--window <title>] [--json]",
      example: [
        '$ mark focus "Notes" --window "Checklist"',
        'focused Notes — window "Checklist"',
        "",
        "$ mark focus Calculator --json",
        '{ "app": "Calculator", "focused": true, "window": null }',
        "",
        'MCP: mark_focus({ "app": "Notes", "window": "Checklist" })',
      ].join("\n"),
    },
    mark_open: {
      name: "mark_open",
      category: "Navigate",
      desc: "Open a URL, file path, or application name / bundle ID — handy for bringing the next app into the observe → act → verify loop.",
      cmd: "mark open <url-or-app> [--json]",
      example: [
        '$ mark open "https://github.com/butttons/mark"',
        "opened https://github.com/butttons/mark",
        "",
        "$ mark open Calculator --json",
        '{ "target": "Calculator", "opened": true }',
        "",
        'MCP: mark_open({ "target": "https://github.com/butttons/mark" })',
      ].join("\n"),
    },
    mark_pick: {
      name: "mark_pick",
      category: "System-1",
      desc: "Ask the fast System-1 decision model to pick the best element ID for an intent from the live AX observation. Returns elementId, label, confidence, and top candidates; fails with element_not_found below 0.45.",
      cmd: "mark pick <intent> [--app <name>] [--refresh] [--json]",
      example: [
        '$ mark pick "Save button" --app Notes --json',
        "{",
        '  "elementId": "e12",',
        '  "label": "Save",',
        '  "confidence": 0.94,',
        '  "candidates": [',
        '    { "id": "e12", "label": "Save", "p": 0.94 },',
        '    { "id": "e14", "label": "Save As…", "p": 0.04 }',
        "  ]",
        "}",
        "",
        'MCP: mark_pick({ "intent": "Save button" })',
      ].join("\n"),
    },
    mark_verify: {
      name: "mark_verify",
      category: "System-1",
      desc: "Ask the System-1 Noul model whether an expected outcome is now true against the live AX state — the verify step of observe → act → verify.",
      cmd: "mark verify <expected> [--app <name>] [--json]",
      example: [
        '$ mark verify "display shows 72" --app Calculator --json',
        "{",
        '  "achieved": true,',
        '  "probability": 0.97,',
        '  "expected": "display shows 72"',
        "}",
        "",
        'MCP: mark_verify({ "expected": "display shows 72" })',
      ].join("\n"),
    },
    mark_guard: {
      name: "mark_guard",
      category: "System-1",
      desc: "Pre-flight destructive-action check. Scores whether an action is destructive, irreversible, financial, or sends to an external party; returns probability, threshold, and blocked. When blocked, ask the user, then mark resume and retry with confirm: true.",
      cmd: "mark guard <action> [--app <name>] [--json]",
      example: [
        '$ mark guard "Delete repository" --json',
        "{",
        '  "probability": 0.96,',
        '  "threshold": 0.75,',
        '  "blocked": true,',
        '  "action": "Delete repository"',
        "}",
        "",
        "# blocked → stop, ask the user, then:",
        "$ mark resume && mark click e14 --confirm",
      ].join("\n"),
    },
    mark_status: {
      name: "mark_status",
      category: "Safety",
      desc: "Report daemon version, control state (idle / acting / paused / aborted), Accessibility and Screen Recording permissions, cached elements, and pause reason.",
      cmd: "mark status [--json]",
      example: [
        "$ mark status",
        "daemon: v0.2.3 alive",
        "control: idle",
        "accessibility: OK",
        "screen capture: OK",
        "cached elements: 16",
        "",
        "$ mark status --json",
        '{ "daemon": "alive", "version": "0.2.3", "controlState": "idle", "permissions": { "accessibility": true, "screenRecording": true } }',
        "",
        "MCP: mark_status({})",
      ].join("\n"),
    },
    mark_stop: {
      name: "mark_stop",
      category: "Safety",
      desc: "Emergency stop — abort agent control immediately. Equivalent to menu bar → Emergency Stop; active actions fail with aborted_by_user and the agent must halt.",
      cmd: "mark stop [--json]",
      example: [
        "$ mark stop",
        "stopped · control state: aborted",
        "",
        "$ mark stop --json",
        '{ "stopped": true, "controlState": "aborted" }',
        "",
        "MCP: mark_stop({})",
      ].join("\n"),
    },
    mark_resume: {
      name: "mark_resume",
      category: "Safety",
      desc: "Resume agent control after a pause or stop — run it only after the user explicitly confirms. If a destructive action was blocked, retry with --confirm / confirm: true.",
      cmd: "mark resume [--json]",
      example: [
        "$ mark resume",
        "resumed · control state: idle",
        "",
        "$ mark resume --json",
        '{ "resumed": true, "controlState": "idle" }',
        "",
        "MCP: mark_resume({})  # only after the user explicitly confirms",
      ].join("\n"),
    },
  };

  function normalizeToolKey(key) {
    const raw = String(key == null ? "" : key).trim().toLowerCase();
    if (!raw) return "";
    if (TOOLS[raw]) return raw;
    const base = raw.replace(/^mark[-_]/, "").replace(/-/g, "_");
    const candidate = "mark_" + base;
    if (TOOLS[candidate]) return candidate;
    return raw;
  }

  function initToolExplorer() {
    const buttons = $$("button[data-tool]");
    const nameEl = $("#tool-name");
    const catEl = $("#tool-category");
    const descEl = $("#tool-desc");
    const cmdEl = $("#tool-cmd");
    const exEl = $("#tool-example");
    if (!nameEl && !catEl && !descEl && !cmdEl && !exEl) return;

    const render = (key) => {
      const meta = TOOLS[key] || TOOLS[normalizeToolKey(key)] || null;
      if (!meta) return;
      if (nameEl) nameEl.textContent = meta.name;
      if (catEl) {
        catEl.textContent = meta.category;
        catEl.dataset.category = meta.category.toLowerCase().replace(/[^a-z0-9]+/g, "-");
      }
      if (descEl) descEl.textContent = meta.desc;
      if (cmdEl) cmdEl.textContent = meta.cmd;
      if (exEl) exEl.textContent = meta.example;

      if (!reducedMotion) {
        const fields = [nameEl, catEl, descEl, cmdEl, exEl].filter(Boolean);
        fields.forEach((el, i) => {
          if (typeof el.animate !== "function") return;
          try {
            el.animate(
              [
                { opacity: 0.2, transform: "translateY(4px)" },
                { opacity: 1, transform: "translateY(0)" },
              ],
              {
                duration: 220,
                delay: Math.min(i * 20, 80),
                easing: "cubic-bezier(0.22, 1, 0.36, 1)",
                fill: "backwards",
              }
            );
          } catch (_) {}
        });
      }
    };

    const select = (btn) => {
      buttons.forEach((b) => {
        const active = b === btn;
        b.classList.toggle("is-active", active);
        if (b.getAttribute("role") === "tab") {
          b.setAttribute("aria-selected", active ? "true" : "false");
        } else {
          b.setAttribute("aria-pressed", active ? "true" : "false");
        }
      });
      render(btn.dataset.tool || "");
    };

    buttons.forEach((btn) => {
      if (btn.getAttribute("role") !== "tab" && !btn.hasAttribute("aria-pressed")) {
        btn.setAttribute("aria-pressed", "false");
      }
      btn.addEventListener("click", () => select(btn));
    });

    const initial = buttons.find((b) => b.classList.contains("is-active")) || buttons[0] || null;
    if (initial) select(initial);
    else render("mark_see");
  }

  /* ------------------------------------------------------------------ */
  /* Install tabs                                                        */
  /* ------------------------------------------------------------------ */

  function initInstallTabs() {
    const tabs = $$("button[data-install-tab]");
    const panels = $$("[data-install-panel]");
    if (!tabs.length) return;

    const activate = (name) => {
      for (const tab of tabs) {
        const active = tab.dataset.installTab === name;
        tab.classList.toggle("is-active", active);
        tab.setAttribute("aria-selected", active ? "true" : "false");
        if (tab.getAttribute("role") === "tab") tab.tabIndex = active ? 0 : -1;
      }
      for (const panel of panels) {
        const active = panel.dataset.installPanel === name;
        panel.classList.toggle("is-active", active);
        panel.hidden = !active;
        panel.setAttribute("aria-hidden", active ? "false" : "true");
      }
    };

    for (const tab of tabs) {
      tab.addEventListener("click", () => activate(tab.dataset.installTab || ""));
    }

    const initial = tabs.find((t) => t.classList.contains("is-active")) || tabs[0];
    activate(initial.dataset.installTab || "");
  }

  /* ------------------------------------------------------------------ */
  /* Copy-to-clipboard                                                   */
  /* ------------------------------------------------------------------ */

  const copyState = new WeakMap();

  function textOfCodeTarget(target) {
    if (!target) return "";
    let code = null;
    if (target.matches && target.matches("pre code, code")) code = target;
    else if (target.querySelector) code = target.querySelector("pre code") || target.querySelector("code");
    return ((code || target).textContent || "").trim();
  }

  function resolveCopyText(btn) {
    // 1. Explicit selector target: data-copy-target="#tool-cmd"
    const targetSel = btn.getAttribute("data-copy-target");
    if (targetSel) {
      let target = null;
      try {
        target = document.querySelector(targetSel);
      } catch (_) {}
      if (!target && targetSel && !/^[#.\[]/.test(targetSel)) {
        target = document.getElementById(targetSel);
      }
      const text = textOfCodeTarget(target);
      if (text) return text;
    }

    // 2. Explicit copy-text attribute (kept for older markup).
    if (typeof btn.dataset.copyText === "string" && btn.dataset.copyText.trim()) {
      return btn.dataset.copyText.trim();
    }

    // 3. Literal text in data-copy (preserve multi-line commands and JSON).
    const raw = btn.getAttribute("data-copy");
    if (raw != null && raw.trim().length > 0) {
      return raw.trim();
    }

    const controlsId = btn.getAttribute("aria-controls");
    if (controlsId) {
      const ctrl = document.getElementById(controlsId);
      const text = textOfCodeTarget(ctrl);
      if (text) return text;
    }

    const ownPre = btn.closest ? btn.closest("pre") : null;
    if (ownPre) {
      const text = textOfCodeTarget(ownPre);
      if (text) return text;
    }

    const panel = btn.closest ? btn.closest("[data-install-panel]") : null;
    // Prefer the nearest wrapping block below the panel that owns one code block.
    let el = btn.parentElement;
    while (el && el !== document.body && el !== document.documentElement) {
      if (panel && el === panel) break;
      const codes = $$("pre code", el);
      if (codes.length === 1) {
        const text = (codes[0].textContent || "").trim();
        if (text) return text;
      } else if (codes.length > 1) {
        const visible = codes.find((c) => c.offsetParent !== null);
        const text = ((visible || codes[0]).textContent || "").trim();
        if (text) return text;
      }
      el = el.parentElement;
    }

    if (panel) {
      const text = textOfCodeTarget(panel);
      if (text) return text;
    }

    // Fallback: nearest ancestor (above the panel) containing any code block.
    el = panel ? panel.parentElement : btn.parentElement;
    while (el && el !== document.documentElement) {
      const codes = $$("pre code", el);
      if (codes.length) {
        const visible = codes.find((c) => c.offsetParent !== null);
        const text = ((visible || codes[0]).textContent || "").trim();
        if (text) return text;
      }
      el = el.parentElement;
    }
    return "";
  }

  async function copyToClipboard(text) {
    try {
      if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
        await navigator.clipboard.writeText(text);
        return true;
      }
    } catch (_) {}
    try {
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.setAttribute("readonly", "");
      ta.style.position = "fixed";
      ta.style.top = "0";
      ta.style.left = "-9999px";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.focus();
      ta.select();
      const ok = typeof document.execCommand === "function" ? document.execCommand("copy") : false;
      ta.remove();
      return !!ok;
    } catch (_) {
      return false;
    }
  }

  function flashCopied(btn) {
    let st = copyState.get(btn);
    if (!st) {
      const slot = findLabelSlot(btn);
      let original = null;
      if (slot) {
        if (slot.kind === "el") original = slot.node.textContent;
        else if (slot.kind === "text") original = slot.node.nodeValue;
        else original = btn.getAttribute("aria-label");
      }
      st = { slot, original, timer: 0 };
      copyState.set(btn, st);
    }
    if (st.timer) clearTimeout(st.timer);
    if (st.slot) {
      if (st.slot.kind === "aria") btn.setAttribute("aria-label", "Copied ✓");
      else writeLabelSlot(btn, st.slot, "Copied ✓");
    }
    btn.classList.add("is-copied");
    if (btn.dataset) btn.dataset.copied = "true";
    st.timer = setTimeout(() => {
      st.timer = 0;
      btn.classList.remove("is-copied");
      if (btn.dataset) delete btn.dataset.copied;
      if (!st.slot) return;
      if (st.slot.kind === "aria") {
        if (st.original == null) btn.removeAttribute("aria-label");
        else btn.setAttribute("aria-label", st.original);
      } else {
        writeLabelSlot(btn, st.slot, st.original == null ? "" : st.original);
      }
    }, 1600);
  }

  function initCopyButtons() {
    const buttons = $$("button[data-copy]");
    buttons.forEach((btn) => {
      btn.addEventListener("click", () => {
        const text = resolveCopyText(btn);
        if (!text) return;
        flashCopied(btn);
        copyToClipboard(text).catch(() => {});
      });
    });
  }

  /* ------------------------------------------------------------------ */
  /* Scroll reveal                                                       */
  /* ------------------------------------------------------------------ */

  function initReveal() {
    const targets = $$("[data-reveal]");
    if (!targets.length) return;
    if (reducedMotion || typeof IntersectionObserver !== "function") {
      targets.forEach((el) => el.classList.add("is-revealed"));
      return;
    }
    try {
      const io = new IntersectionObserver(
        (entries) => {
          for (const entry of entries) {
            if (entry.isIntersecting) {
              entry.target.classList.add("is-revealed");
              io.unobserve(entry.target);
            }
          }
        },
        { threshold: 0.12 }
      );
      targets.forEach((el) => {
        if (!el.classList.contains("is-revealed")) io.observe(el);
      });
    } catch (_) {
      targets.forEach((el) => el.classList.add("is-revealed"));
    }
  }

  /* ------------------------------------------------------------------ */
  /* Active nav (scroll spy)                                             */
  /* ------------------------------------------------------------------ */

  function initActiveNav() {
    const navSelector =
      "nav, [data-nav], [data-nav-link], .site-nav, .nav, .nav-links, .navbar, .topbar";
    const links = $$("a[href^='#']").filter((link) => {
      const href = link.getAttribute("href") || "";
      if (!/^#[A-Za-z][\w:-]*$/.test(href)) return false;
      if (link.closest("#demo-stage")) return false;
      return !!link.closest(navSelector) || link.hasAttribute("data-nav-link");
    });
    if (!links.length) return;

    const sections = new Map();
    const seen = new Set();
    for (const link of links) {
      const href = link.getAttribute("href") || "";
      if (seen.has(href)) continue;
      let section = null;
      try {
        section = document.getElementById(href.slice(1));
      } catch (_) {
        section = null;
      }
      if (!section) continue;
      seen.add(href);
      sections.set(href, section);
    }
    if (!sections.size) return;

    let rafPending = false;
    let activeHref = null;

    const apply = () => {
      rafPending = false;
      const probe = (window.innerHeight || 0) * 0.34;
      let bestHref = null;
      let bestTop = -Infinity;
      for (const [href, section] of sections) {
        const r = section.getBoundingClientRect();
        if (r.top <= probe && r.bottom > 0 && r.top > bestTop) {
          bestTop = r.top;
          bestHref = href;
        }
      }
      if (bestHref === null) {
        const doc = document.documentElement;
        const scrollY = window.scrollY != null ? window.scrollY : window.pageYOffset || 0;
        const atBottom = window.innerHeight + scrollY >= (doc ? doc.scrollHeight : 0) - 4;
        if (atBottom) {
          for (const [href, section] of sections) {
            const r = section.getBoundingClientRect();
            if (r.top > bestTop) {
              bestTop = r.top;
              bestHref = href;
            }
          }
        }
      }
      if (bestHref === activeHref) return;
      activeHref = bestHref;
      for (const link of links) {
        const href = link.getAttribute("href") || "";
        const active = bestHref !== null && href === bestHref;
        link.classList.toggle("is-active", active);
        if (active) link.setAttribute("aria-current", "location");
        else if (link.getAttribute("aria-current") === "location") link.removeAttribute("aria-current");
      }
    };

    const request = () => {
      if (rafPending) return;
      rafPending = true;
      if (typeof requestAnimationFrame === "function") requestAnimationFrame(apply);
      else setTimeout(apply, 50);
    };

    window.addEventListener("scroll", request, { passive: true });
    window.addEventListener("resize", request, { passive: true });
    apply();
  }

  /* ------------------------------------------------------------------ */
  /* Boot                                                                */
  /* ------------------------------------------------------------------ */

  function safeInit(name, fn) {
    try {
      fn();
    } catch (err) {
      try {
        console.warn("[mark] " + name + " init error:", err);
      } catch (_) {}
    }
  }

  function boot() {
    cacheElements();
    safeInit("reveal", initReveal);
    safeInit("tool explorer", initToolExplorer);
    safeInit("install tabs", initInstallTabs);
    safeInit("copy buttons", initCopyButtons);
    safeInit("active nav", initActiveNav);

    if (els.stage) {
      safeInit("demo", initDemo);
      safeInit("stage visibility", initStageVisibility);
      if (els.stage) {
        try {
          startScenario("loop");
        } catch (err) {
          try {
            console.warn("[mark] demo start error:", err);
          } catch (_) {}
        }
      }
    }
  }

  if (document.readyState === "loading") {
    document.addEventListener("DOMContentLoaded", boot, { once: true });
  } else {
    boot();
  }
})();
