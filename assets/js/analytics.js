// First-party, cookieless page view counting (see Ysc.Analytics).
// The server renders this hook's element only on pages it counts. Nothing is
// written to cookies or browser storage; the view id lives in memory.

const SCROLL_DEPTHS = [25, 50, 75, 100];
// Wait for a live navigation to finish scrolling to the top before measuring,
// so the previous page's scroll position is not credited to this one.
const SETTLE_MS = 800;
const THROTTLE_MS = 400;

// True until the first view of this document has been reported. Only that
// view can be where the visitor arrived from somewhere else.
let firstViewPending = true;

function viewId() {
  if (window.crypto.randomUUID) return window.crypto.randomUUID();

  return "10000000-1000-4000-8000-100000000000".replace(/[018]/g, (c) =>
    (
      Number(c) ^
      (window.crypto.getRandomValues(new Uint8Array(1))[0] &
        (15 >> (Number(c) / 4)))
    ).toString(16),
  );
}

const Analytics = {
  mounted() {
    this.id = viewId();
    this.depth = 0;
    this.sections = new Set();

    const entry = firstViewPending;
    firstViewPending = false;

    this.pushEvent("analytics:view", {
      id: this.id,
      entry,
      referrer: entry ? document.referrer : "",
    });

    this.onScroll = () => {
      if (this.throttle) return;

      this.throttle = setTimeout(() => {
        this.throttle = null;
        this.measure();
      }, THROTTLE_MS);
    };

    this.settle = setTimeout(() => {
      window.addEventListener("scroll", this.onScroll, { passive: true });
      this.measure();
    }, SETTLE_MS);
  },

  measure() {
    const height = document.documentElement.scrollHeight;
    const reached = ((window.scrollY + window.innerHeight) / height) * 100;
    // The deepest step passed; 99% counts as the bottom.
    const depth = SCROLL_DEPTHS.filter((step) => reached >= step - 1).pop() || 0;

    let changed = depth > this.depth;
    this.depth = Math.max(depth, this.depth);

    // A section is seen once its top is well inside the viewport. Looked up
    // each time because some sections load after the page does.
    document.querySelectorAll("[data-analytics-section]").forEach((el) => {
      const name = el.dataset.analyticsSection;

      const rect = el.getBoundingClientRect();

      // Seen: its top is well inside the viewport and it is not wholly above
      // it, so sections skipped by dragging the scrollbar do not count.
      if (
        !this.sections.has(name) &&
        rect.top < window.innerHeight * 0.7 &&
        rect.bottom > 0
      ) {
        this.sections.add(name);
        changed = true;
      }
    });

    if (changed) this.pushProgress();
  },

  pushProgress() {
    this.pushEvent("analytics:progress", {
      id: this.id,
      scroll: this.depth,
      sections: [...this.sections],
    });
  },

  // Progress made while the socket was down was dropped. It is cumulative, so
  // one push restores it. The view itself is not reported again.
  reconnected() {
    if (this.depth > 0 || this.sections.size > 0) this.pushProgress();
  },

  destroyed() {
    clearTimeout(this.settle);
    clearTimeout(this.throttle);
    window.removeEventListener("scroll", this.onScroll);
  },
};

export default Analytics;
