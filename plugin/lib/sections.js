.pragma library
// Which Sections the user left open, for the session: a page is rebuilt
// on every visit (Panel.qml's page Loader), so a Section takes its start
// value from here and writes its state back on toggle:
//
//   Section {
//     expanded: Sections.isOpen("cpu.limits")
//     onToggled: Sections.setOpen("cpu.limits", expanded)
//   }
//
// `.pragma library`: one copy per QML engine, shared by every page that
// imports it, so the state outlives the page. Nothing is persisted: every
// section starts closed in a new session. (tests/sections.test.js loads
// this file under node with the pragma line stripped.)

var state = ({})

// Whether `key` was left open; `fallback` (default false) when the user
// has not touched it this session.
function isOpen(key, fallback) {
  var k = String(key)
  if (Object.prototype.hasOwnProperty.call(state, k)) return state[k] === true
  return fallback === true
}

function setOpen(key, on) {
  state[String(key)] = on === true
}

// For tests: forget everything.
function reset() {
  state = ({})
}
