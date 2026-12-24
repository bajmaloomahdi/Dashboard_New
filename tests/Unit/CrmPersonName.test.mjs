import assert from 'node:assert/strict';
import { test } from 'node:test';
import { crmPersonNameWithoutTitle, formatCrmPersonName } from '../../resources/js/Utils/crmPersonName.ts';

test('CRM person labels put the title before the name without duplicating it', () => {
    assert.equal(formatCrmPersonName('  علی   احمدی ', ' آقای  مهندس '), 'آقای مهندس علی احمدی');
    assert.equal(formatCrmPersonName('آقاي مهندس آقای مهندس علی احمدی', 'آقای مهندس'), 'آقای مهندس علی احمدی');
    assert.equal(crmPersonNameWithoutTitle('آقای مهندس علی احمدی', 'آقای مهندس'), 'علی احمدی');
});

test('CRM person labels support absent titles and respect word boundaries', () => {
    assert.equal(formatCrmPersonName(' احمدی ', null), 'احمدی');
    assert.equal(formatCrmPersonName(null, null), '');
    assert.equal(formatCrmPersonName('شیرازی', 'شیر'), 'شیر شیرازی');
});
