// The HTML card host page's script. It carries, and bounds the size of what
// it carries: what a message means is the app's to decide. Its own word to
// the app is that the card's document is on screen. It runs in the
// app's own content world, so the card's document has no handle on the
// message handler it posts to.
(function () {
  const card = document.getElementById("card");

  // The app keeps this many characters of a console line (`CardConsole`).
  // Receiving a message costs the app's main thread in proportion to its
  // size, and a card can send megabytes hundreds of times over: so what the
  // app would cut is cut here, before it crosses.
  const lineCap = 1000;

  // `text` up to its first `room` characters, never half of a surrogate
  // pair, and the length of what follows them. That length is the string's
  // own, in UTF-16 units: walking a megabyte to count it would cost the page
  // what the cut saves the app.
  function cut(text, room) {
    if (text.length <= room) return { head: text, kept: text.length, dropped: 0 };
    let end = 0;
    let kept = 0;
    while (kept < room && end < text.length) {
      end += text.codePointAt(end) > 0xffff ? 2 : 1;
      kept += 1;
    }
    return { head: text.slice(0, end), kept, dropped: text.length - end };
  }

  // A console entry's args as far as the first `lineCap` characters of the
  // line the app shows — each arg as text, a space between two — and the
  // count of the characters after them.
  function cutArgs(args) {
    const kept = [];
    let room = lineCap;
    let dropped = 0;
    for (const arg of args) {
      const text = typeof arg === "string" ? arg : JSON.stringify(arg) ?? String(arg);
      const part = cut(text, Math.max(room, 0));
      if (room > 0) kept.push(part.dropped === 0 ? arg : part.head);
      dropped += part.dropped + (room > 0 ? 0 : 1);
      room -= part.kept + 1;
    }
    return { args: kept, dropped };
  }

  function small(value) {
    const text = JSON.stringify(value);
    return text === undefined || text.length <= lineCap;
  }

  // What is posted to the app for `data`, or undefined for nothing: never
  // more than a console line's worth. A console entry is rebuilt, so the
  // count of what was cut is this page's and not the card's.
  function carried(data) {
    if (data === null || typeof data !== "object") return undefined;
    // This page's own word: a card cannot say that it is on screen.
    if (data.tarmac === "shown") return undefined;
    if (data.tarmac === "ready") return stamped(data);
    if (data.tarmac === "report" || data.tarmac === "loaded") return ofStartedLoad(data);
    if (data.tarmac !== "console" || !Array.isArray(data.args)) return small(data) ? data : undefined;
    if (!small(data.level)) return undefined;
    return { tarmac: "console", level: data.level, ...cutArgs(data.args) };
  }

  // The app keeps this page out of sight from the moment it gives the frame
  // a source until it is told that the document is on screen. Before
  // that there is white to see, while the document may be dark: this page
  // for a frame or two before it is first drawn, then the frame with no
  // document in it. `asked` is the app's number for the source the frame
  // was last given, `started` the last one whose document has started, and
  // `replaced` the sources the frame was given before this one whose
  // documents can still speak: every one since the current document last
  // said that it started.
  let asked = 0;
  let started = 0;
  let source = null;
  const replaced = new Set();
  // The load the next `ready` names, until one does (spec 2611.0002): only
  // the first `ready` of a load names its data file, and only this page can
  // say which load a `ready` is of.
  let stamp = null;
  // `owed`: the frame has not loaded since it was last given a source.
  // `stale`: a source was given while a load was owed, so the next frame
  // `load` can be the old document's, queued before it was replaced; a frame
  // `load` names no document.
  let owed = false;
  let stale = false;

  // Two frames, measured: the first is drawn with the document in it, and a
  // word posted in the second reaches the app after that drawing has. Told
  // at once, 4 opens of 5 still showed one white frame; one frame later, 2
  // of 5; two frames later, none of 15. A source that was replaced while its
  // frames were awaited is not told of: the app waits for the new one. The
  // app can know of a newer source than this page does, so the word names
  // its load and the app decides.
  function documentStarted() {
    if (started === asked) return;
    started = asked;
    stamp = asked;
    tellShown(asked);
  }

  function tellShown(load) {
    requestAnimationFrame(function () {
      requestAnimationFrame(function () {
        if (load === asked) webkit.messageHandlers.card.postMessage({ tarmac: "shown", load: load });
      });
    });
  }

  // What is served for a file that cannot be read carries no shim and says
  // nothing, so a frame that has loaded counts as started, and this page
  // says its `ready` and the end of its load (spec 2612.0002). A document
  // whose shim spoke says both itself; it stops its own load or not.
  //
  // A frame `load` that can be the old document's takes nothing: no start,
  // stamp, `ready` or `loaded`. It still shows the card, since it can be
  // the load of a document with no shim whose old one never loaded.
  card.addEventListener("load", function () {
    if (asked === 0) return;
    owed = false;
    if (stale) {
      stale = false;
      if (started !== asked) tellShown(asked);
      return;
    }
    if (started === asked) return;
    documentStarted();
    const load = stamp;
    stamp = null;
    webkit.messageHandlers.card.postMessage({ tarmac: "ready", meta: null, data: null, bare: true, load: load });
    webkit.messageHandlers.card.postMessage({ tarmac: "loaded", load: started });
  });

  // A document that the frame had before can still speak after the frame
  // was given the next one: its source is this load's no more.
  function ofThisLoad(from) {
    return !replaced.has(from);
  }

  // A `ready` with its `source` and any `load` of the card's taken off, and
  // the load's number when it is the first of the load. The document that
  // was replaced can still speak once the frame has loaded the next one, so
  // its source is refused the stamp as it is refused the start. The size is
  // measured first: a `ready` that is dropped leaves the stamp.
  function stamped(data) {
    const { source: from, load: _, ...ready } = data;
    if (!small(ready)) return undefined;
    if (stamp !== null && ofThisLoad(from)) {
      ready.load = stamp;
      stamp = null;
    }
    return ready;
  }

  // A capture's report, or the end of a load (spec 2612.0002), with the
  // number of the load whose document made it, as only this page can say:
  // the last one that started. A document being replaced speaks before the
  // next one starts, at the same address too, so it never names the new
  // load; a document that was replaced speaks for no load.
  function ofStartedLoad(data) {
    const { source: from, load: _, ...word } = data;
    if (started === 0 || !ofThisLoad(from) || !small(word)) return undefined;
    word.load = started;
    return word;
  }

  window.addEventListener("message", function (event) {
    // Only this card's own document is heard.
    if (event.source !== card.contentWindow) return;
    try {
      // The shim's first word is for this page alone.
      if (event.data !== null && typeof event.data === "object" && event.data.tarmac === "started") {
        if (!ofThisLoad(event.data.source)) return;
        documentStarted();
        // What came before this word was sent before it.
        if (event.data.source === source) replaced.clear();
        return;
      }
      const message = carried(event.data);
      if (message !== undefined) webkit.messageHandlers.card.postMessage(message);
    } catch (error) {
      // A payload that cannot be measured or carried is not a Tarmac message.
    }
  });

  window.tarmacCard = {
    load(src, number) {
      asked = number;
      stamp = null;
      stale = owed;
      owed = true;
      // The same address again: its start cannot be told from the old one's.
      if (source !== null) replaced.add(source);
      replaced.delete(src);
      source = src;
      card.src = src;
    },
    post(message) {
      card.contentWindow.postMessage(message, "*");
    },
    data(text) {
      card.contentWindow.postMessage({ tarmac: "data", text }, "*");
    },
    events(texts) {
      card.contentWindow.postMessage({ tarmac: "events", texts }, "*");
    },
    layout(width, height, scale) {
      card.style.width = width + "px";
      card.style.height = height + "px";
      card.style.transform = scale === 1 ? "" : "scale(" + scale + ")";
    },
    focus() {
      card.focus();
    },
  };
})();
