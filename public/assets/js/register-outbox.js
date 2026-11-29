(function () {
    // One queue per store, so a terminal shared by two stores never sends one
    // store's held sale to the other.
    const storeRoot = window.location.pathname.split('/').slice(0, 2).join('/');
    const storageKey = 'stall-snaps:' + storeRoot;

    function read() {
        try {
            const stored = window.localStorage.getItem(storageKey);
            const parsed = stored ? JSON.parse(stored) : [];
            return Array.isArray(parsed) ? parsed : [];
        } catch (error) {
            return [];
        }
    }

    function write(rows) {
        window.localStorage.setItem(storageKey, JSON.stringify(rows));
    }

    window.stallCashOnly = function (form) {
        const fields = form.querySelectorAll('input[name^="tender_"]');
        for (let index = 0; index < fields.length; index += 1) {
            const field = fields[index];
            if (field.name === 'tender_cash' || field.name === 'tender_reference' || field.name === 'tender_role') {
                continue;
            }
            const value = String(field.value || '').trim();
            if (value !== '' && !/^0*(\.0*)?$/.test(value)) {
                return false;
            }
        }
        return form.getAttribute('data-held-tenders') !== '1';
    };

    window.stallHoldSnap = function (form) {
        const posting = document.getElementById('sale-posting');
        let lines = [];
        try {
            lines = JSON.parse(form.getAttribute('data-snaps') || '[]');
        } catch (error) {
            lines = [];
        }
        if (!Array.isArray(lines)) {
            lines = [];
        }
        const root = String(form.action || '').replace(/\/pos\/pay$/, '');
        const queued = read();
        lines.forEach(function (line) {
            if (!line || !line.posting_key) {
                return;
            }
            queued.push({
                posting_key: line.posting_key,
                action: root
            });
        });
        write(queued);
        if (posting) {
            posting.textContent = 'This sale is not posted.';
        }
    };

    function token() {
        const input = document.querySelector('input[name="csrf"]');
        return input ? input.value : '';
    }

    function send(row) {
        const sync = new FormData();
        sync.set('csrf', token());
        sync.set('posting_key', row.posting_key);
        return fetch(row.action + '/pos/sync', {
            method: 'POST',
            body: sync,
            credentials: 'same-origin',
            headers: { Accept: 'application/json' }
        });
    }

    read().forEach(function (row) {
        if (!row || !row.action || !row.posting_key) {
            return;
        }
        const rest = read().filter(function (kept) {
            return kept.posting_key !== row.posting_key;
        });
        write(rest);
        function keep() {
            const again = read();
            again.push(row);
            write(again);
        }
        send(row).then(function (response) {
            // A posted snap or a refusal the server recorded is done; the
            // refusal shows under Refused snaps at the register close. Any
            // other answer (sign-in page, expired form, server error) keeps
            // the snap for the next page load.
            return response.json().then(function (payload) {
                if (!(payload && (payload.posted === true || (response.status === 422 && payload.error)))) {
                    keep();
                }
            }, keep);
        }, keep);
    });
}());
