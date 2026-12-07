/**
 * MembershipApplicationForm Hook
 *
 * Reports the membership application failures the server can't see, because
 * the submit never reaches it, to Sentry (tag `component:membership_application`):
 *
 *   - `submit_while_disconnected`: Submit was clicked while the LiveView socket
 *     was down. LiveView drops the event, so nothing happens on screen.
 *   - `native_validation_blocked`: the browser cancelled the submit because a
 *     field failed its built-in validation. The form sets `novalidate` so this
 *     shouldn't happen; if it does, the field is often on a hidden step and the
 *     browser can't show why (the December 2026 "stuck applicant" bug).
 *
 * Server-side funnel telemetry lives in YscWeb.MembershipApplicationTelemetry.
 * Only field names are sent, never what the applicant typed.
 *
 * Usage:
 *   <form id="registration_form" phx-hook="MembershipApplicationForm" ...>
 */
const SUBMIT_BUTTON_ID = "registration-submit";

function report(failure, extra = {}) {
    if (!window.Sentry) return;

    window.Sentry.captureMessage(`Membership application: ${failure}`, {
        level: "warning",
        tags: {
            component: "membership_application",
            failure,
        },
        extra,
    });
}

export default {
    mounted() {
        this.reportedInvalid = false;

        this.onClick = (e) => {
            const button = e.target.closest(`#${SUBMIT_BUTTON_ID}`);
            if (!button || button.disabled) return;

            if (!this.liveSocket.isConnected()) {
                report("submit_while_disconnected", {
                    online: navigator.onLine,
                });
            }
        };

        // `invalid` doesn't bubble, so listen in the capture phase. One report
        // per page view: the browser fires it for every invalid field.
        this.onInvalid = (e) => {
            if (this.reportedInvalid) return;
            this.reportedInvalid = true;

            const field = e.target;
            report("native_validation_blocked", {
                field: field.name,
                field_visible: field.offsetParent !== null,
                validation_message: field.validationMessage,
            });
        };

        this.el.addEventListener("click", this.onClick, true);
        this.el.addEventListener("invalid", this.onInvalid, true);
    },

    destroyed() {
        this.el.removeEventListener("click", this.onClick, true);
        this.el.removeEventListener("invalid", this.onInvalid, true);
    },
};
