require("./pragma.js")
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

// ---- "?" help: the tip a focused control belongs to -----------------------

const tip = (text, extra) => Object.assign({ isInfoTip: true, visible: true, text }, extra || {})
const box = (kids, extra) => Object.assign({ visible: true, children: kids || [] }, extra || {})

test("collectTips walks the tree in order, skipping hidden subtrees and empty tips", () => {
  const a = tip("A"), b = tip("B"), hidden = tip("H", { visible: false }), empty = tip("")
  const page = box([
    box([a]),
    box([box([hidden, empty])]),
    box([b]),
    box([tip("inside collapsed")], { visible: false }),
    null,
  ])
  assert.deepEqual(F.collectTips(page), [a, b])
  assert.deepEqual(F.collectTips(null), [])
  // A tip is a leaf: nothing under it is walked.
  const t = tip("T", { children: [tip("nested")] })
  assert.deepEqual(F.collectTips(t), [t])
  // A QML children list has `length` and indexes; anything else is empty.
  assert.deepEqual(F.collectTips(box(null, { children: undefined })), [])
})

test("nearestTip takes the lowest tip still above the limit", () => {
  const a = tip("A"), b = tip("B"), c = tip("C")
  const entries = [{ tip: a, top: 0 }, { tip: b, top: 40 }, { tip: c, top: 90 }]
  assert.equal(F.nearestTip(entries, 60), b)
  assert.equal(F.nearestTip(entries, 100), c)
  assert.equal(F.nearestTip(entries, 20), a)
  // Nothing above: a control that sits before the first heading.
  assert.equal(F.nearestTip(entries, 0), null)
  assert.equal(F.nearestTip([], 50), null)
  // A tip whose top is exactly at the limit is the next section's.
  assert.equal(F.nearestTip(entries, 40), a)
})

test("helpFor maps page positions and picks the heading above the control", () => {
  // Page: heading A (tip at y 0), control 1 at 20..40, heading B (tip at
  // y 60), control 2 at 80..100 with a tip on its own row (y 85).
  const tipA = tip("A"), tipB = tip("B"), rowTip = tip("row")
  const ctl1 = { visible: true }, ctl2 = { visible: true }, before = { visible: true }
  const pos = new Map([[tipA, 0], [ctl1, 20], [tipB, 60], [ctl2, 80], [rowTip, 85], [before, -10]])
  const page = box([tipA, ctl1, tipB, box([ctl2, rowTip])])
  const rect = (it) => (pos.has(it) ? { y: pos.get(it), height: it === ctl1 || it === ctl2 ? 20 : 10 } : null)
  assert.equal(F.helpFor(page, ctl1, rect), tipA)
  assert.equal(F.helpFor(page, ctl2, rect), rowTip)
  assert.equal(F.helpFor(page, before, rect), null)
  assert.equal(F.helpFor(page, null, rect), null)
  assert.equal(F.helpFor(null, ctl1, rect), null)
  assert.equal(F.helpFor(page, ctl1, null), null)
  // A control with no position has no help.
  assert.equal(F.helpFor(page, { visible: true }, rect), null)
})

test("a Section header's help stop ends the search even without text", () => {
  // Section A (info), then Section B (no info) with a control inside.
  const markA = tip("A help", { helpStop: true }), markB = tip("", { helpStop: true })
  const ctlA = { visible: true }, headB = { visible: true }, ctlB = { visible: true }
  const pos = new Map([[markA, 0], [ctlA, 20], [markB, 60], [headB, 50], [ctlB, 80]])
  const page = box([markA, ctlA, markB, headB, ctlB])
  const rect = (it) => (pos.has(it) ? { y: pos.get(it), height: 20 } : null)
  assert.deepEqual(F.collectTips(page), [markA, markB], "a stop is collected without text")
  assert.equal(F.helpFor(page, ctlA, rect), markA)
  assert.equal(F.helpFor(page, headB, rect), null, "B's header: B has no help, not A's")
  assert.equal(F.helpFor(page, ctlB, rect), null)
  // An empty plain tip (no stop) is still skipped.
  const page2 = box([markA, tip(""), ctlB])
  assert.equal(F.helpFor(page2, ctlB, rect), markA)
})

test("a closed section's controls are skipped; the header is not; indices stay", () => {
  // keys(): [header, ...inner]; QML reports a child of a hidden content
  // column as visible: false.
  const headA = ctl(), innerA = ctl({ visible: false }), headB = ctl(), innerB1 = ctl(), innerB2 = ctl()
  const items = [headA, innerA, headB, innerB1, innerB2]
  assert.equal(F.next(items, 0, 1), 2, "A closed: Tab from its header goes to B's header")
  assert.equal(F.next(items, 2, 1), 3, "B open: Tab goes inside")
  assert.equal(F.next(items, 2, -1), 0)
  innerA.visible = true
  assert.equal(F.next(items, 0, 1), 1, "A opened: its control joins, B's header keeps index 2")
  const head = { visible: true, opened: false, keyActivate() { this.opened = !this.opened }, keyStep(dx) { this.opened = dx > 0 } }
  assert.equal(F.activate(head), true)
  assert.equal(head.opened, true, "Enter toggles")
  F.step(head, -1)
  assert.equal(head.opened, false, "Left closes")
  F.step(head, 1)
  assert.equal(head.opened, true, "Right opens")
})
