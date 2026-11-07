import QtQuick
import qs.Commons
import qs.Commons as Commons
import "../lib/focus.js" as Focus
import "../lib/tokens.js" as Tokens

// A pick-one strip: a dim pill with the chosen segment filled.
//
// The selected marker is the panel's one in-page "selected" look, shared
// with CurveTabs (the Fans curve tabs and the Test page's tabs): the
// chosen option's own surface (here the selected fill; a tab's is its
// card), its label in fg at DemiBold, and a 2 px accent bar under the
// label, as wide as the label. Unselected labels are dim.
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
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  // Words and units in the sans, figures in the mono (`figureFamily`).
  property string fontFamily: Tokens.SANS_FAMILY
  property real fontSize: Style.font.caption
  property bool hasCursor: false
  // Off by default: when on, an option object with `warn: true` gets a
  // small ring in `urgent` after its label (a risky profile never kept,
  // as the Overview chips mark it).
  property bool warnMarks: false
  property color urgent: Commons.Color.urgent
  // One look for every pick-one strip: `stripHeight` is the panel's
  // secondary control height (Style.space(28), the outlined buttons'), and
  // a label's figures draw in `figureFamily` (the bar's mono) with its words
  // and units in `fontFamily` (the sans): "20 s", "2 min", "1 h". A
  // `stripHeight` of 0 or less means the same default height (a wrapper
  // passing its own unset 0 through still gets it); `figureFamily: ""`
  // draws each label whole in `fontFamily`.
  property real stripHeight: Style.space(Tokens.BUTTON_HEIGHT)
  property string figureFamily: Style.font.family
  readonly property real shownHeight: stripHeight > 0 ? stripHeight : Style.space(Tokens.BUTTON_HEIGHT)
  // The CPU and GPU pages' look: an outlined strip (a hairline, no fill),
  // the chosen segment a faint accent fill with its label in the accent
  // (no bar under it).
  property bool outlined: false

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
  readonly property int pad: Style.space(2)
  // The selected marker's thickness (CurveTabs uses the same).
  readonly property real markHeight: Math.max(2, Style.space(2))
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
  radius: Style.cornerRadius
  color: outlined ? "transparent" : Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.REST_FILL)
  border.width: outlined ? 1 : 0
  border.color: Qt.rgba(foreground.r, foreground.g, foreground.b, Tokens.LINE_ALPHA * 1.6)
  opacity: enabled ? 1 : Tokens.DISABLED_OPACITY

  CursorRing { visible: seg.hasCursor; baseRadius: seg.radius; foreground: seg.foreground; accent: seg.accent }

  Row {
    id: row
    x: seg.pad
    y: seg.pad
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

        implicitWidth: labelRow.implicitWidth + Style.space(16)
        implicitHeight: seg.shownHeight - 2 * seg.pad
        radius: seg.radius > 0 ? Math.max(2, seg.radius - seg.pad) : 0
        color: on ? (seg.outlined ? Qt.rgba(seg.accent.r, seg.accent.g, seg.accent.b, 0.16) : Style.selectedFillFor(seg.foreground, seg.accent))
          // On the strip's rest fill: the sum reads as the hover fill.
          : mouse.containsMouse ? Qt.rgba(seg.foreground.r, seg.foreground.g, seg.foreground.b, Tokens.HOVER_FILL - Tokens.REST_FILL)
          : "transparent"

        Behavior on color { ColorAnimation { duration: Style.duration(120) } }
        scale: mouse.pressed ? Tokens.PRESS_SCALE : 1
        Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

        Row {
          id: labelRow
          anchors.centerIn: parent
          spacing: Style.space(4)

          Text {
            id: label
            visible: seg.figureFamily === ""
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: seg.labelOf(cell.modelData)
            color: cell.on ? (seg.outlined ? seg.accent : seg.foreground) : seg.dim
            font.family: seg.fontFamily
            font.pixelSize: seg.fontSize
            font.weight: cell.on ? Font.DemiBold : Font.Normal
          }
          // With `figureFamily`: the label in parts on one baseline.
          Row {
            id: partsRow
            visible: seg.figureFamily !== ""
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(3)
            Repeater {
              model: seg.figureFamily !== "" ? Tokens.parts(seg.labelOf(cell.modelData)) : []
              Text {
                required property var modelData
                readonly property bool figure: Tokens.partMono(modelData)
                y: seg.partsAscent - (figure ? figureMetrics.ascent : wordMetrics.ascent)
                textFormat: Text.PlainText
                text: modelData.text
                color: cell.on ? (seg.outlined ? seg.accent : seg.foreground) : seg.dim
                font.family: figure ? seg.figureFamily : seg.fontFamily
                font.pixelSize: seg.fontSize
                font.weight: cell.on ? Font.DemiBold : Font.Normal
              }
            }
          }
          Rectangle {
            visible: cell.warned
            anchors.verticalCenter: parent.verticalCenter
            width: Style.space(7)
            height: width
            radius: width / 2
            color: "transparent"
            border.width: Math.max(1, Style.space(1.5))
            border.color: seg.urgent
          }
        }

        // The selected marker: an accent bar under the label (CurveTabs
        // draws the same one).
        Rectangle {
          visible: cell.on && !seg.outlined
          anchors.horizontalCenter: labelRow.horizontalCenter
          y: Math.min(cell.height - height - Style.space(1), labelRow.y + labelRow.height + Style.space(1))
          width: labelRow.width
          height: seg.markHeight
          radius: height / 2
          color: seg.accent
        }

        MouseArea {
          id: mouse
          anchors.fill: parent
          enabled: seg.enabled
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: if (!cell.on) seg.request(cell.v)
        }
      }
    }
  }
}
