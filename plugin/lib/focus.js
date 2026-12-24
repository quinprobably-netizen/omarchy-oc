.pragma library
// The keyboard cursor inside a page. No QML types and no imports, so
// tests/focus.test.js can load this file under node and the pages and
// components under QML.
//
// A page lists its interactive controls in visual order (`focusables`) and
// keeps `cursor`, an index into that list (−1: no cursor). Tab walks the
// list, skipping what is hidden or disabled at that moment; Left/Right go
// to the focused control (`keyStep(dx)`), Enter/Space activate it
// (`keyActivate()`, else its `clicked` signal). A group (a chip row, the
// Overview tiles, a Repeater's rows) is one entry with its own `keyIndex`.
//
// What a control may carry:
//   visible, enabled         false skips it
//   keyEnabled               false skips it (a group with nothing in it)
//   disabledReason           non-empty skips it (LimitSlider without SMU)
//   keyStep(dx)              Left/Right, dx −1 or 1
//   keyActivate()            Enter/Space; without it a `clicked` signal
//   keyEnter()               called when the cursor lands on it
//   keyItem()                of a list, the row the cursor is on: the page
//                            scrolls to it
//
// "?" on a focused control opens the help of the section it belongs to:
// helpFor() finds the InfoTip (an item with `isInfoTip`) nearest above
// the control in the page, so pages need no wiring of their own. A
// Section's header carries one with `helpStop`: even without text it ends
// the search, so a section with no help never shows the one above it.
//
// Sections (components/Section.qml): list a section's `header` and then
// its own controls (`section.keys([a, b])`). The header is a control like
// any other (Enter toggles, Right opens, Left closes); while the section
// is closed its content is not visible, so usable() skips those controls
// and the indices never shift as sections open and close.

function usable(item) {
  if (!item) return false
  if (item.visible === false || item.enabled === false || item.keyEnabled === false) return false
  if (typeof item.disabledReason === "string" && item.disabledReason !== "") return false
  return true
}

// The next usable index from `cursor` in direction `dir` (1 or −1),
// wrapping at both ends; from −1 (no cursor) Tab lands on the first and
// Shift+Tab on the last. −1 when nothing is usable.
function next(items, cursor, dir) {
  var n = items ? items.length : 0
  if (n === 0) return -1
  var d = dir < 0 ? -1 : 1
  var start = cursor >= 0 && cursor < n ? cursor : (d > 0 ? -1 : n)
  for (var k = 1; k <= n; k++) {
    var i = ((start + d * k) % n + n) % n
    if (usable(items[i])) return i
  }
  return -1
}

// The focused control, or null (no cursor, or it went hidden or disabled).
function current(items, cursor) {
  if (!items || cursor < 0 || cursor >= items.length) return null
  return usable(items[cursor]) ? items[cursor] : null
}

// Left/Right on the focused control. True when it took the key.
function step(item, dx) {
  if (!item || typeof item.keyStep !== "function") return false
  item.keyStep(dx < 0 ? -1 : 1)
  return true
}

// Enter/Space on the focused control. True when it did something.
function activate(item) {
  if (!item) return false
  if (typeof item.keyActivate === "function") { item.keyActivate(); return true }
  if (typeof item.clicked === "function") { item.clicked(); return true }
  return false
}

// The cursor landed on `item`: a group may pick its starting entry.
function enter(item) {
  if (item && typeof item.keyEnter === "function") item.keyEnter()
}

// `i` held to 0..n−1 (−1 for an empty group).
function clamp(i, n) {
  if (!(n > 0)) return -1
  return Math.max(0, Math.min(n - 1, Math.round(Number(i) || 0)))
}

// One step inside a group of `n`, stopping at the ends.
function moveIndex(i, n, dx) {
  if (!(n > 0)) return -1
  return clamp(clamp(i, n) + (dx < 0 ? -1 : 1), n)
}

// A Segmented's options (strings, or {value, label}) as their values.
function optionValues(options) {
  if (!options || typeof options.length !== "number") return []
  var out = []
  for (var i = 0; i < options.length; i++) {
    var o = options[i]
    out.push(o !== null && typeof o === "object" ? String(o.value) : String(o))
  }
  return out
}

// The option next to `value`, stopping at the ends: null when there is
// nothing to change. With no current value, Right picks the first option
// and Left the last.
function optionStep(values, value, dx) {
  var n = values ? values.length : 0
  if (n === 0) return null
  var i = values.indexOf(String(value))
  if (i < 0) return values[dx < 0 ? n - 1 : 0]
  var j = clamp(i + (dx < 0 ? -1 : 1), n)
  return j === i ? null : values[j]
}

// A Repeater's delegates, for a page whose rows are stable enough to list
// one by one.
function items(rep) {
  var out = []
  var n = rep && rep.count > 0 ? rep.count : 0
  for (var i = 0; i < n; i++) {
    var it = rep.itemAt(i)
    if (it) out.push(it)
  }
  return out
}

// Every visible InfoTip with text under `item`, in tree order, and every
// help stop (`helpStop`, a Section header's, text or not). A hidden
// subtree (a collapsed section) is skipped whole.
function collectTips(item, out) {
  out = out || []
  if (!item || item.visible === false) return out
  if (item.isInfoTip === true) {
    if ((typeof item.text === "string" && item.text !== "") || item.helpStop === true) out.push(item)
    return out
  }
  var kids = item.children
  var n = kids && typeof kids.length === "number" ? kids.length : 0
  for (var i = 0; i < n; i++) collectTips(kids[i], out)
  return out
}

// Of `entries` ({tip, top}), the tip whose top is lowest on the page while
// still above `limit`: the heading nearest above a control, or a tip on
// the control's own row. Null when every tip is below.
function nearestTip(entries, limit) {
  var best = null
  for (var i = 0; i < entries.length; i++) {
    var e = entries[i]
    if (!(e.top < limit)) continue
    if (best === null || e.top > best.top) best = e
  }
  return best ? best.tip : null
}

// The help tip for `item` (a focused control) inside `page`: the InfoTip
// nearest above the control's bottom edge; null when that is a help stop
// with no text. `rect(x)` gives an item's {y, height} in page coordinates
// (mapToItem in QML).
function helpFor(page, item, rect) {
  if (!page || !item || typeof rect !== "function") return null
  var r = rect(item)
  if (!r) return null
  var tips = collectTips(page)
  var entries = []
  for (var i = 0; i < tips.length; i++) {
    var t = rect(tips[i])
    if (t) entries.push({ tip: tips[i], top: t.y })
  }
  var best = nearestTip(entries, r.y + r.height)
  return best && typeof best.text === "string" && best.text !== "" ? best : null
}

if (typeof module !== "undefined") {
  module.exports = {
    usable: usable, next: next, current: current, step: step, activate: activate, enter: enter,
    clamp: clamp, moveIndex: moveIndex, optionValues: optionValues, optionStep: optionStep, items: items,
    collectTips: collectTips, nearestTip: nearestTip, helpFor: helpFor
  }
}
