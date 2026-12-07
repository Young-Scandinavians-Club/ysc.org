/**
 * Hooks for the pre-arrival waiver signing page (WaiverSignLive).
 *
 * WaiverScrollGate: pushes "waiver_read" once the signer has scrolled to the end
 *   of the waiver (or immediately when it all fits), like the kiosk does.
 * SignaturePad: draws a signature on a canvas and reports it as vector strokes
 *   (SVG path data, same format as the kiosk) via "signature".
 */

const round = (n) => Math.round(n * 10) / 10;

export const WaiverScrollGate = {
    mounted() {
        // `read` is what the signer has actually done (scrolled to the end);
        // `sent` is whether the *current* server process knows about it.
        this.read = false;
        this.sent = false;
        this.sha256 = this.el.dataset.sha256;
        this.check = () => {
            if (this.sent) return;
            const atEnd = this.el.scrollTop + this.el.clientHeight >= this.el.scrollHeight - 8;
            if (atEnd) {
                this.read = true;
                this.sent = true;
                this.pushEvent("waiver_read", {});
            }
        };
        this.el.addEventListener("scroll", this.check, { passive: true });
        // Everything already fits on screen: there is nothing to scroll to.
        window.requestAnimationFrame(this.check);
    },
    reconnected() {
        // The LiveView remounted on a fresh server process (socket drop, deploy,
        // dev code reload), which starts with the waiver unread. The signer has
        // already scrolled through it, so tell the new process rather than
        // leaving the form locked behind a gate that can never re-fire.
        this.sent = false;
        if (this.read) {
            this.sent = true;
            this.pushEvent("waiver_read", {});
        } else {
            window.requestAnimationFrame(this.check);
        }
    },
    updated() {
        // The waiver was replaced (new hash): the signer has to read the new
        // text to the end, so re-arm the gate. An unchanged hash keeps `sent`,
        // which suppresses duplicate events.
        const sha256 = this.el.dataset.sha256;
        if (sha256 === this.sha256) return;
        this.sha256 = sha256;
        this.read = false;
        this.sent = false;
        this.el.scrollTop = 0;
        window.requestAnimationFrame(this.check);
    },
    destroyed() {
        this.el.removeEventListener("scroll", this.check);
    },
};

export const SignaturePad = {
    mounted() {
        this.canvas = this.el.querySelector("canvas");
        this.ctx = this.canvas.getContext("2d");
        this.strokes = [];
        this.current = null;
        this.setup();

        const point = (e) => {
            const r = this.canvas.getBoundingClientRect();
            return [e.clientX - r.left, e.clientY - r.top];
        };

        this.canvas.addEventListener("pointerdown", (e) => {
            e.preventDefault();
            this.canvas.setPointerCapture(e.pointerId);
            const [x, y] = point(e);
            this.current = `M${round(x)} ${round(y)}`;
            this.last = [x, y];
        });

        this.canvas.addEventListener("pointermove", (e) => {
            if (!this.current) return;
            e.preventDefault();
            const [x, y] = point(e);
            this.current += ` L${round(x)} ${round(y)}`;
            this.ctx.beginPath();
            this.ctx.moveTo(this.last[0], this.last[1]);
            this.ctx.lineTo(x, y);
            this.ctx.stroke();
            this.last = [x, y];
        });

        const end = () => {
            if (!this.current) return;
            // A tap with no movement still renders as a dot.
            if (!/[Ll]/.test(this.current)) this.current += " l0.1 0";
            this.strokes.push(this.current);
            this.current = null;
            this.report();
        };
        this.canvas.addEventListener("pointerup", end);
        this.canvas.addEventListener("pointercancel", end);

        const clear = this.el.querySelector("[data-clear]");
        if (clear) {
            clear.addEventListener("click", (e) => {
                e.preventDefault();
                this.strokes = [];
                this.current = null;
                this.ctx.clearRect(0, 0, this.canvas.width, this.canvas.height);
                this.report();
            });
        }
    },

    setup() {
        const ratio = window.devicePixelRatio || 1;
        this.width = Math.round(this.canvas.clientWidth);
        this.height = Math.round(this.canvas.clientHeight);
        this.canvas.width = this.width * ratio;
        this.canvas.height = this.height * ratio;
        this.ctx.scale(ratio, ratio);
        this.ctx.lineWidth = 2.5;
        this.ctx.lineCap = "round";
        this.ctx.lineJoin = "round";
        this.ctx.strokeStyle = "#18181b";
    },

    report() {
        this.pushEvent("signature", {
            strokes: this.strokes,
            width: this.width,
            height: this.height,
        });
    },
};
