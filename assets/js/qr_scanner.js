// html5-qrcode is loaded via a standalone <script> tag in admin_root.html.heex
// so its UMD wrapper correctly sets window.Html5Qrcode in the global scope.
// Do NOT import it here — esbuild bundling breaks the UMD global assignment.

import { createScanOutbox } from "./scan_outbox";

const SCAN_COOLDOWN_MS = 3000;

// A scan this old when it is finally sent was waiting out an outage. The server
// reports its outcome through the banner instead of a result sheet, so it never
// pops over whoever is being scanned now.
const QUEUED_AFTER_MS = 10_000;
// No reply by now: assume the reply (or request) was lost and send it again.
// Safe because the server replays the original outcome for a known scan id.
const REPLY_TIMEOUT_MS = 8_000;
const RATE_LIMIT_BACKOFF_MS = 6_000;
// A scan that has been sent this many times without a reply is likely one the
// server cannot process; stop so it can't keep crashing the view.
const MAX_ATTEMPTS = 5;
// Don't flash "waiting" for ordinary round-trip latency.
const SLOW_AFTER_MS = 1500;
const SYNCED_FLASH_MS = 4000;
const TICK_MS = 1000;

function getHtml5Qrcode() {
  if (window.__Html5QrcodeLibrary__) {
    return window.__Html5QrcodeLibrary__.Html5Qrcode;
  }
  if (window.Html5Qrcode) {
    return window.Html5Qrcode;
  }
  return null;
}

