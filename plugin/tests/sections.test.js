require("./pragma.js")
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

// The CPU and GPU pages have no collapsible Sections: everything is open
// (SectionLine), as the owner's mockup draws them.
test("the CPU and GPU pages are always open: no collapsed sections", () => {
  for (const page of ["Cpu.qml", "Gpu.qml"]) {
    const qml = fs.readFileSync(path.join(__dirname, "../pages", page), "utf8")
    assert.equal((qml.match(/^\s+Section \{$/gm) || []).length, 0, page + " has no collapsed sections")
    assert.ok((qml.match(/^\s+SectionLine \{$/gm) || []).length >= 3, page + " names its sections")
  }
})
