import assert from 'node:assert/strict';
import { test } from 'node:test';
import { queueQuote } from '../../resources/js/Visitor/quoteTiming.ts';

test('a replaced edit never reaches the quote API during the debounce window', async t => {
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const receive = t.mock.fn();
    const fail = t.mock.fn();
    const oldRequest = t.mock.fn(async () => 1);
    const latestRequest = t.mock.fn(async () => 2);
    const cancel = queueQuote(oldRequest, receive, fail);
    t.mock.timers.tick(250);
    cancel();
    queueQuote(latestRequest, receive, fail);
    t.mock.timers.tick(499);
    assert.equal(latestRequest.mock.callCount(), 0);
    t.mock.timers.tick(1);
    await Promise.resolve();
    assert.equal(oldRequest.mock.callCount(), 0);
    assert.deepEqual(receive.mock.calls.map(call => call.arguments), [[2]]);
    assert.equal(fail.mock.callCount(), 0);
});

test('a quote arriving after cancellation cannot update the displayed amount', async t => {
    t.mock.timers.enable({ apis: ['setTimeout'] });
    const receive = t.mock.fn();
    const fail = t.mock.fn();
    const response = Promise.withResolvers();
    let activeSignal;
    const cancel = queueQuote(signal => {
        activeSignal = signal;
        return response.promise;
    }, receive, fail);
    t.mock.timers.tick(500);
    cancel();
    assert.equal(activeSignal.aborted, true);
    response.resolve(100);
    await Promise.resolve();
    assert.equal(receive.mock.callCount(), 0);
    assert.equal(fail.mock.callCount(), 0);
});
