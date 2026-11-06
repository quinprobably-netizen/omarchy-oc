const test = require("node:test")
const assert = require("node:assert/strict")
const T = require("../lib/tokens.js")

test("interaction tokens: rest below hover, one press scale, one disabled opacity", () => {
  assert.equal(T.REST_FILL, 0.06)
  assert.equal(T.HOVER_FILL, 0.12)
  assert.ok(T.PRESS_SCALE < 1 && T.PRESS_SCALE > 0.9)
  assert.equal(T.DISABLED_OPACITY, 0.45)
  assert.equal(T.fillAlpha(false), T.REST_FILL)
  assert.equal(T.fillAlpha(true), T.HOVER_FILL)
})

test("surface tokens: a faint well, a hairline", () => {
  assert.ok(T.WELL_FILL > 0 && T.WELL_FILL < T.REST_FILL)
  assert.ok(T.LINE_ALPHA > 0 && T.LINE_ALPHA < 0.2)
})

test("type tokens: Adwaita Sans, title 1.667 × body, body 1.25 × body (the A+B mockup sizes 20/15)", () => {
  assert.equal(T.SANS_FAMILY, "Adwaita Sans")
  assert.equal(T.titleSize(12), 20)
  assert.equal(T.titleSize(14), 23)
  assert.equal(T.titleSize(undefined), 20)
  assert.equal(T.titleSize(0), 20)
  assert.equal(Math.round(12 * T.BODY_SCALE), 15)
})

test("type scale: exactly four sizes, 20/15/13/11 at the default base, scaled with it", () => {
  assert.deepEqual(T.typeSizes(12), { title: 20, body: 15, small: 13, caption: 11 })
  assert.deepEqual(T.typeSizes(undefined), T.typeSizes(12))
  // The small and caption sizes are the shell's Style.font.subtitle and bodySmall.
  for (const b of [10, 12, 14, 16]) {
    const s = T.typeSizes(b)
    assert.equal(s.small, Math.round(b * 1.083), "subtitle at " + b)
    assert.equal(s.caption, Math.round(b * 0.917), "bodySmall at " + b)
    assert.ok(s.title > s.body && s.body > s.small && s.small > s.caption, "ordered at " + b)
  }
  assert.equal(T.BUTTON_HEIGHT, 28)
})

test("pages owned by Home use only the four type sizes (no derived ones)", () => {
  const fs = require("fs"), path = require("path")
  for (const f of ["pages/Overview.qml", "pages/Memory.qml", "components/ProfileTile.qml", "components/ActionButton.qml"]) {
    const src = fs.readFileSync(path.join(__dirname, "..", f), "utf8")
    for (const m of src.matchAll(/pixelSize:\s*([^\n;}]+)/g)) {
      assert.match(m[1].trim(), /^(\w+\.)*(typeTitle|typeBody|typeSmall|typeCaption|labelSize)$/, f + ": " + m[1])
    }
  }
})

test("isNumber: figures, signs, decimals, clocks, percent", () => {
  for (const s of ["5273", "−5", "-5", "+3", "±0", "1.16", "1,024", "1:15", "62%", " 88 "]) assert.equal(T.isNumber(s), true, s)
  for (const s of ["", "MHz", "°C", "C3", "5x", "max", "−", null, undefined, "8500G"]) assert.equal(T.isNumber(s), false, String(s))
})

test("parts splits words and figures; words between figures join", () => {
  assert.deepEqual(T.parts("max 5273 min 2394 MHz"), [
    { text: "max", kind: "w" }, { text: "5273", kind: "n" }, { text: "min", kind: "w" },
    { text: "2394", kind: "n" }, { text: "MHz", kind: "w" }])
  assert.deepEqual(T.parts("Active, performance, boost on"), [{ text: "Active, performance, boost on", kind: "w" }])
  assert.deepEqual(T.parts("52 °C"), [{ text: "52", kind: "n" }, { text: "°C", kind: "w" }])
  assert.deepEqual(T.parts("all cores −5", "a"), [{ text: "all cores", kind: "w" }, { text: "−5", kind: "a" }])
  assert.deepEqual(T.parts("lost", "n", "u"), [{ text: "lost", kind: "u" }])
  assert.deepEqual(T.parts(""), [])
  assert.deepEqual(T.parts(null), [])
  assert.deepEqual(T.parts("  9.4  /  15.2 GiB "), [
    { text: "9.4", kind: "n" }, { text: "/", kind: "w" }, { text: "15.2", kind: "n" }, { text: "GiB", kind: "w" }])
})

test("part and normalize accept [text, kind] and {text, kind}; empty ones drop", () => {
  assert.deepEqual(T.part(["88", "n"]), { text: "88", kind: "n" })
  assert.deepEqual(T.part({ text: "stock,", kind: "w" }), { text: "stock,", kind: "w" })
  assert.deepEqual(T.part("plain"), { text: "plain", kind: "w" })
  assert.deepEqual(T.part(["x", "zz"]), { text: "x", kind: "w" }, "an unknown kind is a word")
  assert.equal(T.part(["", "n"]), null)
  assert.equal(T.part(null), null)
  assert.deepEqual(T.normalize([["a", "w"], null, ["", "n"], { text: 5, kind: "n" }]), [{ text: "a", kind: "w" }, { text: "5", kind: "n" }])
  assert.deepEqual(T.normalize(null), [])
})

test("partMono: numbers mono, words and hints sans, the rest by their text", () => {
  assert.equal(T.partMono(["88", "n"]), true)
  assert.equal(T.partMono(["stock", "n"]), true, "n is always mono")
  assert.equal(T.partMono(["88", "w"]), false, "w is always sans")
  assert.equal(T.partMono(["5", "h"]), false)
  assert.equal(T.partMono(["−5", "a"]), true)
  assert.equal(T.partMono(["unproven", "a"]), false)
  assert.equal(T.partMono(["lost", "u"]), false)
  assert.equal(T.partMono(["95", "u"]), true)
  assert.equal(T.partMono(["co-test", "f"]), false)
  assert.equal(T.partMono(null), false)
})

test("summaryParts: rich parts win, else summary words then the value split", () => {
  assert.deepEqual(T.summaryParts("stock, PPT", "88 W"), [
    { text: "stock, PPT", kind: "w" }, { text: "88", kind: "n" }, { text: "W", kind: "w" }])
  assert.deepEqual(T.summaryParts("Active, performance", ""), [{ text: "Active, performance", kind: "w" }])
  assert.deepEqual(T.summaryParts("", "1.16 V"), [{ text: "1.16", kind: "n" }, { text: "V", kind: "w" }])
  assert.deepEqual(T.summaryParts("ignored", "1", [["all cores", "w"], ["−5", "a"]]), [
    { text: "all cores", kind: "w" }, { text: "−5", kind: "a" }])
  assert.deepEqual(T.summaryParts("", "", []), [])
})
