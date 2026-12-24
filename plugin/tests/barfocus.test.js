require("./pragma.js")
const test = require("node:test")
const assert = require("node:assert/strict")
const M = require("../Model.js")

// The keyboard cursor over the bars' buttons (alert Clear, Keep/Revert,
// Discard/Apply) names a button, never a position: the list is rebuilt
// from whichever bars are shown, so an index would slide onto another
// button when a bar above it comes or goes (Revert became Apply when the
// Keep window ran out; a cursor past the end let Enter fall through to
// Keep).

test("the cursor stays on its button when a bar above it goes", () => {
  assert.equal(M.barFocusAfter("revert", ["keep", "revert"]), "revert")
  assert.equal(M.barFocusAfter("keep", ["clear", "keep", "revert"]), "keep")
  assert.equal(M.barFocusAfter("apply", ["keep", "revert", "discard", "apply"]), "apply")
})

test("the cursor drops when its own button goes, and never lands on another", () => {
  // The Keep window ran out while the cursor was on Revert: not Apply.
  assert.equal(M.barFocusAfter("revert", ["discard", "apply"]), "")
  assert.equal(M.barFocusAfter("clear", ["keep", "revert"]), "")
  assert.equal(M.barFocusAfter("keep", []), "")
  assert.equal(M.barFocusAfter("", ["keep"]), "")
  assert.equal(M.barFocusAfter("revert", null), "")
})

test("stepping walks the buttons shown and leaves at either end", () => {
  const keys = ["clear", "keep", "revert"]
  assert.equal(M.barFocusStep("clear", keys, 1), "keep")
  assert.equal(M.barFocusStep("keep", keys, 1), "revert")
  assert.equal(M.barFocusStep("revert", keys, 1), "")
  assert.equal(M.barFocusStep("keep", keys, -1), "clear")
  assert.equal(M.barFocusStep("clear", keys, -1), "")
  // A button that is gone steps nowhere.
  assert.equal(M.barFocusStep("apply", keys, 1), "")
})

test("sideways clamps inside the buttons shown", () => {
  const keys = ["keep", "revert"]
  assert.equal(M.barFocusClamp("keep", keys, 1), "revert")
  assert.equal(M.barFocusClamp("revert", keys, 1), "revert")
  assert.equal(M.barFocusClamp("keep", keys, -1), "keep")
  assert.equal(M.barFocusClamp("apply", keys, 1), "")
})

// One Keep window is one {profile, previous, kind}; the countdown ticking
// down is the same window.
test("pendingKey names the window, not its countdown", () => {
  const st = (pending) => ({ active: "fast", pending })
  assert.equal(M.pendingKey(null), "")
  assert.equal(M.pendingKey(st(null)), "")
  const a = M.pendingKey(st({ profile: "fast", previous: "eco", remaining: 9, kind: "keep" }))
  const b = M.pendingKey(st({ profile: "fast", previous: "eco", remaining: 3, kind: "keep" }))
  assert.notEqual(a, "")
  assert.equal(a, b)
  assert.notEqual(a, M.pendingKey(st({ profile: "max", previous: "eco", remaining: 9, kind: "keep" })))
  assert.notEqual(a, M.pendingKey(st({ profile: "fast", previous: "eco", remaining: 9, kind: "confirm" })))
  // An older daemon sends no kind.
  assert.notEqual(M.pendingKey(st({ profile: "fast", previous: "eco", remaining: 9 })), "")
})

// Keep from the panel waits until the window has been on screen for a
// moment: the Enter (or second click) that applied the change must not
// also keep it before anyone saw the machine survive it.
test("Keep needs the window shown for KEEP_GUARD_MS", () => {
  assert.equal(M.KEEP_GUARD_MS, 1000)
  assert.equal(M.keepAllowed(1000, 1000), false)
  assert.equal(M.keepAllowed(1000, 1999), false)
  assert.equal(M.keepAllowed(1000, 2000), true)
  assert.equal(M.keepAllowed(1000, 60000), true)
  // No window on record, or a clock that went backwards: not yet.
  assert.equal(M.keepAllowed(0, 5000), false)
  assert.equal(M.keepAllowed(5000, 1000), false)
})

// Enter or Space held down repeats (in Omarchy after 250 ms), and every
// question the panel asks is answered by a second press. The shell's key
// catcher passes a repeat on like a press, so Panel.qml takes the repeats
// before the catcher sees them.
test("Enter or Space held down counts once", () => {
  const panel = require("node:fs").readFileSync(require("node:path").join(__dirname, "../Panel.qml"), "utf8")
  const catcher = panel.slice(panel.indexOf("Ui.PanelKeyCatcher {"))
  for (const key of ["Return", "Enter", "Space"])
    assert.ok(catcher.includes(`Keys.on${key}Pressed: function(event) { event.accepted = event.isAutoRepeat }`), key)
})
