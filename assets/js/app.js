// If you want to use Phoenix channels, run `mix help phx.gen.channel`
// to get started and then uncomment the line below.
// import "./user_socket.js"

// You can include dependencies in two ways.
//
// The simplest option is to put them in assets/vendor and
// import them using relative paths:
//
//     import "../vendor/some-package.js"
//
// Alternatively, you can `npm install some-package --prefix assets` and import
// them using a path starting with the package name:
//
//     import "some-package"
//

// Sentry is loaded via a script tag in root.html.heex to ensure window.Sentry is available
// before this bundle executes. See priv/static/assets/sentry.min.js

// Include phoenix_html to handle method=PUT/DELETE in forms and buttons.
import "phoenix_html";
// Establish Phoenix Socket and LiveView configuration.
import { Socket } from "phoenix";
import { LiveSocket } from "phoenix_live_view";
import topbar from "../vendor/topbar";
import "../vendor/add-to-calendar-button@3.js";
import LivePhone from "./live_phone";
import { WaiverScrollGate, SignaturePad } from "./waiver_signing";
import StickyNavbar, { syncNavHeight } from "./sticky_navbar";
import { releaseStaleBodyScrollLock, shouldReleaseScrollLockOnNavigation } from "./body_scroll_lock";
import Uploaders from "./uploaders";
import BlurHashCanvas from "./blur_hash_canvas";
import BlurHashImage from "./blur_hash_image";
import DaterangeHover from "./daterange-hover";
import RadarMap from "./radar";
import RadarLocationAutocomplete from "./radar_location_autocomplete";
import MoneyInput from "./money_input";
import Turnstile from "./phoenix_turnstile";
import StripeInput from "./stripe_payment";
import StripeElements from "./stripe_elements";
import Countdown from "./countdown";
import GLightboxHook from "./glightbox_hook";
import ClipboardCopy from "./clipboard_copy";
import SaunaTileGrid from "./sauna_tile_grid";
import ProductLightbox from "./product_lightbox";
import ShopTile from "./shop_tile";
import CartPeekHover from "./cart_peek_hover";
import CartDockReveal from "./cart_dock_reveal";
import LocalTime from "./local_time";
import ResendTimer from "./resend_timer";
import BackToTop from "./back_to_top";
import Confetti from "./confetti";
import AutoConsumeUpload from "./auto_consume_upload";
import ImageCarouselAutoplay from "./image_carousel_autoplay";
import ReadingProgress from "./reading_progress";
import TimelineFilter from "./timeline_filter";
import ReceiptLightbox from "./receipt_lightbox";
import ScrollToSection from "./scroll_to_section";
import PasskeyAuth from "./passkey_auth";
import ConfirmCloseModal from "./confirm_close_modal";
import FooterRotator from "./footer_rotator";
import HeroVideoControls from "./hero_video_controls";
import HeroFlagGrid from "./hero_flag_grid";
import SnowFall from "./snow_fall";
import AdminFloatingButton from "./admin_floating_button";
import AutoResizeIframe from "./auto_resize_iframe";
import AutoResizeTextarea from "./auto_resize_textarea";
import AgendaTracksScroller from "./agenda_tracks_scroller";
import TicketSlider from "./ticket_slider";
import TicketCheckout from "./ticket_checkout";
import WalletPlatform, { detectWalletPlatform } from "./wallet_platform";
import AvatarCropper from "./avatar_cropper";
import { createLiveToastHook } from "../vendor/live_toast.esm.js";
import { ToastFlashBridge } from "./toast_flash_bridge";
import InteractScrollbar from "./interact_scrollbar";
import AccountNavScroll from "./account_nav_scroll";
import InstallApp from "./install_app";
import "./open_details_anchor";
import OtpInput from "./otp_input";
import StopClick from "./stop_click";
import Analytics from "./analytics";
import DisableOnSubmit from "./disable_on_submit";
import { holdEarlySubmits, keepEarlyInput } from "./early_form_input";
import MembershipApplicationForm from "./membership_application_form";
import ExpenseReceiptKeys from "./expense_receipt_keys";
import MediaLoadState from "./media_load_state";
import SwipeSheet from "./swipe_sheet";
import ModalSheet from "./modal_sheet";
import UnsavedChangesGuard from "./unsaved_changes_guard";
import "./modal_origin";

