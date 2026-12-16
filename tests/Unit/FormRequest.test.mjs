import assert from 'node:assert/strict';
import { test } from 'node:test';
import { FORM_FORBIDDEN_MESSAGE, FORM_NOT_FOUND_MESSAGE, readFormResponse } from '../../resources/js/Utils/formRequest.ts';

test('a forbidden form response settles without waiting for or trusting its body', async () => {
    const body = new ReadableStream();
    const response = new Response(body, { status: 403 });

    assert.deepEqual(await readFormResponse(response), {
        ok: false, status: 403, success: false, message: FORM_FORBIDDEN_MESSAGE,
    });
    assert.equal(response.bodyUsed, false);
});

test('a failed response keeps validation details and cannot report success', async () => {
    const errors = { Title: ['عنوان الزامی است.'] };
    const response = Response.json({ success: true, ok: true, status: 200, errors, message: 'ورودی نامعتبر است.' }, { status: 422 });

    assert.deepEqual(await readFormResponse(response), {
        ok: false, status: 422, success: false, errors, message: 'ورودی نامعتبر است.',
    });
});

test('a missing or concealed record produces the same Persian form message', async () => {
    for (const response of [
        new Response(new ReadableStream(), { status: 404 }),
        Response.json({ message: 'Not Found' }, { status: 404 }),
    ]) {
        assert.deepEqual(await readFormResponse(response), {
            ok: false, status: 404, success: false, message: FORM_NOT_FOUND_MESSAGE,
        });
        assert.equal(response.bodyUsed, false);
    }
});

test('a successful form response keeps the saved record identifier', async () => {
    const result = await readFormResponse(Response.json({ success: true, eventId: 17 }));

    assert.equal(result.ok, true);
    assert.equal(result.success, true);
    assert.equal(result.eventId, 17);
});
