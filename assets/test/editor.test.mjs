import assert from "node:assert/strict";
import { test } from "node:test";
import { WorkpaneEditor } from "../js/editor.js";

let nextTab = 1;

// Drives the real hook methods with acknowledgements held until the test releases them.
function editor(t, revision = 0) {
  const pushed = [];
  const hook = Object.assign(Object.create(WorkpaneEditor), {
    el: {},
    status: { textContent: "" },
    current: { tab: nextTab++, base: "base", revision },
    recovery() {},
    pushEventTo(_el, event, payload, ack) { pushed.push({ event, payload, ack }); },
  });
  t.after(() => clearTimeout(hook.draftTimer));
  return { hook, pushed };
}

test("save travels with the unacknowledged draft", (t) => {
  const { hook, pushed } = editor(t);
  hook.changed("edited");
  hook.requestSave();

  assert.equal(pushed.length, 1);
  assert.equal(pushed[0].event, "editor-draft");
  assert.equal(pushed[0].payload.save, true);

  pushed[0].ack({ ok: true, revision: 1 });
  assert.equal(pushed.length, 1);
});

test("save does not wait for a delayed autosave acknowledgement", (t) => {
  const { hook, pushed } = editor(t, 3);
  hook.changed("first");
  hook.flush();
  hook.changed("second");
  hook.requestSave();

  assert.deepEqual(
    pushed.map(({ payload }) => [payload.tab, payload.revision, payload.text, payload.save]),
    [[hook.current.tab, 3, "first", false], [hook.current.tab, 4, "second", true]],
  );

  pushed[0].ack({ ok: true, revision: 4 });
  pushed[1].ack({ ok: true, revision: 5 });
  assert.equal(pushed.length, 2);
  assert.equal(hook.current.revision, 5);
  assert.equal(hook.awaiting, null);
});

test("repeating save while it is in flight sends nothing more", (t) => {
  const { hook, pushed } = editor(t);
  hook.changed("edited");
  hook.requestSave();
  hook.requestSave();
  pushed[0].ack({ ok: true, revision: 1 });
  assert.equal(pushed.length, 1);
});

test("newer text saved during an in-flight save follows its acknowledgement", (t) => {
  const { hook, pushed } = editor(t);
  hook.changed("first");
  hook.requestSave();
  hook.changed("second");
  hook.requestSave();
  assert.equal(pushed.length, 1);

  pushed[0].ack({ ok: true, revision: 1 });
  assert.equal(pushed.length, 2);
  assert.equal(pushed[1].payload.text, "second");
  assert.equal(pushed[1].payload.revision, 1);
  assert.equal(pushed[1].payload.save, true);
});

test("save without pending text saves the acknowledged draft", (t) => {
  const { hook, pushed } = editor(t, 2);
  hook.requestSave();
  assert.deepEqual(pushed.map(({ event, payload }) => [event, payload]), [
    ["editor-save", { tab: hook.current.tab, revision: 2 }],
  ]);
});
