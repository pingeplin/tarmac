import JavaScriptCore
import XCTest

/// The markdown card's page script as it ships (`doc-render.js`, after
/// `marked.umd.js` and `doc-layout.js`), run in a `JSContext` with a
/// stand-in page: its render says when it is done, for a capture to settle
/// on (spec 2612.0002).
///
/// The stand-in's template parses only the `<img>` tags of the HTML it is
/// given, each attribute in double quotes: the images are what these tests
/// are about. `h.images` holds every image made, in order; `h.rectOf` gives
/// an image's box, and `h.view` the size of the view.
final class DocRenderScriptTests: XCTestCase {
    private static let page = """
        (function () {
          const images = [];
          const byId = {};
          class Element {
            constructor(localName) {
              this.localName = localName;
              this.attrs = {};
              this.children = [];
              this.listeners = {};
              this.style = { setProperty() {} };
              this.classList = { toggle() {}, add() {}, remove() {} };
              this.offsetHeight = 0;
              this.scrollTop = 0;
              this.clientHeight = 0;
              this.scrollHeight = 0;
              this.complete = false;
            }
            getAttribute(name) { return name in this.attrs ? this.attrs[name] : null; }
            setAttribute(name, value) { this.attrs[name] = String(value); }
            closest() { return null; }
            addEventListener(type, heard) { (this.listeners[type] ??= []).push(heard); }
            removeEventListener() {}
            fire(type) {
              this.complete = true;
              for (const heard of this.listeners[type] ?? []) heard({ type, target: this });
            }
            append(...children) { this.children.push(...children); }
            replaceChildren(...children) {
              this.children = children.flatMap((child) => (child.fragment ? child.children : [child]));
            }
            getBoundingClientRect() { return h.rectOf(this); }
            querySelectorAll(selector) {
              const match = /^(\\w+)(?:\\[([\\w-]+)\\])?$/.exec(selector);
              const all = [];
              const walk = (element) => element.children.forEach((child) => { all.push(child); walk(child); });
              walk(this);
              if (!match) return [];
              return all.filter((el) => el.localName === match[1] && (!match[2] || match[2] in el.attrs));
            }
          }
          class Document {
            getElementById(id) { return (byId[id] ??= new Element("div")); }
            createElement(localName) {
              const element = new Element(localName);
              if (localName !== "template") return element;
              element.content = new Element("#fragment");
              element.content.fragment = true;
              Object.defineProperty(element, "innerHTML", {
                set(html) {
                  for (const tag of html.matchAll(/<img\\b([^>]*)>/g)) {
                    const image = new Element("img");
                    for (const pair of tag[1].matchAll(/([\\w-]+)="([^"]*)"/g)) image.attrs[pair[1]] = pair[2];
                    images.push(image);
                    element.content.children.push(image);
                  }
                },
              });
              return element;
            }
            get activeElement() { return null; }
            addEventListener() {}
          }
          const quiet = { postMessage() {} };
          Object.assign(globalThis, {
            window: globalThis,
            Element,
            Document,
            document: new Document(),
            getComputedStyle: () => ({ getPropertyValue: () => "2" }),
            ResizeObserver: class { observe() {} },
            addEventListener() {},
            removeEventListener() {},
            requestAnimationFrame() { return 0; },
            cancelAnimationFrame() {},
            webkit: {
              messageHandlers: {
                docImages: { postMessage: (pairs) => Promise.resolve(pairs.map((pair) => pair[1])) },
                docSidebar: quiet, docScroll: quiet, docLink: quiet, docOverLink: quiet, docEditing: quiet,
              },
            },
          });
          document.documentElement = new Element("html");
          globalThis.innerWidth = 600;
          globalThis.innerHeight = 400;
          globalThis.h = {
            images,
            rectOf: () => ({ top: 0, bottom: 100, left: 0, right: 100 }),
            done: [],
          };
        })();
        """

    private func page() throws -> JSContext {
        let context = try XCTUnwrap(JSContext())
        context.exceptionHandler = { _, error in XCTFail("the script threw: \(String(describing: error))") }
        context.evaluateScript(Self.page)
        for script in ["marked.umd.js", "doc-layout.js", "doc-render.js"] {
            context.evaluateScript(try AppSource.text("Resources/Web/\(script)"))
        }
        return context
    }

    /// Renders `markdown` as the app's read `read`; what the render's
    /// promise gives lands in `h.done`.
    private func render(_ context: JSContext, _ markdown: String, read: Int) {
        context.setObject(markdown, forKeyedSubscript: "md" as NSString)
        context.evaluateScript("tarmacDoc.render(md, [], \(read)).then((done) => h.done.push(done))")
    }

    private func done(_ context: JSContext) -> [Any] {
        context.evaluateScript("h.done").toArray() ?? []
    }

    /// 2612.0002 "Markdown render done waits for images".
    func testMarkdownRenderDoneWaitsForImages() throws {
        let context = try page()
        render(context, "![a](a.png)\n\n![b](b.png)\n", read: 7)
        XCTAssertEqual(context.evaluateScript("h.images.length").toInt32(), 2)
        XCTAssertEqual(done(context).count, 0, "neither image is in")
        context.evaluateScript("h.images[0].fire('load')")
        XCTAssertEqual(done(context).count, 0, "one image is in")
        context.evaluateScript("h.images[1].fire('error')")
        XCTAssertEqual(done(context) as? [Int], [7], "both are in or failed, and it names its read")
    }

    /// 2612.0002 "Lazy image outside the view is not awaited".
    func testLazyImageOutsideTheViewIsNotAwaited() throws {
        let context = try page()
        context.evaluateScript(
            """
            h.rectOf = (image) => (image.attrs.src === "lazy.png"
              ? { top: 900, bottom: 1000, left: 0, right: 100 }
              : { top: 1100, bottom: 1200, left: 0, right: 100 });
            """)
        render(context, "<img src=\"lazy.png\" loading=\"lazy\">\n\n<img src=\"eager.png\">\n", read: 3)
        XCTAssertEqual(done(context).count, 0, "neither has loaded")
        context.evaluateScript("h.images[1].fire('load')")
        XCTAssertEqual(done(context) as? [Int], [3], "only the eager one, below the view too, is awaited")
    }

    /// A lazy image inside the view loads, and is awaited.
    func testALazyImageInTheViewIsAwaited() throws {
        let context = try page()
        render(context, "<img src=\"lazy.png\" loading=\"lazy\">\n", read: 4)
        XCTAssertEqual(done(context).count, 0)
        context.evaluateScript("h.images[0].fire('load')")
        XCTAssertEqual(done(context) as? [Int], [4])
    }

    /// A render that a later one replaced names no read: what is on the page
    /// is the later one's.
    func testARenderThatWasReplacedNamesNoRead() throws {
        let context = try page()
        render(context, "![a](a.png)\n", read: 1)
        render(context, "plain\n", read: 2)
        context.evaluateScript("h.images[0].fire('load')")
        let given = done(context)
        XCTAssertEqual(given.count, 2)
        XCTAssertEqual(given.first as? Int, 2, "the later render")
        XCTAssertTrue(given.last is NSNull, "the replaced render")
    }
}
