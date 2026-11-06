const test = require("node:test")
const assert = require("node:assert/strict")
const fs = require("fs")
const path = require("path")

// lib/sections.js is a `.pragma library` (one copy per QML engine, so the
// open sections outlive a page): load it here with the pragma line out.
const src = fs.readFileSync(path.join(__dirname, "../lib/sections.js"), "utf8")
assert.match(src, /^\.pragma library$/m)
const S = new Function(src.replace(/^\.pragma library$/m, "") +
  "\nreturn { isOpen: isOpen, setOpen: setOpen, reset: reset }")()

test("sections: closed by default, then what the user left", () => {
  S.reset()
  assert.equal(S.isOpen("cpu.limits"), false)
  assert.equal(S.isOpen("cpu.limits", true), true)
  S.setOpen("cpu.limits", true)
  assert.equal(S.isOpen("cpu.limits"), true)
  assert.equal(S.isOpen("cpu.co"), false)
  S.setOpen("cpu.limits", false)
  assert.equal(S.isOpen("cpu.limits", true), false, "a closed choice beats the fallback")
  S.setOpen("gpu.history", 1)
  assert.equal(S.isOpen("gpu.history"), false, "only true opens")
  S.reset()
  assert.equal(S.isOpen("cpu.limits"), false)
})

// Every Section on the CPU and GPU pages takes its start value from here
// and writes back through a formal parameter (the toggled signal's
// `expanded` would shadow the property).
test("the CPU and GPU pages keep their sections' state", () => {
  for (const page of ["Cpu.qml", "Gpu.qml"]) {
    const qml = fs.readFileSync(path.join(__dirname, "../pages", page), "utf8")
    const sections = qml.match(/^\s+Section \{$/gm) || []
    const kept = qml.match(/onToggled: function\(open\)/g) || []
    assert.ok(sections.length >= 4, page + " has its sections")
    assert.equal(kept.length, sections.length, page + ": every section stores its state")
    assert.doesNotMatch(qml, /onToggled: [^f]*expanded\)/)
  }
})
