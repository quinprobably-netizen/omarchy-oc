const test = require("node:test")
const assert = require("node:assert/strict")
const F = require("../lib/focus.js")

const ctl = (extra) => Object.assign({ visible: true, enabled: true }, extra || {})

test("usable skips hidden, disabled, keyEnabled:false and disabledReason controls", () => {
  assert.equal(F.usable(null), false)
  assert.equal(F.usable(ctl()), true)
  assert.equal(F.usable(ctl({ visible: false })), false)
  assert.equal(F.usable(ctl({ enabled: false })), false)
  assert.equal(F.usable(ctl({ keyEnabled: false })), false)
  assert.equal(F.usable(ctl({ keyEnabled: true })), true)
  assert.equal(F.usable(ctl({ disabledReason: "no SMU" })), false)
  assert.equal(F.usable(ctl({ disabledReason: "" })), true)
  // A Ui Button's `focusable` (Qt Tab focus) is not ours: it never skips.
  assert.equal(F.usable(ctl({ focusable: false })), true)
})

test("next walks forward and back with wrap", () => {
  const items = [ctl(), ctl(), ctl()]
  assert.equal(F.next(items, -1, 1), 0)
  assert.equal(F.next(items, 0, 1), 1)
  assert.equal(F.next(items, 2, 1), 0)
  assert.equal(F.next(items, -1, -1), 2)
  assert.equal(F.next(items, 0, -1), 2)
  assert.equal(F.next(items, 2, -1), 1)
})

test("next skips hidden and disabled entries", () => {
  const items = [ctl(), ctl({ visible: false }), ctl({ enabled: false }), ctl()]
  assert.equal(F.next(items, 0, 1), 3)
  assert.equal(F.next(items, 3, 1), 0)
  assert.equal(F.next(items, 0, -1), 3)
  assert.equal(F.next(items, 3, -1), 0)
  assert.equal(F.next([ctl({ visible: false }), ctl()], -1, 1), 1)
})

test("next with nothing usable is -1", () => {
  assert.equal(F.next([], -1, 1), -1)
  assert.equal(F.next(null, 0, 1), -1)
  assert.equal(F.next([ctl({ visible: false }), null], -1, 1), -1)
  assert.equal(F.next([ctl({ visible: false })], 0, -1), -1)
})

test("next from a stale cursor past the end starts over", () => {
  const items = [ctl(), ctl()]
  assert.equal(F.next(items, 5, 1), 0)
  assert.equal(F.next(items, 5, -1), 1)
})

test("next from the only usable entry stays on it", () => {
  const items = [ctl({ visible: false }), ctl(), ctl({ enabled: false })]
  assert.equal(F.next(items, 1, 1), 1)
  assert.equal(F.next(items, 1, -1), 1)
})

test("current is the focused control while it is usable", () => {
  const a = ctl(), b = ctl()
  assert.equal(F.current([a, b], 1), b)
  assert.equal(F.current([a, b], -1), null)
  assert.equal(F.current([a, b], 2), null)
  b.visible = false
  assert.equal(F.current([a, b], 1), null)
  assert.equal(F.current(null, 0), null)
})

test("step calls keyStep with -1 or 1", () => {
  const got = []
  const item = ctl({ keyStep: (dx) => got.push(dx) })
  assert.equal(F.step(item, 1), true)
  assert.equal(F.step(item, -3), true)
  assert.deepEqual(got, [1, -1])
  assert.equal(F.step(ctl(), 1), false)
  assert.equal(F.step(null, 1), false)
})

test("activate prefers keyActivate, then clicked", () => {
  const got = []
  assert.equal(F.activate(ctl({ keyActivate: () => got.push("key"), clicked: () => got.push("click") })), true)
  assert.equal(F.activate(ctl({ clicked: () => got.push("click") })), true)
  assert.equal(F.activate(ctl()), false)
  assert.equal(F.activate(null), false)
  assert.deepEqual(got, ["key", "click"])
})

test("enter calls keyEnter when there is one", () => {
  let n = 0
  F.enter(ctl({ keyEnter: () => n++ }))
  F.enter(ctl())
  F.enter(null)
  assert.equal(n, 1)
})

test("clamp and moveIndex stop at the ends", () => {
  assert.equal(F.clamp(5, 3), 2)
  assert.equal(F.clamp(-2, 3), 0)
  assert.equal(F.clamp(1, 0), -1)
  assert.equal(F.moveIndex(0, 4, 1), 1)
  assert.equal(F.moveIndex(3, 4, 1), 3)
  assert.equal(F.moveIndex(0, 4, -1), 0)
  assert.equal(F.moveIndex(9, 4, -1), 2)
  assert.equal(F.moveIndex(0, 0, 1), -1)
})

test("optionValues reads strings and {value, label} options", () => {
  assert.deepEqual(F.optionValues(["a", "b"]), ["a", "b"])
  assert.deepEqual(F.optionValues([{ value: 600, label: "10 min" }, { value: "x", label: "X" }]), ["600", "x"])
  assert.deepEqual(F.optionValues(null), [])
})

test("optionStep picks the neighbour and stops at the ends", () => {
  const v = ["power", "balance_power", "balance_performance", "performance"]
  assert.equal(F.optionStep(v, "power", 1), "balance_power")
  assert.equal(F.optionStep(v, "balance_power", -1), "power")
  assert.equal(F.optionStep(v, "power", -1), null)
  assert.equal(F.optionStep(v, "performance", 1), null)
  // No current value: Right takes the first, Left the last.
  assert.equal(F.optionStep(v, "", 1), "power")
  assert.equal(F.optionStep(v, "", -1), "performance")
  assert.equal(F.optionStep([], "a", 1), null)
  // Values compare as strings (a length Segmented holds "600").
  assert.equal(F.optionStep(["300", "600", "1800"], 600, 1), "1800")
})

test("items lists a Repeater's delegates or one property of each", () => {
  const rows = [{ name: "a", button: "A" }, null, { name: "c", button: "C" }]
  const rep = { count: 3, itemAt: (i) => rows[i] }
  assert.deepEqual(F.items(rep), [rows[0], rows[2]])
  assert.deepEqual(F.items(rep, "button"), ["A", "C"])
  assert.deepEqual(F.items(null), [])
  assert.deepEqual(F.items({ count: 0, itemAt: () => null }), [])
})
