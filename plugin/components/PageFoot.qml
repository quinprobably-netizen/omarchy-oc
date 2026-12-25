import QtQuick
import qs.Commons as Commons
import "../Model.js" as Model
import "../lib/cpu.js" as CpuLib
import "../lib/live.js" as Live

// The bottom slot of the CPU and GPU pages, kept at the foot of the panel:
// the page's last live edit, or the Apply bar while changes wait (StageBar
// inPage).
//
//   host     required: the page (root, st, alive, profile, cursor, focused)
//   above    required: the page's content, which the slot comes after
//   labels   what the page calls its keys, {"cpu.boost": "Boost"}
Column {
  id: foot

  required property var host
  required property Item above
  property var labels: ({})
  readonly property var root: host.root
  readonly property var st: host.st
  readonly property var strings: root.strings
  readonly property alias discardItem: bar.discardItem
  readonly property alias applyItem: bar.applyItem

  property var lastEdit: Live.edit()
  // Only what the profile has, or will in a moment: a change can be refused,
  // staged after all, or taken back.
  readonly property bool editHolds: lastEdit !== null && (Model.stagedHas(root.liveChanges, lastEdit.key)
    || Model.stagedHas(root.inflightChanges, lastEdit.key)
    || Model.sameValue(Model.tuneValue(host.profile ? host.profile.tune : null, lastEdit.key), lastEdit.value))
  readonly property string restText: editHolds ? CpuLib.slotText(lastEdit, st ? st.message : "") : ""

  // Every control of the page goes through here to root.edit: safe values
  // live, risky staged. A live one is the slot's last event ("Max Zen 4 →
  // 4800 MHz · saved to Custom").
  function edit(key, value, shown) {
    if (!Model.isRisky(key, value, root.stockGpuW)) {
      var unit = key.indexOf("_mhz") > 0 ? " MHz" : key === "gpu.power_w" ? " W" : ""
      var now = root.statusNow(), into = now ? now.active : "", entry = Model.profileEntry(now, into)
      if (entry && entry.builtin) into = CpuLib.forkName(st)
      Live.setEdit(CpuLib.editEvent(labels[key] || key, shown !== undefined ? shown : value, unit, CpuLib.profileName(into, false, Model.profileLabel),
        { saved: strings.t("stage.event.saved"), stock: strings.t("stage.event.stock") }), st ? st.message : "", "Applied \"" + into + "\"", key, value)
      lastEdit = Live.edit()
    }
    root.edit(key, value)
  }
  function applyStaged() {
    Live.setEdit(null)
    lastEdit = null
    applying = true
    root.applyStaged()
  }

  // The panel's toast at the foot would cover the slot while it speaks (the
  // page's own edit, or the Apply bar); otherwise the daemon's message
  // toasts as on every page, an Apply's own result included.
  property bool applying: false
  Connections {
    target: foot.root
    function onToastTextChanged() {
      if (foot.root.toastText !== "" && (foot.restText !== "" || (Model.stagedCount(foot.root.staged) > 0 && !foot.applying)))
        Qt.callLater(foot.root.dropToast)
    }
    function onStagedChanged() { foot.applying = false }
  }

  // ---- filling the panel: the slot sits at its foot ----
  readonly property Item flick: {
    var p = host.parent
    while (p && !("contentY" in p)) p = p.parent
    return p
  }
  readonly property real viewHeight: flick ? flick.height : 0
  readonly property real topInView: host.parent ? host.parent.y : 0
  // The key legend Panel.qml pins over the foot while a keyboard cursor
  // is in use: the slot moves up out of its way.
  readonly property real legendRoom: root.textEditing || host.cursor >= 0 || root.barCursor >= 0 || root.cursorActive ? Commons.Style.space(18) : 0

  Item {
    width: 1
    height: Math.max(Commons.Style.space(12), foot.viewHeight - foot.topInView - foot.above.height - bar.height - Commons.Style.space(2) - foot.legendRoom)
  }
  StageBar {
    id: bar
    visible: foot.host.alive
    root: foot.root
    width: parent.width
    inPage: true
    restText: foot.restText
    labels: ({
      "smu.fast_w": foot.strings.t("cpu.ppt_fast"), "smu.slow_w": foot.strings.t("cpu.ppt_slow"), "smu.stapm_w": foot.strings.t("cpu.stapm"),
      "smu.tctl_c": foot.strings.t("cpu.tctl"), "smu.tdc_a": foot.strings.t("cpu.tdc"), "smu.edc_a": foot.strings.t("cpu.edc"),
      "smu.soc_tdc_a": foot.strings.t("cpu.soc_tdc"), "smu.soc_edc_a": foot.strings.t("cpu.soc_edc"),
      "gpu.power_w": foot.strings.t("gpu.power"),
      co_core: foot.strings.t("stage.label.co_core"), co_all: foot.strings.t("stage.label.co_all") })
    words: ({
      holds: foot.strings.t("stage.does.holds"), keep: foot.strings.t("stage.does.keep"), both: foot.strings.t("stage.does.both"),
      stock: foot.strings.t("stage.event.stock") })
    cursorOn: foot.host.focused === bar.discardItem ? "discard" : foot.host.focused === bar.applyItem ? "apply" : ""
    onApply: foot.applyStaged()
    onDiscard: foot.root.discardStaged()
  }
}
