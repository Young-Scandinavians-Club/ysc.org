// Forms sent with `phx-submit` only work once the LiveView is connected. Until
// then LiveView drops the submit without a word, and the first connected render
// empties any field the server didn't fill in. On a slow connection that eats a
// quick tap or an autofilled email, so forms marked `data-keep-early-input`
// keep what was typed and send the submit as soon as the view is connected.
// The same applies while a phone reconnects after a visit to another app.
//
// Usage: <.form id="my_form" phx-submit="save" data-keep-early-input>
// The form and its submit buttons need ids.

const FORM_SELECTOR = "form[data-keep-early-input][phx-submit]";
const LOADING_CLASS = "phx-submit-loading";

function viewConnected(el) {
    const view = el.closest("[data-phx-session]");
    return !!view && view.classList.contains("phx-connected");
}

function visibleFields(form) {
    return Array.from(form.elements).filter(
        (el) => el instanceof HTMLInputElement && el.type !== "hidden",
    );
}

/** LiveSocket `dom.onBeforeElUpdated` callback. */
export function keepEarlyInput(fromEl, toEl) {
    if (!(fromEl instanceof HTMLInputElement)) return;
    if (!fromEl.value || toEl.value) return;
    if (!fromEl.form?.matches(FORM_SELECTOR) || viewConnected(fromEl)) return;

    toEl.value = fromEl.value;
}

/** Call once, before `liveSocket.connect()`. */
export function holdEarlySubmits(liveSocket) {
    let held = null;

    const ready = (el) => liveSocket.isConnected() && viewConnected(el);

    // Capture phase, to run before LiveView's own submit listener.
    window.addEventListener(
        "submit",
        (event) => {
            const form = event.target;
            if (!(form instanceof HTMLFormElement)) return;
            if (!form.matches(FORM_SELECTOR) || ready(form)) return;

            event.preventDefault();
            event.stopImmediatePropagation();

            event.submitter?.classList.add(LOADING_CLASS);
            held = {
                formId: form.id,
                submitterId: event.submitter?.id,
                values: visibleFields(form).map((el) => el.value),
            };
        },
        true,
    );

    // Fired after every join, once the view is marked as connected.
    window.addEventListener("phx:page-loading-stop", () => {
        if (!held) return;

        const { formId, submitterId, values } = held;
        const form = document.getElementById(formId);

        if (form && !ready(form)) return;
        held = null;
        if (!form) return;

        // A rejoin can swap in new fields, either empty or holding the server's
        // older value. What was submitted wins.
        visibleFields(form).forEach((el, index) => {
            if (values[index]) el.value = values[index];
        });

        const submitter = submitterId && document.getElementById(submitterId);
        submitter?.classList.remove(LOADING_CLASS);
        form.requestSubmit(submitter || undefined);
    });
}
