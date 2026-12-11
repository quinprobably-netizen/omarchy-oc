import QtQuick
import QtQuick.Window
import qs.Commons as Commons
import qs.Ui as Ui

// Offscreen shots and memory runs of the oc panel against stand-ins for the
// shell (imports/) and a canned status (fixtures/status.json). Nothing here
// talks to omarchy-ocd: the Socket stand-in only records what is written.
//   qml6 -I imports Shot.qml -- <plugin dir> <theme dir> <state> <out.png|-> [ms]
// state: none (no plugin, the memory baseline), bar, glance, <page key>,
// offline, pending, confirm, staged, alert, closed (loaded, panel shut).
// Logs "MEM rss_kb=N" after [ms] (default 2600), then writes the PNG.
Window {
  id: win
  readonly property var args: {
    var a = Qt.application.arguments
    var i = a.indexOf("--")
    return i >= 0 ? a.slice(i + 1) : []
  }
  readonly property string pluginDir: args[0] || ""
  readonly property string themeDir: args[1] || ""
  readonly property string state: args[2] || "glance"
  readonly property string out: args[3] || "-"
  readonly property int waitMs: Number(args[4] || 2600)

  width: 640
  height: state === "bar" ? 40 : 980
  visible: true
  color: "black"

  property var panel: null
  property var client: null

  function readJson(path) {
    var xhr = new XMLHttpRequest()
    xhr.open("GET", "file://" + path, false)
    xhr.send()
    return JSON.parse(xhr.responseText)
  }

  function fixture() {
    var st = readJson(win.pluginDir + "/tests/shot/fixtures/status.json")
    if (state === "pending" || state === "confirm" || state === "cursor-keep") {
      st.active = "fast"
      st.confirm_seconds = 20
      st.pending = state !== "confirm"
        ? { profile: "fast", previous: "eco", remaining: 14, kind: "keep", stays: [] }
        : { profile: "fast", previous: "eco", remaining: 9, kind: "confirm", stays: ["stapm"] }
    }
    if (state === "alert") st.alert = "Watchdog: CPU at 96 °C, switched from auto-co to Stock"
    return st
  }

  Rectangle { id: barStrip; width: parent.width; height: 34; color: Commons.Color.background }
  Item { id: slot; x: 20; y: 44; width: 560; height: 920 }

  Component.onCompleted: {
    Commons.Color.currentThemePath = win.themeDir
    Ui.HarnessSlot.slot = slot
    if (state === "none") return
    var c = Qt.createComponent("file://" + win.pluginDir + "/Panel.qml", Component.PreferSynchronous)
    if (c.status !== Component.Ready) { console.error(c.errorString()); Qt.quit(); return }
    var fakeBar = barObj
    panel = c.createObject(barRow, { bar: fakeBar })
    // The plugin's Client singleton, reached through the panel.
    client = panel.client
    if (state !== "offline") {
      client.connect()
      client.socket.deliver(fixture())
    }
    if (state === "staged") client.stageEdit("smu.stapm_w", 120)
    var pages = ["cpu", "gpu", "fans", "memory", "test", "safety", "rules", "auto", "profiles", "home"]
    if (pages.indexOf(state) >= 0) panel.showPage(state)
    if (state === "cursor-cpu") panel.showPage("cpu")
    if (state !== "bar" && state !== "closed") panel.open()
    // The keyboard cursor: ↓ from nothing, as the owner would press it.
    var downs = state === "cursor" ? 2 : state === "cursor-cpu" ? 4 : state === "cursor-keep" ? 1 : 0
    for (var i = 0; i < downs; i++) panel.moveCursor(1)
    if (downs > 0) console.log("CURSOR bar=" + panel.barCursor + " page=" + (panel.currentPage ? panel.currentPage.cursor : "?") + " focused=" + (panel.currentPage && panel.currentPage.focused ? panel.currentPage.focused.toString() : "none"))
  }

  QtObject {
    id: barObj
    property color barForeground: Commons.Color.foreground
    property color urgent: Commons.Color.urgent
    property string fontFamily: "JetBrainsMono Nerd Font"
    property bool vertical: false
    function moduleWidgets(name) { return win.panel ? [win.panel] : [] }
  }

  Row { id: barRow; anchors.right: parent.right; anchors.rightMargin: 120; y: 4; height: 26 }

  Timer {
    interval: win.waitMs
    running: true
    onTriggered: {
      var xhr = new XMLHttpRequest()
      xhr.open("GET", "file:///proc/self/status", false)
      xhr.send()
      var m = String(xhr.responseText).match(/VmRSS:\s+(\d+)/)
      console.log("MEM rss_kb=" + (m ? m[1] : "?"))
      if (win.out === "-") { Qt.quit(); return }
      var target = win.state === "bar" ? win.contentItem : win.contentItem
      target.grabToImage(function(r) { r.saveToFile(win.out); Qt.quit() })
    }
  }

  // The bar font is loaded in the baseline too, as the shell always has it,
  // and so are the shell pieces a panel stands on.
  Text { y: 960; text: "oc"; textFormat: Text.PlainText; font.family: "JetBrainsMono Nerd Font"; color: "black" }
  Ui.PanelToolTip { visible: false; text: "x" }
}
