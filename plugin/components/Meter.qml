import QtQuick
import qs.Ui as Ui
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// One of Home's four readings (Model.homeMeters), four to a row: its name,
// the figure, and a bar of the figure against its own limit.
//
//   CPU
//   54 °C
//   ━━━━━━━─────
//
//   label    the reading's name; the whole meter is a door to its page
//   figure   the number ("54", "off"), `unit` small after it
//   frac     0..1 of the limit (null: an empty track)
//   hot      near the limit: the figure and the bar's fill turn to the
//            attention tone
//   tip      the rest, on hover and under the keyboard cursor: what the
//            bar's end is ("limit 95"), the other readings, the peaks
Item {
  id: meter

  required property var root
  property string label: ""
  property string figure: ""
  property string unit: ""
  property var frac: null
  property bool hot: false
  property string tip: ""
  property bool hasCursor: false

  signal opened()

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
    spacing: Style.space(3)

    Text {
      width: parent.width
      elide: Text.ElideRight
      textFormat: Text.PlainText
      text: meter.label
      color: mouse.containsMouse ? meter.root.fg : meter.root.dim
      font.family: meter.root.sansFamily
      font.pixelSize: meter.root.typeSmall
    }

    Row {
      spacing: Style.space(5)
      Text {
        id: figureText
        textFormat: Text.PlainText
        text: meter.figure
        color: meter.hot ? meter.root.attention : meter.root.fg
        font.family: meter.root.fontFamily
        font.pixelSize: meter.root.typeTitle
        font.weight: Font.DemiBold
      }
      Text {
        anchors.baseline: figureText.baseline
        textFormat: Text.PlainText
        text: meter.unit
        color: meter.root.dim
        font.family: meter.root.sansFamily
        font.pixelSize: meter.root.typeSmall
      }
    }

    Item { width: 1; height: Style.space(2) }

    Rectangle {
      width: parent.width
      height: Style.space(3)
      color: Qt.rgba(meter.root.fg.r, meter.root.fg.g, meter.root.fg.b, 0.14)
      Rectangle {
        height: parent.height
        width: parent.width * (meter.frac !== null ? Math.max(0, Math.min(1, meter.frac)) : 0)
        color: meter.hot ? meter.root.attention : meter.root.fg
        Behavior on width { NumberAnimation { duration: Style.duration(400); easing.type: Easing.OutCubic } }
      }
    }
  }

  MouseArea {
    id: mouse
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: meter.opened()
    Ui.PanelToolTip {
      visible: meter.tip !== "" && (mouse.containsMouse || meter.hasCursor)
      delay: 400
      text: meter.tip
      width: Math.min(implicitWidth, Style.space(320))
    }
  }
}
