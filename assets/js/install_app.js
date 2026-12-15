// "Install app" entry in the account menu. Exactly one mode is shown, picked
// by what the browser supports; otherwise the whole item stays hidden:
//
//   native  Web Install API (`navigator.install`, Chromium 158+ desktop): the
//           browser-drawn `<install>` button. Hide the entry for the rest of
//           this page session after `appinstalled` (the API can still offer
//           "open" for an already-installed app).
//   prompt  `beforeinstallprompt` (Chrome/Edge/Samsung Internet on Android):
//           our own button calls the deferred prompt.
//   ios     iOS/iPadOS have no install API, so show Share → Add to Home Screen.

// `beforeinstallprompt` usually fires before LiveView mounts the hook, so
// capture it as soon as this module loads and share it via a module variable.
let deferredPrompt = null;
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
    if (typeof navigator.install === "function") return "native";
    if (deferredPrompt) return "prompt";
    if (ios()) return "ios";
    return null;
};

export default {
    mounted() {
        this.sync = () => this.render();
        listeners.add(this.sync);

        this.promptButton = this.el.querySelector('[data-install-mode="prompt"]');
        this.onPromptClick = async () => {
            const prompt = deferredPrompt;
            if (!prompt) return;

            // A deferred prompt can only be used once.
            deferredPrompt = null;
            await prompt.prompt();
            notify();
        };
        this.promptButton?.addEventListener("click", this.onPromptClick);

        this.render();
    },

    updated() {
        this.render();
    },

    destroyed() {
        listeners.delete(this.sync);
        this.promptButton?.removeEventListener("click", this.onPromptClick);
    },

    render() {
        const mode = currentMode();

        this.el.querySelectorAll("[data-install-mode]").forEach((node) => {
            node.hidden = node.dataset.installMode !== mode;
        });

        this.el.hidden = mode === null;
    },
};
