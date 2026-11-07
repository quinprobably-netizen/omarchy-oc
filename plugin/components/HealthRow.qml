import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons

// One line of Home's Health well (Model.homeHealth), a door to its page:
//
//   󰕥  Watchdog on                     never tripped · Automation off  󰅂
//   󰝦  Memory untested  at 6400 MT/s                          [Test]  󰅂
//
//   root        required: the panel (colours, type)
//   mark        the glyph's tone: "ok" (accent), "off" / "open" (dim),
//               "fail" (urgent)
//   glyph       the glyph (the watchdog's shield, a test's ring or ✗)
//   title       Segments parts at the row-name size, fg ("u" urgent)
//   detail      dim parts after the title ("at 6400 MT/s")
//   stateParts  parts on the right, before the chevron ("never tripped")
//   testText    the outlined Test button's label; "" for none
//   testTip     its tooltip
//   tip         the row's tooltip
//   hasCursor   the page's keyboard cursor is on the row (Enter opens it)
//   testCursor  … on its Test button (`testItem`, a focusable of its own)
//   divider     a hairline above the row (not the first)
//   opened(), test()
Item {
  id: hr

  required property var root
  property string mark: "open"
  property string glyph: ""
  property var title: []
  property var detail: []
  property var stateParts: []
  property string testText: ""
  property string testTip: ""
  property string tip: ""
  property bool hasCursor: false
  property bool testCursor: false
  property bool divider: false
  readonly property alias testItem: testButton

  signal opened()
  signal test()
  function keyActivate() { opened() }

  readonly property bool hot: area.containsMouse || hasCursor
  readonly property real pad: Style.space(12)
  readonly property real titleX: Style.space(36)

  implicitHeight: Style.space(32)

  Rectangle {
    visible: hr.divider
    x: hr.titleX
    width: parent.width - x - hr.pad
    height: 1
    color: hr.root.lineColor
  }

  Rectangle {
    anchors.fill: parent
    anchors.margins: Style.space(2)
    radius: Style.cornerRadius
    color: area.containsMouse ? hr.root.restFill : "transparent"
    Behavior on color { ColorAnimation { duration: Style.duration(120) } }
    CursorRing { visible: hr.hasCursor; baseRadius: Style.cornerRadius; foreground: hr.root.fg; accent: hr.root.accent }
  }

  MouseArea {
    id: area
    anchors.fill: parent
    hoverEnabled: true
    cursorShape: Qt.PointingHandCursor
    onClicked: hr.opened()
  }

  Text {
    x: hr.pad
    anchors.verticalCenter: parent.verticalCenter
    textFormat: Text.PlainText
    text: hr.glyph
    color: hr.mark === "ok" ? hr.root.accent : hr.mark === "fail" ? hr.root.urgent : hr.root.dim
    font.family: hr.root.fontFamily
    font.pixelSize: hr.root.typeBody
  }

  Segments {
    id: titleLine
    x: hr.titleX
    anchors.verticalCenter: parent.verticalCenter
    root: hr.root
    size: hr.root.typeBody
    maxWidth: Math.max(0, rightRow.x - x - Style.space(12))
    parts: hr.title
    wordColor: hr.root.fg
  }

  Segments {
    x: titleLine.x + titleLine.width + Style.space(8)
    y: titleLine.y + titleLine.baselineOffset - baselineOffset
    visible: hr.detail.length > 0 && x < rightRow.x - Style.space(24)
    root: hr.root
    size: hr.root.typeSmall
    maxWidth: Math.max(0, rightRow.x - x - Style.space(12))
    parts: hr.detail
    wordColor: hr.root.dim
    numberColor: hr.root.dim
  }

  Row {
    id: rightRow
    anchors.right: parent.right
    anchors.rightMargin: hr.pad
    anchors.verticalCenter: parent.verticalCenter
    spacing: Style.space(8)
    Segments {
      visible: hr.stateParts.length > 0
      anchors.verticalCenter: parent.verticalCenter
      root: hr.root
      size: hr.root.typeSmall
      parts: hr.stateParts
      wordColor: hr.hot ? hr.root.fg : hr.root.dim
      numberColor: hr.hot ? hr.root.fg : hr.root.dim
    }
    ActionButton {
      id: testButton
      visible: hr.testText !== ""
      anchors.verticalCenter: parent.verticalCenter
      primary: false
      text: hr.testText
      tooltipText: hr.testTip
      hasCursor: hr.testCursor
      foreground: hr.root.fg
      accent: hr.root.accent
      onClicked: hr.test()
    }
    Text {
      anchors.verticalCenter: parent.verticalCenter
      textFormat: Text.PlainText
      text: String.fromCodePoint(0xF0142)
      color: hr.hot ? hr.root.fg : hr.root.dim
      font.family: hr.root.fontFamily
      font.pixelSize: hr.root.typeSmall
    }
  }

  ToolTip {
    visible: hr.tip !== "" && area.containsMouse
    delay: 400
    y: hr.height + Style.space(2)
    contentItem: Text {
      textFormat: Text.PlainText
      text: hr.tip
      color: Commons.Color.tooltip.text
      font.family: hr.root.sansFamily
      font.pixelSize: hr.root.typeSmall
    }
    background: Rectangle {
      color: Commons.Color.tooltip.background
      border.width: 1
      border.color: Commons.Color.tooltip.border
    }
  }
}
