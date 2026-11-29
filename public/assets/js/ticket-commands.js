(function () {
    const forms = document.querySelectorAll('form.ticket-command');
    forms.forEach(function (form) {
        // Park/recall/scan must full-page through register-swap (HTML). JSON here leaves
        // the cart unpainted after a hand-entered barcode and stuck after park/recall.
        if (isHtmlPaintPath(form)) {
            return;
        }
        form.addEventListener('submit', function (event) {
            event.preventDefault();
            send(form);
        });
    });

    function isHtmlPaintPath(form) {
        try {
            const path = new URL(form.action, window.location.href).pathname;
            return path.indexOf('/pos/park') !== -1
                || path.indexOf('/pos/recall') !== -1
                || path.indexOf('/pos/scan') !== -1;
        } catch (error) {
            return false;
        }
    }

    function send(form) {
        const posting = document.getElementById('sale-posting');
        const refusal = document.getElementById('ticket-refusal');
        if (posting && form.id === 'pos-pay') {
            posting.textContent = 'This sale is not posted.';
        }
        if (refusal) {
            refusal.hidden = true;
            refusal.textContent = '';
        }
        const body = new FormData(form);
        fetch(form.action, {
            method: 'POST',
            body: body,
            credentials: 'same-origin',
            headers: { Accept: 'application/json' }
        }).then(function (response) {
            return response.json().then(function (payload) {
                return { ok: response.ok, payload: payload };
            }, function () {
                // The server answered, but not with JSON: a sign-in page, an
                // expired form, or an error page. The sale was not taken, and
                // it must not be held as an offline cash sale.
                return { ok: false, payload: { error: response.redirected || response.status === 400
                    ? 'Your sign-in or this form expired. Reload the page and pay again.'
                    : 'That could not be saved.' } };
            });
        }, function () {
            // Only a dropped connection reaches here. An all-cash sale is held
            // and sent when the connection is back; any other tender needs the
            // connection, so the cashier is told instead.
            if (form.id === 'pos-pay' && window.stallHoldSnap && window.stallCashOnly && window.stallCashOnly(form)) {
                window.stallHoldSnap(form);
                return null;
            }
            return { ok: false, payload: { error: 'The connection dropped. Only an all-cash sale can wait for it; try again.' } };
        }).then(function (result) {
            if (result === null) {
                return;
            }
            const payload = result.payload || {};
            if (!result.ok || payload.error) {
                show(refusal, posting, payload.error || 'That could not be saved.');
                return;
            }
            if (payload.journal_no) {
                if (posting) {
                    posting.textContent = 'Receipt ' + payload.journal_no;
                }
                return;
            }
            if (payload.ticket && Array.isArray(payload.ticket.lines)) {
                const count = document.getElementById('sale-posting');
                if (count && form.action.indexOf('/pos/scan') !== -1) {
                    count.textContent = 'This sale is not posted.';
                }
            }
            if (payload.notice && posting) {
                posting.textContent = payload.notice;
            }
        }).catch(function () {
            show(refusal, posting, 'That could not be saved.');
        });
    }

    function show(refusal, posting, message) {
        if (refusal) {
            refusal.hidden = false;
            refusal.textContent = message;
            return;
        }
        if (posting) {
            posting.textContent = message;
        }
    }
}());
