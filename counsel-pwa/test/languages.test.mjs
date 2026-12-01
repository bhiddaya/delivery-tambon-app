import test from 'node:test';
import assert from 'node:assert/strict';
import { TEXT } from '../public/texts.js';
import { detectLanguage } from '../public/language.js';
import { makeUnsay } from '../public/unsay.js';

test('selected languages have native controls and quick questions', () => {
  for (const code of ['th', 'en', 'zh', 'hi', 'my']) {
    assert.ok(TEXT[code].languageLabel);
    assert.equal(TEXT[code].quickStart.length, 3);
    assert.ok(TEXT[code].voiceLabel);
    assert.ok(TEXT[code].len5);
    if (!['th', 'en'].includes(code)) assert.notEqual(TEXT[code].languageLabel, TEXT.en.languageLabel);
  }
});

test('Auto ignores short misheard acknowledgments and follows substantial scripts', () => {
  assert.equal(detectLanguage('はい 。', 'th'), 'th');
  assert.equal(detectLanguage('[laughs]', 'zh'), 'zh');
  assert.equal(detectLanguage('什么是四圣谛和正定？', 'th'), 'zh');
  assert.equal(detectLanguage('無我とは何ですか？', 'zh'), 'ja');
  assert.equal(detectLanguage('What are the Four Noble Truths?', 'th'), 'en');
  assert.equal(detectLanguage('Was sind die vier edlen Wahrheiten?', 'de'), 'de');
});

test('display restores split transcripts, preserves embedded words and ambiguous readings', () => {
  const unsay = makeUnsay({ Nibbāna: 'nib-baa-na', One: 'sa-maa-na', Two: 'sa-maa-na', กรรม: 'กำ' });
  assert.equal(unsay(['Nib', 'baa', 'na'].join('')), 'Nibbāna');
  assert.equal(unsay('Nib baana'), 'Nibbāna');
  assert.equal(unsay('prenibbaana and nibbaanaX'), 'prenibbaana and nibbaanaX');
  assert.equal(unsay('samaana กำลัง'), 'samaana กำลัง');
  assert.equal(unsay('Nibbāna'.normalize('NFD')), 'Nibbāna');
});
