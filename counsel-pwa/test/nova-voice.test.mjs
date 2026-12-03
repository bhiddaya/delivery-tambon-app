import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const app = fs.readFileSync(new URL('../public/app.js', import.meta.url), 'utf8');
const part = (from, to) => app.slice(app.indexOf(from), app.indexOf(to, app.indexOf(from)));
const handlers = [
  part('async function beginVoiceConversation(mode)', '$("replyAudio").onchange'),
  part('function openConversation()', 'document.querySelector(".settings-link").onclick = openSettings'),
  part('startBtns.forEach((b) => (b.onclick', 'if (!IS_NOVA && DEEP_MODES.includes(deepMode)) selectedMode'),
].join('\n');

function harness() {
  const calls = {start: [], stop: 0, mic: 0, capture: 0, show: 0};
  const topic = {dataset: {mode: 'dhamma'}};
  const replyAudio = {checked: false};
  const dialog = {open: false, close() {this.open = false;}, showModal() {this.open = true; calls.show++;}};
  const c = {starting: false, sessionReady: false, ws: null, curMode: '', selectedMode: 'search', micStream: null,
    $: id => id === 'replyAudio' ? replyAudio : null, startBtns: [topic], conversationDialog: dialog,
    settingsDialog: {open: false}, refreshCommunication() {}, ensurePlayback: async () => {},
    askMic: async () => {calls.mic++; c.micStream = {}; return true;},
    startMic: () => {calls.capture++;}, watchTalk() {}, addLine() {}, micHelp: () => 'permission denied',
    start: async (...args) => {calls.start.push(args); return true;},
    stop: () => {calls.stop++; c.ws = null; c.sessionReady = false; c.micStream = null;},
  };
  vm.runInNewContext(handlers, c);
  return {c, calls, topic, dialog, replyAudio};
}

test('opening NOVA shows topics without starting microphone or a session', () => {
  const {c, calls, dialog} = harness();
  c.openConversation();
  assert.equal(dialog.open, true);
  assert.equal(calls.show, 1);
  assert.equal(calls.mic, 0);
  assert.equal(calls.start.length, 0);
});

test('one topic click requests voice immediately, with no input-choice step', async () => {
  const {c, calls, topic, dialog, replyAudio} = harness();
  c.openConversation();
  await topic.onclick();
  assert.equal(dialog.open, false);
  assert.equal(c.selectedMode, 'dhamma');
  assert.equal(replyAudio.checked, true);
  assert.equal(calls.start.length, 1);
  assert.equal(calls.start[0][0], 'dhamma');
  assert.equal(calls.start[0][1].microphone, true);
});

test('same topic resumes microphone in the existing text session', async () => {
  const {c, calls} = harness();
  const socket = {};
  Object.assign(c, {ws: socket, sessionReady: true, curMode: 'dhamma'});
  await c.beginVoiceConversation('dhamma');
  assert.equal(c.ws, socket);
  assert.equal(calls.start.length, 0);
  assert.equal(calls.mic, 1);
  assert.equal(calls.capture, 1);
  assert.equal(c.starting, false);
});

test('choosing another topic closes the previous session and starts voice in the new topic', async () => {
  const {c, calls} = harness();
  Object.assign(c, {ws: {}, sessionReady: true, curMode: 'counsel', micStream: {}});
  await c.beginVoiceConversation('dhamma');
  assert.equal(calls.stop, 1);
  assert.equal(calls.start.length, 1);
  assert.equal(calls.start[0][0], 'dhamma');
  assert.equal(calls.start[0][1].microphone, true);
});

test('reselecting an already listening topic does not duplicate microphone capture', async () => {
  const {c, calls} = harness();
  Object.assign(c, {ws: {}, sessionReady: true, curMode: 'dhamma', micStream: {}});
  await c.beginVoiceConversation('dhamma');
  assert.equal(calls.mic, 0);
  assert.equal(calls.capture, 0);
  assert.equal(calls.start.length, 0);
});

test('connecting or starting sessions reject duplicate topic starts', async () => {
  for (const state of [{starting: true}, {ws: {}, sessionReady: false}]) {
    const {c, calls} = harness();
    Object.assign(c, state);
    assert.equal(await c.beginVoiceConversation('dhamma'), false);
    assert.equal(calls.start.length, 0);
    assert.equal(calls.mic, 0);
  }
});

test('denied microphone leaves an existing session usable and clears the busy state', async () => {
  const {c, calls} = harness();
  const socket = {};
  Object.assign(c, {ws: socket, sessionReady: true, curMode: 'dhamma', askMic: async () => false});
  assert.equal(await c.beginVoiceConversation('dhamma'), false);
  assert.equal(c.ws, socket);
  assert.equal(c.starting, false);
  assert.equal(calls.capture, 0);
});
