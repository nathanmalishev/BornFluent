import test from "node:test";
import assert from "node:assert/strict";

import {HoverDictionary} from "../assets/js/hover_dictionary.js";

function makeHook() {
  const token = {
    matches: () => true,
    removeAttribute() {},
    setAttribute() {},
    isConnected: true
  };
  const popoverChild = {};
  const popover = {
    hidden: false,
    contains: (node) => node === popoverChild,
    addEventListener() {},
    style: {},
    dataset: {}
  };
  const hook = Object.assign(Object.create(HoverDictionary), {
    activeToken: token,
    activeKey: "k",
    popover,
    showTimer: null,
    hideTimer: null,
    pendingToken: null
  });
  return {hook, token, popover, popoverChild};
}

test("hover popover stays visible while the popover itself has focus", () => {
  const {hook, popoverChild} = makeHook();
  globalThis.document = {activeElement: popoverChild};

  assert.equal(hook.shouldKeepForFocus(), true);
});

test("hover popover stays visible while its source token has keyboard focus", () => {
  const {hook, token} = makeHook();
  globalThis.document = {activeElement: token};

  assert.equal(hook.shouldKeepForFocus(), true);
});

test("pointer-driven dismissal is skipped while focus is retained", () => {
  const {hook, popoverChild} = makeHook();
  globalThis.document = {activeElement: popoverChild};
  const timers = [];
  globalThis.window = {
    setTimeout: (fn, ms) => {
      timers.push({fn, ms});
      return timers.length;
    },
    clearTimeout: () => {}
  };

  hook.scheduleHide(100);
  assert.equal(timers.length, 0);

  globalThis.document = {activeElement: {}};
  hook.scheduleHide(100);
  assert.equal(timers.length, 1);
  assert.equal(timers[0].ms, 100);
});