export default {
  // True when a push would actually reach the server right now.
  connected() {
    if (this.isDestroyed || !this.el?.isConnected) return false;
    try {
      const view = this.__view();
      return !!view && view.isConnected();
    } catch (_) {
      return false;
    }
  },

  safePush(event, payload, onReply) {
    if (!this.connected()) return false;
    if (onReply) {
      this.pushEvent(event, payload, onReply);
    } else {
      this.pushEvent(event, payload);
    }
    return true;
  },

  mounted() {
    this.scanner = null;
    this.cooldown = false;
    this.cameraActive = false;
    this.cameraStarting = false;
    this.isDestroyed = false;
    this.stopRequested = false;

    this.log("hook mounted");

    // Register server-driven events (for future use / manual retries)
    this.handleEvent("start-camera", () => {
      this.log("received start-camera event from server");
      this.startCamera();
    });
    this.handleEvent("stop-camera", () => {
      this.log("received stop-camera event from server");
      this.stopCamera();
    });

    this.setupOutbox();

    // Auto-start: the hook element is only rendered during :scanning phase,
    // so mounting always means we should start the camera immediately.
    this.startCamera();
  },

  // Console only. This used to push every step to the server, which is a
  // round trip per log line on exactly the connections that can't afford it.
  // Failures that matter still reach the server through `camera_error`.
  log(message, extra) {
    console.log("[QrScanner]", message, extra || "");
  },

  // --- Outbox / connection state ---

  setupOutbox() {
    this.outbox = createScanOutbox(
      "ysc_scan_outbox:" + (this.el.dataset.sessionId || "unknown")
    );
    this.inflight = new Map(); // scan id -> time sent
    this.retryAfter = 0;
    this.reviews = []; // queued scans that need a human look
    this.syncedCount = 0;
    this.syncedUntil = 0;
    this.banner = this.el.querySelector("[data-sync-banner]");
    this.bannerText = this.el.querySelector("[data-sync-text]");
    this.bannerReview = this.el.querySelector("[data-sync-review]");
    this.bannerDismiss = this.el.querySelector("[data-sync-dismiss]");

    this.onDismiss = () => {
      this.reviews = [];
      this.renderBanner();
    };
    this.bannerDismiss?.addEventListener("click", this.onDismiss);

    this.onLinkChange = () => {
      this.renderBanner();
      this.flush();
    };
    window.addEventListener("online", this.onLinkChange);
    window.addEventListener("offline", this.onLinkChange);

    // Closing the tab with unsent scans would lose check-ins nobody has seen.
    this.onBeforeUnload = (event) => {
      if (this.outbox.size() > 0) {
        event.preventDefault();
        event.returnValue = "";
      }
    };
    window.addEventListener("beforeunload", this.onBeforeUnload);

    this.tickTimer = setInterval(() => this.tick(), TICK_MS);

    // Scans left from a reload, or from a connection that never came back.
    this.flush();
    this.renderBanner();
  },

  disconnected() {
    this.renderBanner();
  },

  reconnected() {
    // The server restarted this view; anything in flight got no reply.
    this.inflight.clear();
    this.flush();
    this.renderBanner();
  },

  tick() {
    this.flush();
    this.renderBanner();
  },

  enqueueScan(decodedText) {
    const entry = this.outbox.add(decodedText);

    if (!entry) {
      this.log("scan already waiting; ignoring repeat read");
      return;
    }

    if (!this.connected() && navigator.vibrate) {
      navigator.vibrate(120);
    }

    this.flush();
    this.renderBanner();
  },

  flush() {
    if (this.isDestroyed || !this.outbox || !this.connected()) return;
    if (Date.now() < this.retryAfter) return;

    for (const entry of this.outbox.all()) {
      const sentAt = this.inflight.get(entry.id);
      if (sentAt && Date.now() - sentAt < REPLY_TIMEOUT_MS) continue;

      if (this.outbox.recordAttempt(entry.id) > MAX_ATTEMPTS) {
        this.outbox.remove(entry.id);
        this.inflight.delete(entry.id);
        this.reviews.push("A scan could not be processed. Check that guest manually.");
        continue;
      }

      this.send(entry);
    }
  },

  send(entry) {
    const queued = Date.now() - entry.ts > QUEUED_AFTER_MS;
    this.inflight.set(entry.id, Date.now());

    const sent = this.safePush(
      "scan_result",
      { data: entry.data, scan_id: entry.id, queued },
      (reply) => this.onReply(entry, queued, reply)
    );

    if (!sent) this.inflight.delete(entry.id);
  },

  onReply(entry, queued, reply) {
    this.inflight.delete(entry.id);
    const outcome = reply && reply.outcome;

    if (outcome === "retry") {
      this.retryAfter = Date.now() + RATE_LIMIT_BACKOFF_MS;
      return;
    }

    this.outbox.remove(entry.id);

    if (!queued) {
      this.renderBanner();
      return;
    }

    if (outcome === "review") {
      this.reviews.push(reply.message || "A scan needs review.");
    } else {
      this.syncedCount += 1;
      this.syncedUntil = Date.now() + SYNCED_FLASH_MS;
    }
    this.renderBanner();
  },

  // One banner, four states: needs review, offline/waiting, just synced, hidden.
  renderBanner() {
    if (!this.banner) return;

    const pending = this.outbox.size();
    const oldest = this.outbox.all()[0];
    const slow = oldest && Date.now() - oldest.ts > SLOW_AFTER_MS;
    const linkUp = this.connected() && navigator.onLine !== false;

    let tone = null;
    let text = "";

    if (this.reviews.length > 0) {
      tone = "bg-red-600";
      text =
        this.reviews.length === 1
          ? "1 saved scan needs your attention"
          : this.reviews.length + " saved scans need your attention";
    } else if (pending > 0 && (!linkUp || slow)) {
      tone = "bg-amber-600";
      const noun = pending === 1 ? "scan" : "scans";
      text = linkUp
        ? "Waiting for server… " + pending + " " + noun + " pending"
        : "Offline. " + pending + " " + noun + " saved on this device and will sync automatically";
    } else if (!linkUp) {
      tone = "bg-amber-600";
      text = "Connection lost. New scans are saved on this device and will sync automatically";
    } else if (this.syncedCount > 0 && Date.now() < this.syncedUntil) {
      tone = "bg-emerald-600";
      text =
        "Synced " + this.syncedCount + (this.syncedCount === 1 ? " saved scan" : " saved scans");
    } else {
      this.syncedCount = 0;
    }

    const tones = ["bg-red-600", "bg-amber-600", "bg-emerald-600"];
    tones.forEach((t) => this.banner.classList.toggle(t, t === tone));
    this.banner.classList.toggle("hidden", tone === null);
    if (this.bannerText) this.bannerText.textContent = text;

    const hasReviews = this.reviews.length > 0;
    this.bannerDismiss?.classList.toggle("hidden", !hasReviews);
    if (this.bannerReview) {
      this.bannerReview.classList.toggle("hidden", !hasReviews);
      this.bannerReview.replaceChildren(
        ...this.reviews.map((message) => {
          const li = document.createElement("li");
          li.textContent = message;
          return li;
        })
      );
    }
  },

  async startCamera() {
    if (this.cameraActive || this.cameraStarting || this.isDestroyed) {
      return;
    }

    this.cameraStarting = true;

    this.log("startCamera called", {
      isSecureContext: window.isSecureContext,
      protocol: window.location.protocol,
      hasMediaDevices: !!navigator.mediaDevices,
      userAgent: navigator.userAgent,
    });

    // Check secure context — camera API requires HTTPS (or localhost)
    if (!window.isSecureContext) {
      const reason =
        "Camera requires a secure connection (HTTPS). " +
        "Current protocol: " + window.location.protocol;
      this.log("insecure context", { protocol: window.location.protocol });
      this.safePush("camera_error", { reason });
      this.cameraStarting = false;
      return;
    }

    // Check mediaDevices API availability
    if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
      const reason = "Camera API (mediaDevices) not available in this browser.";
      this.log("mediaDevices unavailable");
      this.safePush("camera_error", { reason });
      this.cameraStarting = false;
      return;
    }

    // Explicitly request camera permission first — this triggers the browser prompt
    this.log("requesting camera permission via getUserMedia");
    let permissionStream;
    try {
      permissionStream = await navigator.mediaDevices.getUserMedia({
        video: { facingMode: "environment" },
      });
      this.log("camera permission granted");
      // Stop the probe stream immediately; html5-qrcode will open its own
      permissionStream.getTracks().forEach((t) => t.stop());
    } catch (err) {
      const reason = "Camera permission denied or unavailable: " + err.message;
      this.log("camera permission error", {
        name: err.name,
        message: err.message,
      });
      this.safePush("camera_error", { reason });
      this.cameraStarting = false;
      return;
    }

    if (this.isDestroyed) {
      this.cameraStarting = false;
      return;
    }

    const readerEl = this.el.querySelector("[data-qr-reader]");
    if (!readerEl) {
      const reason = "QR reader DOM element not found.";
      this.log("reader element missing");
      this.safePush("camera_error", { reason });
      this.cameraStarting = false;
      return;
    }

    const Html5QrcodeClass = getHtml5Qrcode();
    if (!Html5QrcodeClass) {
      const reason =
        "html5-qrcode library did not load. " +
        "window.Html5Qrcode=" + typeof window.Html5Qrcode + ", " +
        "window.__Html5QrcodeLibrary__=" + typeof window.__Html5QrcodeLibrary__;
      this.log("library not found", {
        Html5Qrcode: typeof window.Html5Qrcode,
        __Html5QrcodeLibrary__: typeof window.__Html5QrcodeLibrary__,
      });
      this.safePush("camera_error", { reason });
      this.cameraStarting = false;
      return;
    }

    this.log("creating Html5Qrcode instance", { elementId: readerEl.id });
    this.scanner ??= new Html5QrcodeClass(readerEl.id);

    this.log("calling scanner.start()");
    this.scanner
      .start(
        { facingMode: "environment" },
        { fps: 10, qrbox: { width: 250, height: 250 }, aspectRatio: 1.0 },
        (decodedText) => {
          if (this.cooldown) return;
          this.cooldown = true;
          this.log("QR code decoded", { length: decodedText.length });
          this.enqueueScan(decodedText);
          setTimeout(() => {
            this.cooldown = false;
          }, SCAN_COOLDOWN_MS);
        },
        (_errorMessage) => {
          // Per-frame decode failures are normal; suppress to avoid noise
        }
      )
      .then(() => {
        if (this.isDestroyed || this.stopRequested) {
          this.stopRequested = false;
          return this.scanner?.stop().then(() => {
            this.cameraActive = false;
            this.scanner = null;
          });
        }
        this.cameraActive = true;
        this.log("camera started successfully");
        this.safePush("camera_started", {});
      })
      .catch((err) => {
        this.scanner = null;
        const reason = "Scanner start failed: " + err.toString();
        this.log("scanner.start() failed", {
          error: err.toString(),
          name: err.name,
        });
        this.safePush("camera_error", { reason });
      })
      .finally(() => {
        this.cameraStarting = false;
      });
  },

  stopCamera() {
    this.log("stopCamera called", { cameraActive: this.cameraActive, cameraStarting: this.cameraStarting });
    if (this.cameraStarting) {
      this.stopRequested = true;
      return;
    }
    if (this.scanner && this.cameraActive) {
      this.scanner
        .stop()
        .then(() => {
          this.cameraActive = false;
          this.scanner = null;
          this.log("camera stopped");
        })
        .catch((err) => {
          this.log("stopCamera error", { error: err.toString() });
        });
    }
  },

  destroyed() {
    this.isDestroyed = true;
    this.log("hook destroyed");

    clearInterval(this.tickTimer);
    window.removeEventListener("online", this.onLinkChange);
    window.removeEventListener("offline", this.onLinkChange);
    window.removeEventListener("beforeunload", this.onBeforeUnload);
    this.bannerDismiss?.removeEventListener("click", this.onDismiss);

    this.stopCamera();
  },
};