// Duration (ms) and max toasts per LiveToast docs: https://hexdocs.pm/live_toast/readme.html
const TOAST_DURATION_MS = 6000;
const MAX_TOAST_ITEMS = 3;

let Hooks = {
    StickyNavbar,
    BlurHashCanvas,
    BlurHashImage,
    DaterangeHover,
    RadarMap,
    RadarLocationAutocomplete,
    MoneyInput,
    Turnstile,
    StripeInput,
    StripeElements,
    Countdown,
    GLightboxHook,
    ProductLightbox,
    ShopTile,
    CartPeekHover,
    CartDockReveal,
    LocalTime,
    ResendTimer,
    BackToTop,
    Confetti,
    AutoConsumeUpload,
    ImageCarouselAutoplay,
    ReadingProgress,
    TimelineFilter,
    ReceiptLightbox,
    ScrollToSection,
    PasskeyAuth,
    ConfirmCloseModal,
    FooterRotator,
    HeroVideoControls,
    HeroFlagGrid,
    SnowFall,
    AdminFloatingButton,
    AutoResizeIframe,
    AutoResizeTextarea,
    AgendaTracksScroller,
    TicketSlider,
    TicketCheckout,
    WalletPlatform,
    AvatarCropper,
    InteractScrollbar,
    AccountNavScroll,
    InstallApp,
    OtpInput,
    StopClick,
    DisableOnSubmit,
    MembershipApplicationForm,
    ExpenseReceiptKeys,
    MediaLoadState,
    SwipeSheet,
    ModalSheet,
    UnsavedChangesGuard,
    LiveToast: createLiveToastHook(TOAST_DURATION_MS, MAX_TOAST_ITEMS),
    ToastFlashBridge,
    WaiverScrollGate,
    SignaturePad,
    SaunaTileGrid,
};
Hooks.LivePhone = LivePhone;
Hooks.Analytics = Analytics;

// Merge any admin-only hooks registered by admin.js (loaded before this bundle on admin pages)
Object.assign(Hooks, window.__adminHooks || {});

// Helper function to wait for Sentry to be available with retries
async function waitForSentry(maxAttempts = 5, delayMs = 50) {
    for (let attempt = 1; attempt <= maxAttempts; attempt++) {
        if (window.Sentry) return true;
        if (attempt < maxAttempts) {
            await new Promise(resolve => setTimeout(resolve, delayMs));
        }
    }
    console.warn("waitForSentry: Sentry not found after", maxAttempts, "attempts — error monitoring disabled");
    return false;
}

