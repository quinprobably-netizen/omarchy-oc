import QtQuick
import qs.Commons as Commons
import "../lib/focus.js" as Focus
import "../lib/tokens.js" as Tokens
import "../lib/qathode"

// A pick-one strip, one look everywhere (the CPU and GPU pages', the
// Safety revert window's, the Test page's "Run for"): an outlined strip (a
// hairline, no fill) whose chosen segment is an accent-filled chip, its
// label in the accent at DemiBold. Unselected labels are dim. The accent
// bar under a label is the tabs' marker (CurveTabs) only, never a strip's.
//
// `options` is a string[] (label == value) or an array of {value, label}
// (and `warn`, drawn only with `warnMarks`).
// The caller owns the value: bind `value` to real state and act on
// `changed(value)`. Set `enabled: false` to dim it and refuse clicks.
// `hasCursor` rings it as the page's keyboard cursor; Left/Right
// (`keyStep`) then pick the neighbouring option.
Rectangle {
  id: seg

  property var options: []
  property string value: ""
  property color foreground: Phos.ink
  property color accent: Phos.phosphor
  // Words and units in the sans, figures in the mono (`figureFamily`).
  property string fontFamily: Tokens.SANS_FAMILY
  property real fontSize: Commons.Style.font.caption
  property bool hasCursor: false
  // Off by default: when on, an option object with `warn: true` gets a
  // small ring in `urgent` after its label (a risky profile never kept,
  // as the Overview chips mark it).
  property bool warnMarks: false
  property color urgent: Phos.fault
  // One look for every pick-one strip: `stripHeight` is the panel's
  // secondary control height (Commons.Style.space(28), the outlined buttons'), and
  // a label's figures draw in `figureFamily` (the bar's mono) with its words
  // and units in `fontFamily` (the sans): "20 s", "2 min", "1 h". A
  // `stripHeight` of 0 or less means the same default height (a wrapper
  // passing its own unset 0 through still gets it); `figureFamily: ""`
  // draws each label whole in `fontFamily`.
  property real stripHeight: Commons.Style.space(Tokens.BUTTON_HEIGHT)
  property string figureFamily: Commons.Style.font.family
  // The most room it may take (0: whatever one line needs); options past
  // it go on further lines.
  property real maxWidth: 0
  readonly property real shownHeight: stripHeight > 0 ? stripHeight : Commons.Style.space(Tokens.BUTTON_HEIGHT)

  signal changed(string value)

  // The value just clicked, shown at once until `value` catches up (the
  // daemon echoes a live edit up to ~1 s later) or 1.5 s pass, so a click
  // never looks ignored.
  property string requested: ""
  readonly property string shownValue: requested !== "" ? requested : value
  onValueChanged: if (value === requested) requested = ""
  Timer { id: requestTimer; interval: 1500; onTriggered: seg.requested = "" }
  function request(v) {
    requested = v
    requestTimer.restart()
    changed(v)
  }

  readonly property color dim: Qt.darker(foreground, 1.4)
  readonly property int pad: Commons.Style.space(2)
  FontMetrics { id: figureMetrics; font.family: seg.figureFamily !== "" ? seg.figureFamily : seg.fontFamily; font.pixelSize: seg.fontSize }
  FontMetrics { id: wordMetrics; font.family: seg.fontFamily; font.pixelSize: seg.fontSize }
  readonly property real partsAscent: Math.max(figureMetrics.ascent, wordMetrics.ascent)

  function valueOf(o) { return o && typeof o === "object" ? String(o.value) : String(o) }
  function labelOf(o) { return o && typeof o === "object" && o.label !== undefined ? String(o.label) : String(o) }

  function keyStep(dx) {
    var v = Focus.optionStep(Focus.optionValues(options), shownValue, dx)
    if (v !== null) request(v)
  }

  implicitWidth: row.implicitWidth + pad * 2
  implicitHeight: row.implicitHeight + pad * 2
  color: "transparent"
  border.width: 1
  border.color: Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.LINE_ALPHA * 1.6)
  opacity: enabled ? 1 : Tokens.DISABLED_OPACITY

  CursorRing { visible: seg.hasCursor }

  Flow {
    id: row
    x: seg.pad
    y: seg.pad
    width: seg.maxWidth > 0 ? seg.maxWidth - 2 * seg.pad : undefined
    spacing: seg.pad

    Repeater {
      model: seg.options

      Rectangle {
        id: cell
        required property var modelData
        readonly property string v: seg.valueOf(modelData)
        readonly property bool on: v === seg.shownValue

        // An option marked `warn` (with `warnMarks` on): a small urgent
        // ring after its label, the Overview chips' never-kept mark.
        readonly property bool warned: seg.warnMarks && !!modelData && typeof modelData === "object" && modelData.warn === true

        implicitWidth: labelRow.implicitWidth + Commons.Style.space(16)
        implicitHeight: seg.shownHeight - 2 * seg.pad
        // The chosen one an accent-filled chip; a hovered one the hover fill.
        color: on ? Qt.rgba(seg.accent.r, seg.accent.g, seg.accent.b, 0.16)
          : mouse.containsMouse ? Qt.rgba(seg.foreground.r, seg.foreground.g, seg.foreground.b, Tokens.HOVER_FILL)
          : "transparent"

        Behavior on color { ColorAnimation { duration: Commons.Style.duration(120) } }
        scale: mouse.pressed ? Tokens.PRESS_SCALE : 1
        Behavior on scale { NumberAnimation { duration: Commons.Style.duration(160); easing.type: Easing.OutCubic } }

        Row {
          id: labelRow
          anchors.centerIn: parent
          spacing: Commons.Style.space(4)

          Text {
            id: label
            visible: seg.figureFamily === ""
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: seg.labelOf(cell.modelData)
            color: cell.on ? seg.accent : seg.dim
            font.family: seg.fontFamily
            font.pixelSize: seg.fontSize
            font.weight: cell.on ? Font.DemiBold : Font.Normal
          }
          // With `figureFamily`: the label in parts on one baseline.
          Row {
            id: partsRow
            visible: seg.figureFamily !== ""
            anchors.verticalCenter: parent.verticalCenter
            spacing: Commons.Style.space(3)
            Repeater {
              model: seg.figureFamily !== "" ? Tokens.parts(seg.labelOf(cell.modelData)) : []
              Text {
                required property var modelData
                readonly property bool figure: Tokens.partMono(modelData)
                y: seg.partsAscent - (figure ? figureMetrics.ascent : wordMetrics.ascent)
                textFormat: Text.PlainText
                text: modelData.text
                color: cell.on ? seg.accent : seg.dim
                font.family: figure ? seg.figureFamily : seg.fontFamily
                font.pixelSize: seg.fontSize
                font.weight: cell.on ? Font.DemiBold : Font.Normal
              }
            }
          }
          Rectangle {
            visible: cell.warned
            anchors.verticalCenter: parent.verticalCenter
            width: Commons.Style.space(7)
            height: width
            color: "transparent"
            border.width: Math.max(1, Commons.Style.space(1.5))
            border.color: seg.urgent
          }
        }

        MouseArea {
          id: mouse
          anchors.fill: parent
          enabled: seg.enabled
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: if (!cell.on) seg.request(cell.v)
          // The second half of a double click picks nothing: its first half
          // may have gone to the pill this strip has just replaced.
          onDoubleClicked: {}
        }
      }
    }
  }
}
