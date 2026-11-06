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