// Initialize Sentry for JavaScript error monitoring
// This must happen before LiveSocket is created to capture all errors
// The Sentry bundle exposes a global window.Sentry object
waitForSentry().then((available) => {
    if (available) {
        // Build integrations array - only include available integrations
        const integrations = [];

        // Add BrowserTracing if available (Performance Bundle includes this)
        if (typeof window.Sentry.browserTracingIntegration === 'function') {
            integrations.push(window.Sentry.browserTracingIntegration({
                // Track LiveView navigation as transactions
                tracePropagationTargets: ["localhost", /^\//],
            }));
        }

        window.Sentry.init({
            dsn: "https://9f1197d8becaf697a4ca018daa8c88b5@o4510359659216896.ingest.us.sentry.io/4510359660396544",
            environment: document.documentElement.dataset.appEnv || "production",
            integrations: integrations,
            // Performance Monitoring - capture 10% of transactions
            tracesSampleRate: 0.1,
            // Discoverable-credential unsupported on some Chrome/platform setups (WebAuthn)
            ignoreErrors: [
                /Resident credentials or empty 'allowCredentials' lists are not supported/,
                // Thrown by browser extensions (Safari/Chrome) injected into the page, not by our code
                /Invalid call to runtime\.sendMessage\(\)\. Tab not found/,
                // JS-to-native bridge rejections from injected scripts (Sentry's
                // default list only covers MethodName:simulateEvent)
                /^Non-Error promise rejection captured with value: Object Not Found Matching Id:\d+, MethodName:[^,]+, ParamCount:\d+$/,
                // html5-qrcode throws a bare string from the <video> `abort` handler whenever
                // the scanner is torn down (stop() clears srcObject / the hook element is
                // removed on navigation). The camera already stopped cleanly; `onerror` is
                // deliberately not ignored since that signals a real playback failure.
                /RenderedCameraImpl video surface onabort\(\) called/,
            ],
            denyUrls: [
                /^safari-(web-)?extension:\/\//i,
                // WebKit masks Safari Web Extension / WKUserScript URLs in stack traces
                /^webkit-masked-url:\/\//i,
                /^chrome-extension:\/\//i,
                /^moz-extension:\/\//i,
            ],
            beforeSend(event) {
                if (
                    isExpectedWebAuthnOrVideoNotAllowed(event) ||
                    isInjectedScriptStackOverflow(event)
                ) {
                    return null;
                }
                return event;
            },
        });

        // Set user context if user is logged in
        if (window.currentUser) {
            window.Sentry.setUser({
                id: window.currentUser.id,
                email: window.currentUser.email,
                role: window.currentUser.role,
                state: window.currentUser.state,
            });
        } else {
            // Clear user context for anonymous users
            window.Sentry.setUser(null);
        }

    } else {
        console.warn("Sentry failed to load after multiple attempts - error monitoring will be disabled");
    }
});

// Ignore NotAllowedError only when it comes from WebAuthn or media playback — keep
// other permission denials (geolocation, notifications, clipboard, etc.) visible.
function isExpectedWebAuthnOrVideoNotAllowed(event) {
    const exceptions = event?.exception?.values || [];

    return exceptions.some((ex) => {
        const type = ex.type || "";
        const value = ex.value || "";
        const isNotAllowed =
            type === "NotAllowedError" ||
            value.startsWith("NotAllowedError") ||
            /not allowed by the user agent or the platform/i.test(value);

        if (!isNotAllowed) return false;

        const frames = ex.stacktrace?.frames || [];
        return frames.some((frame) => {
            const haystack = `${frame.function || ""} ${frame.filename || ""} ${frame.abs_path || ""}`;
            return /(?:^|\W)play(?:\W|$)|HTMLVideoElement|hero_video|passkey|credentials\.(?:get|create)|WebAuthn|PublicKeyCredential/i.test(
                haystack
            );
        });
    });
}

// The Google app's iOS in-app browser injects a hit-testing script that recurses
// until the stack overflows. The message is generic, so match on its frames.
function isInjectedScriptStackOverflow(event) {
    const exceptions = event?.exception?.values || [];

    return exceptions.length === 1 && exceptions.some((ex) => {
        if (!/Maximum call stack size exceeded/i.test(ex.value || "")) return false;

        const frames = ex.stacktrace?.frames || [];
        return frames.some((frame) =>
            /^(?:findTopmostVisibleElement|isOpaqueElement)$/.test(frame.function || "")
        );
    });
}

let csrfToken = document
    .querySelector("meta[name='csrf-token']")
    .getAttribute("content");

let liveSocket = new LiveSocket("/live", Socket, {
    params: () => ({
        _csrf_token: csrfToken,
        locale: Intl.NumberFormat().resolvedOptions().locale,
        timezone: Intl.DateTimeFormat().resolvedOptions().timeZone,
        timezone_offset: -(new Date().getTimezoneOffset() / 60),
        sidebar_collapsed: localStorage.getItem("admin-sidebar-collapsed") === "true",
        // Cached wallet platform so the server knows the correct value from the
        // very first connected render (eliminates layout shifts on return visits).
        // Each step (localStorage read, live detection) is isolated in its own
        // try/catch so neither can propagate an exception that aborts LiveSocket.
        wallet_platform: (() => {
            try {
                const cached = localStorage.getItem("wallet_platform");
                if (cached) return cached;
            } catch (_) {}
            try {
                return detectWalletPlatform();
            } catch (_) {
                return "both";
            }
        })(),
    }),
    hooks: Hooks,
    uploaders: Uploaders,
    dom: { onBeforeElUpdated: keepEarlyInput },
    // Delay before showing "Attempting to reconnect" so short connection blips don't flash the message.
    // If the socket reconnects within this window, the message is never shown and the timer is cleared.
    disconnectedTimeout: 1000,
});

window.addEventListener("phx:live_reload:attached", ({ detail: reloader }) => {
    // Enable server log streaming to client.
    // Disable with reloader.disableServerLogs()
    reloader.enableServerLogs();
    window.liveReloader = reloader;
});

// Disable browser's automatic scroll restoration for better control
if ('scrollRestoration' in history) {
    history.scrollRestoration = 'manual';
}

function maybeReleaseStaleBodyScrollLock(detail) {
    if (shouldReleaseScrollLockOnNavigation(detail)) {
        releaseStaleBodyScrollLock();
    }
}

// Show progress bar on live navigation and form submits
topbar.config({ barColors: { 0: "#29d" }, shadowColor: "rgba(0, 0, 0, .3)" });
window.addEventListener("phx:page-loading-start", (_info) => topbar.show(300));
window.addEventListener("phx:page-loading-stop", (event) => {
    topbar.hide();
    maybeReleaseStaleBodyScrollLock(event.detail);
});
window.addEventListener("phx:navigate", (event) => {
    maybeReleaseStaleBodyScrollLock(event.detail);
});

// Handle custom events from LiveView
window.addEventListener("phx:scroll-to-top", () => {
    setTimeout(() => {
        window.scrollTo({ top: 0, behavior: "smooth" });
    }, 100);
});

window.addEventListener("phx:scroll-to-element", (e) => {
    setTimeout(() => {
        const element = document.getElementById(e.detail.id);
        if (!element) return;
        const headerOffset = 100;
        const top =
            element.getBoundingClientRect().top + window.pageYOffset - headerOffset;
        window.scrollTo({ top, behavior: "smooth" });
    }, 100);
});

window.addEventListener("phx:focus-first-input", (e) => {
    setTimeout(() => {
        const container = document.getElementById(e.detail.id);
        if (!container) return;
        const input = container.querySelector(
            'input:not([type="hidden"]):not([type="checkbox"]), select, textarea'
        );
        if (input) input.focus();
    }, 150);
});

// Measure navbar before LiveView connects so the spacer matches on first paint.
syncNavHeight();
if (document.fonts?.ready) {
    document.fonts.ready.then(syncNavHeight);
}

holdEarlySubmits(liveSocket);

// connect if there are any LiveViews on the page
liveSocket.connect();

// Mobile browsers suspend JS timers (including the LiveView heartbeat) while a
// tab or app is backgrounded. After a long suspension the WebSocket is often
// dead server-side while the client's `readyState` still reports "open" (the
// close/error event was never delivered), so Phoenix's heartbeat/backoff timers
// can take up to a minute to notice — or, on iOS Safari, never do.
//
// Earlier attempts here (#1104, #1114) over-corrected: #1114 dropped the
// `isConnected()` guard entirely and forced `liveSocket.disconnect(() =>
// liveSocket.connect())` on every return-to-tab after 3s hidden. On desktop the
// socket is genuinely still alive on return, so that tears down a healthy
// connection AND races LiveView's channel machinery: `disconnect()`'s callback
// fires `connect()` before teardown settles, the main channel never transitions
// to "errored" so it never rejoins, and the client keeps pushing events to a
// `lv:` topic the server already dropped → every click fails with
// "unmatched topic" while the page still looks connected. It also leaks a second
// live WebSocket per tab switch.
//
// Instead: only reconnect when the connection is actually gone. If the raw
// socket still claims to be open, verify it with a heartbeat round-trip before
// doing anything — this is the only reliable way to catch the "readyState lies"
// case without punishing the common healthy-socket case. When we do reconnect,
// call disconnect() and connect() on separate ticks so the channels move to
// "errored" and rejoin cleanly, and the old socket finishes closing before the
// new one opens (no double socket).
//
// Chrome 149+ (and installed PWAs) can skip `visibilitychange` after a freeze;
// the Page Lifecycle `resume` event still fires, so it's wired to the same path.
const STALE_AFTER_HIDDEN_MS = 12000;
const LIVENESS_PROBE_TIMEOUT_MS = 5000;
let hiddenAt = null;
let probingLiveness = false;

function markPageHidden() {
    if (hiddenAt === null) {
        hiddenAt = Date.now();
    }
}

function forceReconnect() {
    // Not disconnect(() => connect()): connect() must run on a later tick so the
    // old socket finishes closing and the LiveView channels settle into
    // "errored" (from which they rejoin on the next socket open).
    liveSocket.disconnect();
    setTimeout(() => liveSocket.connect(), 100);
}

function verifyConnectionAfterHidden() {
    const hiddenFor = hiddenAt === null ? 0 : Date.now() - hiddenAt;
    hiddenAt = null;

    if (hiddenFor < STALE_AFTER_HIDDEN_MS || probingLiveness) {
        return;
    }

    const socket = liveSocket.getSocket();

    if (!socket.isConnected()) {
        forceReconnect();
        return;
    }

    // Socket claims to be open — confirm with a heartbeat before trusting it.
    probingLiveness = true;
    let gotReply = false;
    let msgRef = null;

    try {
        msgRef = socket.onMessage(({ topic, event }) => {
            if (topic === "phoenix" && event === "phx_reply") {
                gotReply = true;
            }
        });
        socket.push({
            topic: "phoenix",
            event: "heartbeat",
            payload: {},
            ref: socket.makeRef(),
        });
    } catch (_) {
        // Couldn't even send — treat as dead.
    }

    setTimeout(() => {
        try {
            if (msgRef !== null) socket.off([msgRef]);
        } catch (_) {}
        probingLiveness = false;
        if (!gotReply) {
            forceReconnect();
        }
    }, LIVENESS_PROBE_TIMEOUT_MS);
}

document.addEventListener("visibilitychange", () => {
    if (document.visibilityState === "hidden") {
        markPageHidden();
        return;
    }

    verifyConnectionAfterHidden();
});

document.addEventListener("freeze", markPageHidden);
document.addEventListener("resume", verifyConnectionAfterHidden);

// Handle map toggle text updates
window.addEventListener("phx:toggle-map-text", () => {
    const buttonText = document.getElementById("map-button-text");
    const mapElement = document.getElementById("event-map");

    if (buttonText && mapElement) {
        if (!mapElement.classList.contains("hidden")) {
            buttonText.textContent = "Show Map";
        } else {
            buttonText.textContent = "Hide Map";
        }
    }
});

// Handle CSV download
window.addEventListener("phx:download-csv", (e) => {
    const { content, filename } = e.detail;

    // Decode base64 content
    const binaryString = atob(content);
    const bytes = new Uint8Array(binaryString.length);
    for (let i = 0; i < binaryString.length; i++) {
        bytes[i] = binaryString.charCodeAt(i);
    }

    // Create blob and download
    const blob = new Blob([bytes], { type: "text/csv;charset=utf-8;" });
    const url = window.URL.createObjectURL(blob);
    const link = document.createElement("a");
    link.href = url;
    link.download = filename;
    document.body.appendChild(link);
    link.click();
    document.body.removeChild(link);
    window.URL.revokeObjectURL(url);
});

// Handle ticket availability updates animation
window.addEventListener("phx:animate-availability-update", () => {
    // Find all tier availability elements and add animation class
    const availabilityElements = document.querySelectorAll('[id^="tier-availability-"]');
    availabilityElements.forEach((el) => {
        // Remove the class first to reset animation
        el.classList.remove("availability-updated");
        // Force reflow to ensure the class removal is processed
        void el.offsetWidth;
        // Add the class to trigger animation
        el.classList.add("availability-updated");
        // Remove the class after animation completes
        setTimeout(() => {
            el.classList.remove("availability-updated");
        }, 600);
    });
});

// Handle password visibility toggle
document.addEventListener("click", (event) => {
    if (event.target.closest(".password-toggle-btn")) {
        const button = event.target.closest(".password-toggle-btn");
        const targetId = button.getAttribute("data-target");
        const input = document.querySelector(targetId);
        const icon = button.querySelector('.h-5.w-5');

        if (input && icon) {
            if (input.type === "password") {
                input.type = "text";
                icon.classList.remove("hero-eye-solid");
                icon.classList.add("hero-eye-slash-solid");
                button.setAttribute("aria-label", "Hide password");
                button.setAttribute("aria-pressed", "true");
            } else {
                input.type = "password";
                icon.classList.remove("hero-eye-slash-solid");
                icon.classList.add("hero-eye-solid");
                button.setAttribute("aria-label", "Show password");
                button.setAttribute("aria-pressed", "false");
            }
        }
    }
});

// Handle print-page event for PDF download (optional detail.title for the saved PDF name)
window.addEventListener("phx:print-page", (event) => {
    const title = event.detail?.title;

    if (!title) {
        window.print();
        return;
    }

    const previousTitle = document.title;
    document.title = title;

    const restoreTitle = () => {
        document.title = previousTitle;
        window.removeEventListener("afterprint", restoreTitle);
    };

    window.addEventListener("afterprint", restoreTitle);
    window.print();
});

// Handle copy to clipboard for Report ID
document.addEventListener("click", (event) => {
    if (event.target.closest('[phx-click="copy-report-id"]')) {
        const button = event.target.closest('[phx-click="copy-report-id"]');
        const reportId = button.getAttribute('phx-value-id');
        if (reportId) {
            navigator.clipboard.writeText(reportId).then(() => {
                // Flash message will be shown by LiveView
            }).catch((err) => {
                console.error('Failed to copy:', err);
            });
        }
    }
});

// Click-to-copy for elements with data-brand-copy (swatches and the email signature
// on /brand). Reuses the ClipboardCopy helper, which falls back to execCommand
// when navigator.clipboard is unavailable (plain HTTP). An optional
// [data-brand-copy-label] child shows "Copied" or "Copy failed", then restores its
// original text; repeated clicks restart the timer.
const copyLabelTimers = new WeakMap();

function flashCopyLabel(label, message) {
    if (!label) return;
    if (label.dataset.original === undefined) label.dataset.original = label.textContent;

    label.textContent = message;
    window.clearTimeout(copyLabelTimers.get(label));
    copyLabelTimers.set(label, window.setTimeout(() => {
        label.textContent = label.dataset.original;
    }, 1500));
}

document.addEventListener("click", (event) => {
    const el = event.target.closest("[data-brand-copy]");
    if (!el) return;

    const label = el.querySelector("[data-brand-copy-label]");
    ClipboardCopy.copyText.call(ClipboardCopy, el.getAttribute("data-brand-copy"))
        .then(() => flashCopyLabel(label, "Copied"))
        .catch((err) => {
            console.error("Failed to copy:", err);
            flashCopyLabel(label, "Copy failed");
        });
});

// expose liveSocket on window for web console debug logs and latency simulation:
// >> liveSocket.enableDebug()
// >> liveSocket.enableLatencySim(1000)  // enabled for duration of browser session
// >> liveSocket.disableLatencySim()
window.liveSocket = liveSocket;