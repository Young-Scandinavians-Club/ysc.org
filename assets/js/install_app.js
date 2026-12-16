// "Install app" entry in the account menu. The item is hidden unless the
// browser can install, and then shows one of:
//
//   button  a regular menu button, wired to whichever install route exists:
//           - Web Install API (`navigator.install()`, Chromium 158+ desktop).
//             We call it from our own button rather than using the
//             browser-drawn `<install>` element, which Chrome restricts so
//             heavily (fixed look, width and alignment) that it cannot match
//             the other menu items.
//           - `beforeinstallprompt` (Chrome/Edge/Samsung Internet on Android).
//   ios     iOS/iPadOS have no install API, so show Share → Add to Home Screen.

// `beforeinstallprompt` usually fires before LiveView mounts the hook, so
// capture it as soon as this module loads and share it via a module variable.
let deferredPrompt = null;
// `navigator.install` stays a function after an install, so remember it here.
let installed = false;
const listeners = new Set();

const notify = () => listeners.forEach((fn) => fn());

if (typeof window !== "undefined") {
    window.addEventListener("beforeinstallprompt", (event) => {
        event.preventDefault();
        deferredPrompt = event;
        notify();
    });

    window.addEventListener("appinstalled", () => {
        installed = true;
        deferredPrompt = null;
        notify();
    });
}

const standalone = () =>
    window.matchMedia("(display-mode: standalone)").matches ||
    window.navigator.standalone === true;

const ios = () =>
    /iPad|iPhone|iPod/.test(navigator.userAgent) ||
    // iPadOS reports itself as a Mac but has a touch screen.
    (navigator.platform === "MacIntel" && navigator.maxTouchPoints > 1);

const currentMode = () => {
    if (standalone() || installed) return null;
    if (typeof navigator.install === "function") return "button";
    if (deferredPrompt) return "button";
    if (ios()) return "ios";
    return null;
};

const install = async () => {
    if (typeof navigator.install === "function") {
        try {
            await navigator.install();
            installed = true;
        } catch (error) {
            // AbortError: the user dismissed the prompt or the browser said no.
            if (error?.name !== "AbortError") console.warn("Install failed", error);
        }
    } else if (deferredPrompt) {
        // A deferred prompt can only be used once.
        const prompt = deferredPrompt;
        deferredPrompt = null;
        await prompt.prompt();
    }

    notify();
};

export default {
    mounted() {
        this.sync = () => this.render();
        listeners.add(this.sync);

        this.button = this.el.querySelector('[data-install-mode="button"]');
        this.onClick = () => install();
        this.button?.addEventListener("click", this.onClick);

        this.render();
    },

    updated() {
        this.render();
    },

    destroyed() {
        listeners.delete(this.sync);
        this.button?.removeEventListener("click", this.onClick);
    },

    render() {
        const mode = currentMode();

        this.el.querySelectorAll("[data-install-mode]").forEach((node) => {
            node.hidden = node.dataset.installMode !== mode;
        });

        this.el.hidden = mode === null;
    },
};
