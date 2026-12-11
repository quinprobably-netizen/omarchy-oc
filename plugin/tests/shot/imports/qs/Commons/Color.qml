pragma Singleton
import QtQuick

// Stand-in for the shell's Commons/Color.qml, offscreen: the same
// foundational colours, read from <currentThemePath>/colors.toml with the
// same rules (loadColors is the shell's, line for line). The theme path is
// writable here so tests and the gallery can switch themes; files are read
// with XMLHttpRequest (QML_XHR_ALLOW_FILE_READ=1) instead of Quickshell.Io.
QtObject {
  id: root

  property string currentThemePath: ""

  readonly property var _paletteDefaults: ({
    foreground: "#cacccc",
    background: "#101315",
    accent: "#cacccc",
    urgent: "#a55555",
    warning: "#c4a35a",
    muted: "#707880"
  })

  property color foreground: _paletteDefaults.foreground
  property color background: _paletteDefaults.background
  property color accent: _paletteDefaults.accent
  property color urgent: _paletteDefaults.urgent
  property color warning: _paletteDefaults.warning
  property color muted: _paletteDefaults.muted
  readonly property QtObject popups: QtObject {
    property color background: root.background
    property color text: root.foreground
    property color border: root.accent
  }
  readonly property QtObject tooltip: QtObject {
    property color background: root.background
    property color text: root.foreground
    property color border: root.foreground
  }

  function readFile(path) {
    var xhr = new XMLHttpRequest()
    xhr.open("GET", "file://" + path, false)
    try { xhr.send() } catch (e) { return "" }
    return (xhr.status === 200 || xhr.status === 0) ? xhr.responseText : ""
  }

  function loadColors(raw) {
    var lines = String(raw || "").split("\n")
    var named = Object.create(null)
    var nextUrgent = _paletteDefaults.urgent
    var nextWarning = _paletteDefaults.warning
    for (var i = 0; i < lines.length; i++) {
      var match = lines[i].match(/^\s*([A-Za-z0-9_-]+)\s*=\s*(?:"(#[0-9A-Fa-f]{6})"|'(#[0-9A-Fa-f]{6})'|(#[0-9A-Fa-f]{6}))(?:\s*(?:#.*)?$)/)
      if (!match) continue
      var key = match[1]
      var value = match[2] || match[3] || match[4]
      named[key] = value
      if (key === "red" || key === "color1") nextUrgent = value
      else if (key === "yellow" || key === "color3") nextWarning = value
    }
    foreground = named.foreground || named.color7 || _paletteDefaults.foreground
    background = named.background || named.color0 || _paletteDefaults.background
    accent = named.accent || named.color4 || _paletteDefaults.accent
    urgent = nextUrgent
    warning = nextWarning
    muted = named.muted || named.color8 || foreground
  }

  onCurrentThemePathChanged: loadColors(currentThemePath ? readFile(currentThemePath + "/colors.toml") : "")
}
