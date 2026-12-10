const CalendarHover = {
    pushIfConnected(event, payload) {
        if (!this.el.isConnected) return;
        try {
            const view = this.__view();
            if (!view || !view.isConnected()) return;
        } catch (_) {
            return;
        }
        this.pushEvent(event, payload);
    },

    mounted() {
        this.hoveredBookingId = null;

        this.clearBookingHighlight = () => {
            if (!this.hoveredBookingId) return;
            const prev = this.el.querySelectorAll('.calendar-booking-group-hover');
            prev.forEach((el) => el.classList.remove('calendar-booking-group-hover'));
            this.hoveredBookingId = null;
        };

        this.updateBookingHighlight = (bookingId) => {
            if (bookingId === this.hoveredBookingId) return;
            this.clearBookingHighlight();
            if (!bookingId) return;

            const matching = Array.from(
                this.el.querySelectorAll('[data-booking-id]')
            ).filter((el) => el.dataset.bookingId === bookingId);

            if (matching.length > 1) {
                matching.forEach((el) =>
                    el.classList.add('calendar-booking-group-hover')
                );
                this.hoveredBookingId = bookingId;
            }
        };

        this.handleMouseMove = (e) => {
            const bookingEl = e.target.closest('[data-booking-id]');
            this.updateBookingHighlight(
                bookingEl ? bookingEl.dataset.bookingId : null
            );

            const cell = e.target.closest('[data-date]');
            if (cell && cell.dataset.date) {
                const date = cell.dataset.date;
                const selectionType = cell.dataset.selectionType;
                const roomId = cell.dataset.roomId;

                if (selectionType) {
                    const params = {
                        date: date,
                        selection_type: selectionType
                    };

                    if (roomId) {
                        params.room_id = roomId;
                    }

                    this.pushIfConnected("hover-date", params);
                }
            }
        };

        this.handleMouseLeave = () => {
            this.clearBookingHighlight();
            this.pushIfConnected("clear-hover");
        };

        this.handleFocusIn = (e) => {
            const bookingEl = e.target.closest('[data-booking-id]');
            if (bookingEl) {
                this.updateBookingHighlight(bookingEl.dataset.bookingId);
            }
        };

        this.handleFocusOut = (e) => {
            const bookingEl = e.target.closest('[data-booking-id]');
            if (!bookingEl) return;

            const nextBookingEl =
                e.relatedTarget && e.relatedTarget.closest
                    ? e.relatedTarget.closest('[data-booking-id]')
                    : null;

            if (
                !nextBookingEl ||
                nextBookingEl.dataset.bookingId !== bookingEl.dataset.bookingId
            ) {
                this.clearBookingHighlight();
            }
        };

        this.handleKeyDown = (e) => {
            if (e.key !== "Enter" && e.key !== " ") return;
            const bookingEl = e.target.closest('[data-booking-id]');
            if (bookingEl && e.target === bookingEl) {
                e.preventDefault();
                bookingEl.click();
            }
        };

        this.handleContextMenu = (e) => {
            // Check if there's an active selection (any cell with data-selection-type)
            const cell = e.target.closest('[data-selection-type]');
            if (cell && cell.dataset.selectionType) {
                // Prevent default context menu
                e.preventDefault();
                // Cancel the selection
                this.pushIfConnected("cancel-date-selection");
            }
        };

        this.el.addEventListener("mousemove", this.handleMouseMove);
        this.el.addEventListener("mouseleave", this.handleMouseLeave);
        this.el.addEventListener("focusin", this.handleFocusIn);
        this.el.addEventListener("focusout", this.handleFocusOut);
        this.el.addEventListener("keydown", this.handleKeyDown);
        this.el.addEventListener("contextmenu", this.handleContextMenu);
    },

    destroyed() {
        if (this.handleMouseMove) {
            this.el.removeEventListener("mousemove", this.handleMouseMove);
        }
        if (this.handleMouseLeave) {
            this.el.removeEventListener("mouseleave", this.handleMouseLeave);
        }
        if (this.handleFocusIn) {
            this.el.removeEventListener("focusin", this.handleFocusIn);
        }
        if (this.handleFocusOut) {
            this.el.removeEventListener("focusout", this.handleFocusOut);
        }
        if (this.handleKeyDown) {
            this.el.removeEventListener("keydown", this.handleKeyDown);
        }
        if (this.handleContextMenu) {
            this.el.removeEventListener("contextmenu", this.handleContextMenu);
        }
    }
};

export default CalendarHover;