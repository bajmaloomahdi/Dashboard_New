import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createPartySearch, fetchPartyOptions, partyOptions } from '../../resources/js/Utils/partySearch.ts';

test('only the final input starts a search after 300 milliseconds', ({ mock }) => {
    mock.timers.enable({ apis: ['setTimeout'] });
    const lookup = mock.fn(async () => []);
    const controller = createPartySearch(lookup, () => {});

    controller.search('ش');
    mock.timers.tick(150);
    controller.search('شر');
    mock.timers.tick(150);
    controller.search(' شرکت ');
    mock.timers.tick(299);
    assert.equal(lookup.mock.callCount(), 0);
    mock.timers.tick(1);
    assert.equal(lookup.mock.callCount(), 1);
    assert.equal(lookup.mock.calls[0].arguments[0], 'شرکت');
});

test('an aborted older request cannot replace the options for the current text', async ({ mock }) => {
    mock.timers.enable({ apis: ['setTimeout'] });
    const states = [];
    const pending = new Map();
    const controller = createPartySearch(
        (query, signal) => new Promise(resolve => pending.set(query, { resolve, signal })),
        state => states.push(state),
    );
    controller.search('الف');
    mock.timers.tick(300);
    controller.search('ب');
    assert.equal(pending.get('الف').signal.aborted, true);
    assert.deepEqual(states.at(-1), { status: 'loading', options: [] });
    mock.timers.tick(300);
    pending.get('ب').resolve([{ value: 2, label: 'ب' }]);
    await Promise.resolve();
    pending.get('الف').resolve([{ value: 1, label: 'الف' }]);
    await Promise.resolve();
    assert.deepEqual(states.at(-1), { status: 'ready', options: [{ value: 2, label: 'ب' }] });
});

test('the request preserves scope and a forbidden response cannot produce options', async ({ mock }) => {
    const request = mock.method(globalThis, 'fetch', async () => Response.json({
        customers: [{ PartyID: 78, DisplayName: 'نمونه', CustomerCode: '۷۸' }],
    }));
    const signal = new AbortController().signal;
    assert.deepEqual(await fetchPartyOptions('/commerce/checkout/options?brand=7', 'ك', signal, 'customerSearch'), [
        { value: 78, label: 'نمونه', code: '۷۸' },
    ]);
    const [url, options] = request.mock.calls[0].arguments;
    assert.equal(url, '/commerce/checkout/options?brand=7&customerSearch=%D9%83');
    assert.equal(options.signal, signal);
    request.mock.mockImplementation(async () => Response.json({ items: [{ value: 9, label: 'نباید نمایش داده شود' }] }, { status: 403 }));
    await assert.rejects(() => fetchPartyOptions('/crm/party-options', '', signal), /failed/);
});

test('multiple API row shapes keep stable IDs and skip missing or invalid values', () => {
    assert.deepEqual(partyOptions([
        { PartyID: '11', OfficialName: 'شرکت نمونه' },
        { SupplierPartyID: 24, Name: 'تأمین‌کننده' },
        { PartyID: -1, DisplayName: 'نامعتبر' },
        { value: 11, label: 'شرکت نمونه' },
    ]), [{ value: 11, label: 'شرکت نمونه', code: '11' }, { value: 24, label: 'تأمین‌کننده', code: '24' }]);
});
