// Console-capture + escape-hatch + zoom + list-marker + media-cap +
// scroll-report + default-scheme + font-properties + data-file + events shim
// for sandboxed HTML doc cards (specs 2607.0004, 2607.0006, 2610.0003,
// 2610.0007, 2610.0010, 2610.0011, 2611.0002, 2611.0003, 2611.0019,
// 2611.0023, 2612.0002). Placed by CardProtocol.respond in every tarmac-card:// response
// after the file's leading doctype, so it runs before any author script and
// observes console/error/escape activity from the very first line of card
// script. Must never throw or break the host page — every path here is
// defensive.
(function () {
  // Filled with the user's fonts per request (CardFontVariables.filling); the
  // file as it stands is valid JavaScript and holds none.
  var bootFonts = [/*tarmac-fonts*/][0];

  // The default colour scheme (spec 2610.0007): a card follows the appearance
  // unless its author states a scheme. A meta is the weakest statement there
  // is, so a color-scheme in the author's CSS wins with no code here. But the
  // first such meta in the tree is the one read, so this one leaves when the
  // author's is parsed: the observer's callback runs before the next paint.
  try {
    var defaultScheme = document.createElement("meta");
    defaultScheme.name = "color-scheme";
    defaultScheme.content = "light dark";
    document.head.appendChild(defaultScheme);
    var authorScheme = new MutationObserver(function () {
      var stated = document.querySelectorAll('meta[name="color-scheme" i]');
      for (var i = 0; i < stated.length; i++) {
        if (stated[i] !== defaultScheme) {
          defaultScheme.remove();
          authorScheme.disconnect();
          return;
        }
      }
    });
    authorScheme.observe(document.documentElement, { childList: true, subtree: true });
    document.addEventListener("DOMContentLoaded", function () {
      authorScheme.disconnect();
    });
  } catch (e) {
    // A document with no default scheme is the one it was before.
  }

  // The card is kept out of sight until its document has started, which is
  // now: what there is to see before that is white, and this document
  // may be dark. Said here, and not at the end of the load: a document that
  // stops its own load never ends it.
  try {
    window.parent.postMessage({ tarmac: "started", source: location.href }, "*");
  } catch (e) {
    // The host page counts a frame that has loaded as started.
  }

  // The user's fonts (spec 2610.0010) are custom properties of one rule in a
  // constructed stylesheet. The inline style of the root would drop an
  // author's <html style>, and a <style> element would come before the
  // author's own, whose :root rule would then win.
  var fontStyle = null;

  function adoptSheet(text) {
    var sheet = new CSSStyleSheet();
    sheet.replaceSync(text);
    document.adoptedStyleSheets = document.adoptedStyleSheets.concat(sheet);
    return sheet;
  }

  function applyFonts(vars) {
    try {
      if (!vars || typeof vars !== "object" || Array.isArray(vars)) return;
      if (!fontStyle) fontStyle = adoptSheet(":root{}").cssRules[0].style;
      Object.keys(vars).forEach(function (name) {
        if (name.indexOf("--tarmac-") === 0 && typeof vars[name] === "string") {
          fontStyle.setProperty(name, vars[name]);
        }
      });
    } catch (e) {
      // A page without the properties is the page it was.
    }
  }

  // Media no wider than a column that reads well (spec 2611.0023). The rules
  // have no specificity, so an author rule on the same property wins unless
  // it is a :where() rule too. Only a medium that can scale is capped: an SVG
  // with no viewBox would be cropped. `height: auto` only where a width
  // attribute is given: on a medium with only a height, it makes it grow.
  try {
    adoptSheet(
      ":where(svg[viewBox], img, video, canvas) { max-width: min(100%, 1080px); object-fit: contain; }\n" +
        ":where(img[width], svg[viewBox][width], video[width]) { height: auto; }"
    );
  } catch (e) {
    // A card with no cap is the card it was.
  }

  applyFonts(bootFonts);

  // The data file's content (spec 2611.0002), there before any script of the
  // page runs. A page that gives the global another value keeps it: the
  // content goes to this object, never through `window.tarmac`.
  var tarmac = {};
  window.tarmac = tarmac;

  function deliver(text) {
    if (typeof text !== "string") return;
    var value;
    try {
      value = JSON.parse(text);
    } catch (e) {
      return;
    }
    tarmac.data = value;
    window.dispatchEvent(new CustomEvent("tarmac:data", { detail: value }));
  }

  // Pushed values (spec 2611.0003), one `tarmac:push` each, in order. Each
  // text has its own guard: one that does not parse, or a listener that
  // throws, stops none after it. `window.tarmac.data` is not theirs.
  function dispatchEvents(texts) {
    if (!Array.isArray(texts)) return;
    for (var i = 0; i < texts.length; i++) {
      if (typeof texts[i] !== "string") continue;
      var value;
      try {
        value = JSON.parse(texts[i]);
      } catch (e) {
        relay("error", ["tarmac:push: not valid JSON"]);
        continue;
      }
      try {
        window.dispatchEvent(new CustomEvent("tarmac:push", { detail: value }));
      } catch (e) {
        // A listener's error is the page's, and WebKit reports it as such.
      }
    }
  }

  function safeSerialize(args) {
    return Array.prototype.map.call(args, serializeOne);
  }

  function serializeOne(v) {
    try {
      if (v === null || v === undefined) return v;
      var t = typeof v;
      if (t === "string" || t === "number" || t === "boolean") return v;
      if (t === "function" || t === "symbol" || t === "bigint") return String(v);
      if (typeof Node !== "undefined" && v instanceof Node) {
        return "[" + (v.nodeName || "NODE") + "]";
      }
      var seen = new Set();
      return JSON.parse(
        JSON.stringify(v, function (_key, val) {
          if (typeof val === "object" && val !== null) {
            if (seen.has(val)) return "[circular]";
            seen.add(val);
          }
          if (typeof val === "function" || typeof val === "symbol" || typeof val === "bigint") {
            return String(val);
          }
          return val;
        }),
      );
    } catch (e) {
      return "[unserializable]";
    }
  }

  function relay(level, args) {
    try {
      window.parent.postMessage({ tarmac: "console", level: level, args: safeSerialize(args) }, "*");
    } catch (e) {
      // Never let a relay failure break the card.
    }
  }

  var originals = {};
  ["log", "info", "warn", "error"].forEach(function (level) {
    originals[level] = console[level] ? console[level].bind(console) : function () {};
    console[level] = function () {
      try {
        originals[level].apply(console, arguments);
      } catch (e) {
        // ignore
      }
      relay(level, Array.prototype.slice.call(arguments));
    };
  });

  window.addEventListener("error", function (e) {
    try {
      relay("error", [e && e.message ? e.message : String(e)]);
    } catch (err) {
      // ignore
    }
  });

  window.addEventListener("unhandledrejection", function (e) {
    try {
      var reason = e && "reason" in e ? e.reason : e;
      relay("error", [reason]);
    } catch (err) {
      // ignore
    }
  });

  window.addEventListener("keydown", function (e) {
    try {
      if (e.key === "Escape") {
        window.parent.postMessage({ tarmac: "escape" }, "*");
      }
    } catch (err) {
      // ignore
    }
  });

  // Scheduler gate (spec 2609.0002): the board pauses a culled card's
  // schedulers. The natives are captured HERE — at load, before any card script
  // runs — so the resume path can never route through the gate's own wrappers,
  // and a card that overwrites a scheduler global cannot break resume.
  var nativeRaf = window.requestAnimationFrame.bind(window);
  var nativeCancelRaf = window.cancelAnimationFrame.bind(window);
  var nativeSetTimeout = window.setTimeout.bind(window);
  var nativeClearTimeout = window.clearTimeout.bind(window);
  var nativeSetInterval = window.setInterval.bind(window);
  var nativeClearInterval = window.clearInterval.bind(window);
  var nativeNow = performance.now.bind(performance);

  // A capture (spec 2612.0002) runs the card's frames and due timers by hand,
  // in the app's rounds (`tick`), culled or not. So the card is paused only
  // when it is culled and no capture is open.
  var culled = false;
  var capture = { open: false, drawn: true, ticked: false };
  var paused = false;
  // rAF needs its own id space: a call made while paused never reaches the
  // native, so there is no native id to hand back — yet cancelAnimationFrame
  // must still accept what we returned. The timers need none; both always reach
  // their native at call time, so both return the native id directly.
  var rafSeq = 0;
  var rafHeld = {}; // shim id -> { cb, nativeId | null }
  // Every timer of the card, by native id, with when it is next due: a round
  // runs the due ones, and each runs once, by hand or by its native.
  // { interval, cb, args, delay, due, held }
  var timers = {};
  var catchUpId = null; // the single native frame a resume issues
  // A timer due this close to a round runs in it: the round before its due
  // time would leave it to the next, 16 ms on.
  var dueSlack = 4;

  function idsAscending(held) {
    var out = [];
    for (var k in held) out.push(Number(k));
    return out.sort(function (a, b) {
      return a - b;
    });
  }

  function runHeld(fn, args) {
    // One throwing callback must not strand the rest of the flush — the native
    // schedulers isolate callbacks by running each in its own task. It must
    // still be REPORTED, though: the live path lets a throw reach window.onerror
    // and the error relay, and swallowing it here would make a card's exception
    // vanish precisely when the callback happened to be flushed after a cull.
    try {
      fn.apply(null, args);
    } catch (e) {
      relay("error", [e && e.message ? e.message : String(e)]);
    }
  }

  // Cancelling, not merely holding, is the load-bearing half: an outstanding
  // request the engine never services still costs the page a standing charge
  // until WebKit's next 10 s tick for a non-visible frame.
  function cancelNativeFrames() {
    if (catchUpId !== null) {
      nativeCancelRaf(catchUpId);
      catchUpId = null;
    }
    var ids = idsAscending(rafHeld);
    for (var i = 0; i < ids.length; i++) {
      var e = rafHeld[ids[i]];
      if (e.nativeId !== null) {
        nativeCancelRaf(e.nativeId);
        e.nativeId = null;
      }
    }
  }

  function gate() {
    var pause = culled && !capture.open;
    if (pause === paused) return;
    paused = pause;
    if (paused) {
      cancelNativeFrames();
      return;
    }
    flushTimeouts();
    if (!capture.open) flushFrames();
  }

  function flushTimeouts() {
    var ids = idsAscending(timers).filter(function (id) {
      return timers[id].held;
    });
    if (ids.length === 0) return;
    // A native hop, so card code never runs re-entrantly inside the shim's own
    // message listener.
    nativeSetTimeout(function () {
      for (var i = 0; i < ids.length; i++) {
        var e = timers[ids[i]];
        if (!e || paused) continue; // cleared, run, or culled again mid-flush
        delete timers[ids[i]];
        runHeld(e.cb, e.args);
      }
    }, 0);
  }

  function flushFrames() {
    var ids = idsAscending(rafHeld);
    if (ids.length === 0) return;
    // One catch-up frame for the whole queue — the card sees one frame, not one
    // per frame missed.
    catchUpId = nativeRaf(function (ts) {
      catchUpId = null;
      for (var i = 0; i < ids.length; i++) {
        var e = rafHeld[ids[i]];
        if (!e || paused || capture.open) continue;
        delete rafHeld[ids[i]];
        runHeld(e.cb, [ts]);
      }
    });
  }

  function gatedRaf(cb) {
    var id = ++rafSeq;
    var entry = { cb: cb, nativeId: null };
    rafHeld[id] = entry;
    if (paused || capture.open) return id;
    // A request cancelled for a capture can still fire: it runs nothing.
    entry.nativeId = nativeRaf(function (ts) {
      if (rafHeld[id] !== entry || entry.nativeId === null) return;
      delete rafHeld[id];
      cb(ts);
    });
    return id;
  }

  function gatedCancelRaf(id) {
    var e = rafHeld[id];
    if (!e) return;
    delete rafHeld[id];
    if (e.nativeId !== null) nativeCancelRaf(e.nativeId);
  }

  function delayOf(delay) {
    var ms = Number(delay);
    return ms > 0 ? ms : 0;
  }

  function gatedSetTimeout(cb, delay) {
    if (typeof cb !== "function") return nativeSetTimeout(cb, delay);
    var extra = Array.prototype.slice.call(arguments, 2);
    // Gated at FIRE time, not call time: a timeout armed before the cull is
    // still outstanding across it, and a culled frame's timers are throttled to
    // ~1 Hz rather than stopped — so a call-time gate would run card code while
    // the card is paused.
    var id = nativeSetTimeout(function () {
      var e = timers[id];
      if (!e) return;
      if (paused) {
        e.held = true;
        return;
      }
      delete timers[id];
      cb.apply(null, extra);
    }, delay);
    timers[id] = { interval: false, cb: cb, args: extra, due: nativeNow() + delayOf(delay), held: false };
    return id;
  }

  // The browser has one id space for both kinds, so either clear ends either.
  function gatedClearTimeout(id) {
    delete timers[id];
    nativeClearTimeout(id);
  }

  function gatedClearInterval(id) {
    delete timers[id];
    nativeClearInterval(id);
  }

  function gatedSetInterval(cb, delay) {
    if (typeof cb !== "function") return nativeSetInterval(cb, delay);
    var extra = Array.prototype.slice.call(arguments, 2);
    // Ticks missed during a pause are dropped, never queued: an interval is a
    // cadence, and flushing N of them on resume is the frame storm this gate
    // exists to avoid. The native keeps ticking so its id stays clearable.
    // In a capture the rounds run it, and its native ticks do nothing.
    var id = nativeSetInterval(function () {
      var e = timers[id];
      if (!e || paused || capture.open) return;
      e.due = nativeNow() + e.delay;
      cb.apply(null, extra);
    }, delay);
    timers[id] = { interval: true, cb: cb, args: extra, delay: delayOf(delay), due: nativeNow() + delayOf(delay), held: false };
    return id;
  }

  window.requestAnimationFrame = gatedRaf;
  window.cancelAnimationFrame = gatedCancelRaf;
  window.setTimeout = gatedSetTimeout;
  window.clearTimeout = gatedClearTimeout;
  window.setInterval = gatedSetInterval;
  window.clearInterval = gatedClearInterval;

  // While a capture is open the page reads itself as visible, also in a view
  // that cannot draw; the shim fires no visibilitychange of its own.
  function overrideVisibility(open) {
    try {
      if (open) {
        Object.defineProperty(document, "hidden", { value: false, configurable: true });
        Object.defineProperty(document, "visibilityState", { value: "visible", configurable: true });
      } else {
        delete document.hidden;
        delete document.visibilityState;
      }
    } catch (e) {
      // A page that reads the real values is captured as it is.
    }
  }

  function runningAnimations() {
    try {
      return document.getAnimations().filter(function (a) {
        return a.playState === "running";
      });
    } catch (e) {
      return [];
    }
  }

  function hasFiniteEnd(a) {
    try {
      return isFinite(a.effect.getComputedTiming().endTime);
    } catch (e) {
      return false;
    }
  }

  // A page that has never drawn has its CSS time stopped at the first
  // keyframe: its finite animations are taken to their end, or it would be
  // captured as it starts.
  function finishNeverDrawn() {
    if (capture.drawn) return;
    runningAnimations().forEach(function (a) {
      if (!hasFiniteEnd(a)) return;
      try {
        a.finish();
      } catch (e) {
        // An animation that cannot be finished is reported as running.
      }
    });
  }

  // What would still move: a frame asked for, a timer due within `within`
  // ms, a running animation. After a round a never-drawn page's finite
  // animations are not counted: they are finished before the next snapshot.
  // The answer to an ask carries the ask's id, which the app matches; the
  // report after a round carries the round's number.
  function report(ask, within, round) {
    var asked = ask !== undefined;
    var end = nativeNow() + (typeof within === "number" && isFinite(within) ? within : 0);
    var timer = false;
    for (var id in timers) if (timers[id].due <= end) timer = true;
    var animation = runningAnimations().some(function (a) {
      return asked || capture.drawn || !hasFiniteEnd(a);
    });
    try {
      var message = {
        tarmac: "report",
        frame: idsAscending(rafHeld).length > 0,
        timer: timer,
        animation: animation,
        source: location.href,
      };
      if (asked) message.ask = ask;
      if (Number.isInteger(round)) message.round = round;
      window.parent.postMessage(message, "*");
    } catch (e) {
      // ignore
    }
  }

  // One round: each frame asked for and each timer due when it starts, once.
  // One that an earlier one of the round cancelled does not run, and one
  // armed in the round waits for the next.
  function tick(within, round) {
    if (!capture.open) return;
    if (!capture.ticked) {
      capture.ticked = true;
      finishNeverDrawn();
    }
    var ts = nativeNow();
    var frames = idsAscending(rafHeld);
    var due = idsAscending(timers)
      .filter(function (id) {
        return timers[id].due <= ts + dueSlack;
      })
      .sort(function (a, b) {
        return timers[a].due - timers[b].due || a - b;
      });
    frames.forEach(function (id) {
      var e = rafHeld[id];
      if (!e) return;
      delete rafHeld[id];
      runHeld(e.cb, [ts]);
    });
    due.forEach(function (id) {
      var e = timers[id];
      if (!e) return;
      if (e.interval) {
        e.due = ts + e.delay;
      } else {
        delete timers[id];
        nativeClearTimeout(id);
      }
      runHeld(e.cb, e.args);
    });
    report(undefined, within, round);
  }

  // A state, as `cull` is: the host posts it again on every ready and when the
  // load is first on screen.
  function setCapture(open, drawn) {
    var opening = open && !capture.open;
    var closing = !open && capture.open;
    capture.open = open;
    capture.drawn = drawn;
    if (opening) {
      capture.ticked = false;
      cancelNativeFrames();
      overrideVisibility(true);
      finishNeverDrawn();
      gate();
    }
    if (closing) {
      overrideVisibility(false);
      gate();
      if (!paused) flushFrames();
    }
  }

  // Magnify zoom mode (spec 2607.0006), frozen-K per docs/designs/2608.0001:
  // the host posts exactly one root zoom per document load, in reply to ready.
  var pendingZoom = null;
  var ready = false;

  function applyZoom(z) {
    try {
      document.documentElement.style.zoom = z;
    } catch (e) {
      // ignore
    }
    if (typeof z === "number" && isFinite(z) && z > 0 && z !== 1) markLists();
  }

  // List markers (spec 2611.0019). Under a root zoom other than 1, WebKit
  // puts the first line of an item with an outside marker too far left, and
  // the marker further still. Where the shim can draw the same marker, it
  // marks the item and draws the marker with ::before. The author's computed
  // style is read before the item is marked, so a marker the author chose is
  // kept and an item never gets two.
  var markerTypes = [
    "disc", "circle", "square", "decimal", "decimal-leading-zero", "lower-roman", "upper-roman",
    "lower-alpha", "upper-alpha", "lower-latin", "upper-latin", "lower-greek",
  ];
  var markerGlyphs = { disc: '"\\2022"', circle: '"\\25E6"', square: '"\\25AA"' };
  var markerSheetAdopted = false;
  var markerWatch = null;

  function markerRules() {
    // A zero-width float, in flow: it scrolls and paints with its item, and
    // its content overflows to the left of the first line.
    var rules = [
      "li[data-tarmac-marker]{list-style-type:none!important}",
      ":where(li[data-tarmac-marker])::before{float:left;box-sizing:content-box;width:0;margin-left:-.5em;" +
        "padding-right:.5em;display:flex;justify-content:flex-end;white-space:nowrap;font-variant-numeric:tabular-nums}",
      // An empty item would not hold its float. Only an empty one: a clear
      // on any other would also clear an author's float before the list.
      ":where(li[data-tarmac-marker]:empty)::after{content:\"\";display:block;clear:left}",
    ];
    markerTypes.forEach(function (t) {
      var content = markerGlyphs[t] || "counter(list-item, " + t + ') "."';
      rules.push(':where(li[data-tarmac-marker="' + t + '"])::before{content:' + content + "}");
    });
    return rules.join("\n");
  }

  function markerType(li) {
    if (li.hasAttribute("data-tarmac-marker")) return null;
    var s = getComputedStyle(li);
    if (s.display !== "list-item" || s.listStylePosition !== "outside" || s.listStyleImage !== "none") return null;
    if (s.direction !== "ltr" || s.writingMode !== "horizontal-tb") return null;
    if (markerTypes.indexOf(s.listStyleType) < 0) return null;
    // The author's own ::before, ::after or ::marker content is theirs.
    if (getComputedStyle(li, "::marker").content !== "normal") return null;
    var unset = ["::before", "::after"].every(function (pseudo) {
      var content = getComputedStyle(li, pseudo).content;
      return content === "none" || content === "normal";
    });
    return unset ? s.listStyleType : null;
  }

  function markItems(items) {
    var picked = [];
    items.forEach(function (li) {
      var t = markerType(li);
      if (t) picked.push([li, t]);
    });
    if (!picked.length) return;
    if (!markerSheetAdopted) {
      adoptSheet(markerRules());
      markerSheetAdopted = true;
    }
    picked.forEach(function (p) {
      p[0].setAttribute("data-tarmac-marker", p[1]);
    });
    // An author !important rule that outranks the sheet keeps the native
    // marker; Tarmac's would be a second one. All reads come before any
    // removal, so the style is computed once.
    picked
      .filter(function (p) {
        return getComputedStyle(p[0]).listStyleType !== "none";
      })
      .forEach(function (p) {
        p[0].removeAttribute("data-tarmac-marker");
      });
  }

  // A container filled after it was added is in more than one record: each
  // item is read once, and only while it is still in the document.
  function addedItems(records) {
    var items = new Set();
    records.forEach(function (r) {
      Array.prototype.forEach.call(r.addedNodes, function (n) {
        if (n.nodeType !== 1 || !n.isConnected) return;
        if (n.localName === "li") items.add(n);
        n.querySelectorAll("li").forEach(function (li) {
          items.add(li);
        });
      });
    });
    return Array.from(items);
  }

  function markLists() {
    try {
      var able =
        typeof CSSStyleSheet === "function" &&
        typeof MutationObserver === "function" &&
        typeof getComputedStyle === "function" &&
        Array.isArray(document.adoptedStyleSheets) &&
        typeof document.querySelectorAll === "function";
      if (!able) return;
      if (!markerWatch) {
        markerWatch = new MutationObserver(function (records) {
          try {
            markItems(addedItems(records));
          } catch (e) {
            // ignore
          }
        });
        markerWatch.observe(document.documentElement, { childList: true, subtree: true });
      }
      markItems(Array.prototype.slice.call(document.querySelectorAll("li")));
    } catch (e) {
      // An item that is not marked keeps WebKit's own marker.
    }
  }

  function readMeta() {
    try {
      var el = document.querySelector('meta[name="tarmac-zoom"]');
      return el ? el.content || "" : null;
    } catch (e) {
      return null;
    }
  }

  function readData() {
    try {
      var el = document.querySelector('meta[name="tarmac-data"]');
      return (el && el.content) || null;
    } catch (e) {
      return null;
    }
  }

  // The host page carries no message over this many characters of JSON
  // (`lineCap` in card-host.js), and drops a longer `ready` whole: a name
  // that takes it over is left out, so a long name costs the card its data
  // and not its zoom, cull and fonts. Its `source` is not counted.
  var messageCap = 1000;

  function readyMessage() {
    var meta = readMeta();
    var named = readData();
    var message = { tarmac: "ready", meta: meta, data: named };
    var unnamed = { tarmac: "ready", meta: meta, data: null };
    if (named !== null && JSON.stringify(message).length > messageCap && JSON.stringify(unnamed).length <= messageCap) {
      relay("error", ["tarmac-data: the name is too long to be sent (" + named.length + " characters); no data is read"]);
      message = unnamed;
    }
    message.source = location.href;
    return message;
  }

  window.addEventListener("message", function (e) {
    try {
      // Only the host drives zoom, the cull, the scroll and the fonts: a nested
      // iframe or the card posting at its own window must not. Origin is never
      // asserted — this document is opaque-origin, so the host's origin string
      // is not stable.
      if (e.source !== window.parent) return;
      var d = e.data;
      if (!d) return;
      // A state, not a toggle — the host re-asserts it on every ready, and must
      // not have to know whether that is redundant. Anything but a real boolean
      // leaves the gate exactly where it was.
      if (d.tarmac === "cull") {
        if (typeof d.culled === "boolean") {
          culled = d.culled;
          gate();
        }
        return;
      }
      if (d.tarmac === "capture") {
        if (typeof d.open === "boolean" && typeof d.drawn === "boolean") setCapture(d.open, d.drawn);
        return;
      }
      if (d.tarmac === "tick") {
        tick(d.within, d.round);
        return;
      }
      if (d.tarmac === "preSnapshot") {
        if (capture.open) finishNeverDrawn();
        return;
      }
      if (d.tarmac === "ask") {
        if (capture.open && Number.isInteger(d.id)) report(d.id, d.within);
        return;
      }
      // Applied at once, even before the document is parsed: unlike the zoom
      // it waits for nothing, and it sets no timer a culled card would hold.
      if (d.tarmac === "fonts") {
        applyFonts(d.vars);
        return;
      }
      if (d.tarmac === "data") {
        deliver(d.text);
        return;
      }
      if (d.tarmac === "events") {
        dispatchEvents(d.texts);
        return;
      }
      // The scroll thumb is being dragged: the root goes where the host says,
      // at once. Nothing but a finite number is a position.
      if (d.tarmac === "scrollTo") {
        if (typeof d.y === "number" && isFinite(d.y)) {
          window.scrollTo({ left: window.scrollX, top: d.y, behavior: "instant" });
        }
        return;
      }
      if (d.tarmac !== "zoom") return;
      if (ready) applyZoom(d.z);
      else pendingZoom = d.z;
    } catch (err) {
      // ignore
    }
  });

  // Where the root is scrolled to, for the card's scroll thumb. Posted as the
  // event happens: no frame is asked for and no timer set, so a culled card
  // schedules nothing for it. In quirks mode there is no scrolling element before
  // the body exists, or while the body is itself scrollable, and there is nothing
  // to say.
  function postScroll() {
    try {
      var root = document.scrollingElement;
      if (!root) return;
      window.parent.postMessage(
        { tarmac: "scrolled", offset: window.scrollY, visible: root.clientHeight, total: root.scrollHeight },
        "*"
      );
    } catch (e) {
      // ignore
    }
  }

  // Captured: a nested scroller's event does not bubble, and is not the root's.
  document.addEventListener("scroll", function (e) {
    if (e.target === document) postScroll();
  }, true);
  window.addEventListener("resize", postScroll);
  // The root's size changes when the zoom lands and when content grows, with
  // no scroll to say so.
  if (typeof ResizeObserver === "function") {
    try {
      new ResizeObserver(postScroll).observe(document.documentElement);
    } catch (e) {
      // ignore
    }
  }

  // Publish the declaration, exactly once per document load. Nothing is
  // measured first: the macOS 26 floor decides zoom capability, so there is no
  // layout to wait for and a card loading inside a display:none board posts
  // here like any other (docs/designs/2608.0001, "Capability").
  function postReady() {
    if (ready) return;
    ready = true;
    // The host posts zoom in reply to ready, so pendingZoom is normally empty;
    // it catches a zoom aimed at a previous load that crosses a reload in
    // flight.
    if (pendingZoom !== null) applyZoom(pendingZoom);
    try {
      // The card draws the root's scroll position itself.
      document.documentElement.style.scrollbarWidth = "none";
      window.parent.postMessage(readyMessage(), "*");
    } catch (e) {
      // ignore
    }
  }

  document.addEventListener("DOMContentLoaded", postReady);

  // The end of this document's load (spec 2612.0002): its `load` event, when
  // its images are in or have failed, then its fonts. A capture settles on
  // it; `ready` comes at DOMContentLoaded, before either. The host page tags
  // it with the load whose document this is.
  window.addEventListener("load", function () {
    var fonts;
    try {
      fonts = document.fonts && document.fonts.ready;
    } catch (e) {
      fonts = undefined;
    }
    Promise.resolve(fonts).then(postLoaded, postLoaded);
  });

  function postLoaded() {
    try {
      window.parent.postMessage({ tarmac: "loaded", source: location.href }, "*");
    } catch (e) {
      // ignore
    }
  }
})();
