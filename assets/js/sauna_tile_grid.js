/**
 * SaunaTileGrid Hook
 *
 * Box-by-box editor for an engraved tile: one input per character box, as on
 * the paper order form. The boxes carry no `name`; they are folded into the
 * hidden `data-line` inputs (one per row, a string where empty boxes are
 * spaces and trailing spaces are dropped), which the form submits.
 *
 * Usage:
 *   <div phx-hook="SaunaTileGrid" id="...">
 *     <input type="hidden" data-line="0" name="tile[line_1]" ...>
 *     <input data-box data-row="0" data-col="0" ...>
 *   </div>
 *
 * The boxes live inside a phx-update="ignore" container, so the server never
 * patches them mid-typing; this hook is the source of truth for the line
 * strings until the form is submitted.
 *
 * Typing a character fills the box and moves right; arrows, Home/End and
 * Enter move around; Backspace on an empty box clears the previous one; a
 * paste fills the following boxes of the row.
 */
export default {
    mounted() {
        this.onKeydown = this.onKeydown.bind(this);
        this.onInput = this.onInput.bind(this);
        this.onPaste = this.onPaste.bind(this);
        this.onFocusin = this.onFocusin.bind(this);
        this.onClear = this.onClear.bind(this);

        this.el.addEventListener("keydown", this.onKeydown);
        this.el.addEventListener("input", this.onInput);
        this.el.addEventListener("paste", this.onPaste);
        this.el.addEventListener("focusin", this.onFocusin);

        // "Clear" buttons for each line sit below the tile, inside the form.
        this.form = this.el.closest("form");
        if (this.form) this.form.addEventListener("click", this.onClear);
    },

    destroyed() {
        this.el.removeEventListener("keydown", this.onKeydown);
        this.el.removeEventListener("input", this.onInput);
        this.el.removeEventListener("paste", this.onPaste);
        this.el.removeEventListener("focusin", this.onFocusin);
        if (this.form) this.form.removeEventListener("click", this.onClear);
    },

    onClear(event) {
        const button = event.target.closest("[data-clear-line]");
        if (!button) return;

        event.preventDefault();
        const row = Number(button.dataset.clearLine);
        this.boxes(row).forEach((box) => (box.value = ""));
        this.el.querySelector(`[data-line="${row}"]`).value = "";
        this.sync(row);
    },

    boxes(row) {
        return Array.from(this.el.querySelectorAll(`[data-box][data-row="${row}"]`));
    },

    box(row, col) {
        return this.el.querySelector(`[data-box][data-row="${row}"][data-col="${col}"]`);
    },

    rowCount() {
        return this.el.querySelectorAll("[data-line]").length;
    },

    focusBox(row, col) {
        const target = this.box(row, col);
        if (target) target.focus();
    },

    // Position after `box` in reading order (wraps to the next row), or null.
    next(box) {
        const row = Number(box.dataset.row);
        const col = Number(box.dataset.col);
        if (this.box(row, col + 1)) return [row, col + 1];
        if (row + 1 < this.rowCount()) return [row + 1, 0];
        return null;
    },

    prev(box) {
        const row = Number(box.dataset.row);
        const col = Number(box.dataset.col);
        if (col > 0) return [row, col - 1];
        if (row > 0) return [row - 1, this.boxes(row - 1).length - 1];
        return null;
    },

    onFocusin(event) {
        if (event.target.matches("[data-box]")) event.target.select();
    },

    onKeydown(event) {
        const box = event.target;
        if (!box.matches || !box.matches("[data-box]")) return;
        if (event.ctrlKey || event.metaKey || event.altKey) return;

        const row = Number(box.dataset.row);
        const col = Number(box.dataset.col);
        const go = (position) => {
            event.preventDefault();
            if (position) this.focusBox(position[0], position[1]);
        };

        switch (event.key) {
            case "ArrowRight":
                return go(this.next(box));
            case "ArrowLeft":
                return go(this.prev(box));
            case "ArrowDown":
                return go(this.box(row + 1, col) ? [row + 1, col] : null);
            case "ArrowUp":
                return go(this.box(row - 1, col) ? [row - 1, col] : null);
            case "Home":
                return go([row, 0]);
            case "End":
                return go([row, this.boxes(row).length - 1]);
            case "Enter":
                return go(row + 1 < this.rowCount() ? [row + 1, 0] : null);
            case "Backspace": {
                event.preventDefault();
                if (box.value !== "") {
                    box.value = "";
                    this.sync(row);
                } else {
                    const position = this.prev(box);
                    if (position) {
                        const target = this.box(position[0], position[1]);
                        target.value = "";
                        this.sync(position[0]);
                        target.focus();
                    }
                }
                return;
            }
            case "Delete":
                event.preventDefault();
                box.value = "";
                this.sync(row);
                return;
            default:
                // A printable character replaces the box content and moves on.
                if (event.key.length >= 1 && Array.from(event.key).length === 1) {
                    event.preventDefault();
                    box.value = event.key;
                    this.sync(row);
                    const position = this.next(box);
                    if (position) this.focusBox(position[0], position[1]);
                }
        }
    },

    // Fallback for keyboards that do not report keys (mobile, IME) and for
    // text inserted in one go: the inserted characters fill this box and the
    // ones after it, like a paste.
    onInput(event) {
        const box = event.target;
        if (!box.matches || !box.matches("[data-box]")) return;

        const inserted = Array.from(event.data || box.value);
        if (inserted.length === 0) {
            this.sync(Number(box.dataset.row));
            return;
        }

        this.fillFrom(box, inserted);
    },

    onPaste(event) {
        const box = event.target;
        if (!box.matches || !box.matches("[data-box]")) return;

        event.preventDefault();
        const text = (event.clipboardData || window.clipboardData).getData("text");
        this.fillFrom(box, Array.from(text.replace(/[\r\n\t]+/g, " ")));
    },

    // Puts `chars` into consecutive boxes of the row, starting at `box`.
    fillFrom(box, chars) {
        const row = Number(box.dataset.row);
        const boxes = this.boxes(row);
        let col = Number(box.dataset.col);

        // The box may hold more than one character after a raw insert.
        box.value = "";
        chars.forEach((char) => {
            if (boxes[col]) boxes[col].value = char;
            col += 1;
        });

        this.sync(row);
        this.focusBox(row, Math.min(col, boxes.length - 1));
    },

    // Folds a row's boxes into its hidden line input and tells the form.
    sync(row) {
        const line = this.el.querySelector(`[data-line="${row}"]`);
        const boxes = this.boxes(row);
        const typed = boxes.map((box) => (box.value === "" ? " " : box.value)).join("");

        // Keep characters beyond the boxes (left over from a wider layout) so
        // the server can flag them instead of silently losing them.
        const overflow = Array.from(line.value).slice(boxes.length).join("");

        line.value = (typed + overflow).replace(/\s+$/, "");
        line.dispatchEvent(new Event("input", { bubbles: true }));
    },
};
