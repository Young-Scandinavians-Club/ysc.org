// Reveals the Web Install API `<install>` button only in browsers that support
// it (Chromium 158+). Elsewhere the wrapper stays hidden, so there is no dead
// control. The browser owns the install flow and hides/disables the button
// itself when the app is already installed or not installable.
export default {
    mounted() {
        this.reveal();
    },

    updated() {
        this.reveal();
    },

    reveal() {
        const supported =
            typeof navigator !== "undefined" &&
            typeof navigator.install === "function";

        this.el.classList.toggle("hidden", !supported);
    },
};
