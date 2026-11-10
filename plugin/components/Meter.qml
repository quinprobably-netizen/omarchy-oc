import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// One of Home's four readings (Model.homeMeters): a figure against its own
// limit, every number named.
//
//   CPU ›                              54 °C
//   ━━━━━━━━━━━━━━───────────────  limit 95
//   39 W · Zen 4 4601 · Zen 4c 3680 MHz
//
//   label    the reading's name, a door to its page (the whole meter is)
//   figure   the big number ("54", "off"), `unit` small after it
//   frac     0..1 of the limit (null: no bar); `cap` says what the bar's
//            end is ("limit 95", "trip 90", "43 % of full")
//   detail   the dim line under the bar
//   hot      near the limit: the bar's fill turns to the attention tone
Item {
  id: meter

  required property var root
  property string label: ""
  property string figure: ""
  property string unit: ""
  property var frac: null
  property string cap: ""
  property string detail: ""
  property bool hot: false
  property string tip: ""
  property bool hasCursor: false

  signal opened()

  readonly property int typeCaption: Style.font.caption
  function keyActivate() { meter.opened() }

  implicitHeight: column.implicitHeight

  Rectangle {
    anchors.fill: parent
    anchors.margins: -Style.space(6)
    radius: Style.cornerRadius * 0.7
    color: mouse.containsMouse ? meter.root.restFill : "transparent"
  }
  Item {
    anchors.fill: parent
    anchors.margins: -Style.space(4)
    CursorRing { visible: meter.hasCursor; foreground: meter.root.fg; accent: meter.root.accent }
  }

  Column {
    id: column
    width: parent.width
    spacing: Style.space(5)

    Item {
      width: parent.width
      implicitHeight: figureText.implicitHeight
      Text {
        anchors.baseline: figureText.baseline
        textFormat: Text.PlainText
        text: meter.label + " ›"
        color: mouse.containsMouse ? meter.root.fg : meter.root.dim
        font.family: meter.root.sansFamily
        font.pixelSize: meter.root.typeSmall
      }
      Text {
        id: unitText
        anchors.right: parent.right
        anchors.baseline: figureText.baseline
        textFormat: Text.PlainText
        text: meter.unit
        color: meter.root.dim
        font.family: meter.root.sansFamily
        font.pixelSize: meter.root.typeSmall
      }
      Text {
        id: figureText
        anchors.right: unitText.left
        anchors.rightMargin: meter.unit !== "" ? Style.space(5) : 0
        textFormat: Text.PlainText
        text: meter.figure
        color: meter.root.fg
        font.family: meter.root.fontFamily
        font.pixelSize: meter.root.typeTitle
        font.weight: Font.DemiBold
      }
    }

    Item {
      width: parent.width
      implicitHeight: Math.max(capText.implicitHeight, Style.space(4))
      Rectangle {
        id: track
        visible: meter.frac !== null
        anchors.left: parent.left
        anchors.right: capText.visible ? capText.left : parent.right
        anchors.rightMargin: capText.visible ? Style.space(8) : 0
        anchors.verticalCenter: parent.verticalCenter
        height: Style.space(4)
        color: Qt.rgba(meter.root.fg.r, meter.root.fg.g, meter.root.fg.b, 0.14)
        Rectangle {
          height: parent.height
          width: parent.width * (meter.frac !== null ? Math.max(0, Math.min(1, meter.frac)) : 0)
          color: meter.hot ? meter.root.attention : meter.root.fg
          Behavior on width { NumberAnimation { duration: Style.duration(400); easing.type: Easing.OutCubic } }
        }
      }
      Text {
        id: capText
        visible: text !== ""
        anchors.right: parent.right
        anchors.verticalCenter: parent.verticalCenter
        textFormat: Text.PlainText
        text: meter.cap
        color: meter.root.dim
        font.family: meter.root.sansFamily
        font.pixelSize: meter.typeCaption
      }
    }

    Text {
      width: parent.width
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: meter.detail
      color: meter.root.dim
      font.family: meter.root.sansFamily
      font.pixelSize: meter.typeCaption
    }
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: meter.opened()
    ToolTip.visible: meter.tip !== "" && (containsMouse || meter.hasCursor)
    ToolTip.delay: 400
    ToolTip.text: meter.tip
  }
}
