import QtQuick
import QtQuick.Controls
import qs.Commons
import qs.Commons as Commons
import "../lib/tokens.js" as Tokens

// One automation rule: "‹when›   [profile]   ✕". Clicking the profile pill
// unfolds a picker under the row. The caller owns the values: bind `label`,
// `profile` and `profiles`, act on `picked(name)` and `removed()`.
// `label` is daemon text (a process name), so every sink is PlainText.
// `warn` marks a profile the rule cannot apply yet (risky and never kept):
// the pill carries Chip's dim ring after the name (a mark, not a fault)
// and, on hover, `warnTooltip`. `urgent` is for the remove button only.
Column {
  id: rule

  property string label: ""
  property string profile: ""
  property string profileLabel: profile
  property var profiles: []
  property string removeTooltip: ""
  property bool warn: false
  property string warnTooltip: ""
  property color foreground: Commons.Color.foreground
  property color accent: Commons.Color.accent
  property color urgent: Commons.Color.urgent
  property string fontFamily: Style.font.family
  // Owned by the caller too (the page keeps which row is open, so a
  // rebuilt delegate comes back open): bind it and act on `toggled()`.
  property bool picking: false
  // The page's keyboard cursor rings the row.
  property bool hasCursor: false

  signal toggled()
  signal picked(string profile)
  signal removed()

  readonly property color dim: Qt.darker(foreground, 1.4)

  spacing: 0
  opacity: enabled ? 1 : Tokens.DISABLED_OPACITY

  Rectangle {
    width: parent.width
    implicitHeight: line.implicitHeight + Style.space(10)
    radius: Style.cornerRadius
    color: Qt.rgba(rule.foreground.r, rule.foreground.g, rule.foreground.b, Tokens.REST_FILL)

    CursorRing { visible: rule.hasCursor; baseRadius: parent.radius; foreground: rule.foreground; accent: rule.accent }

    Row {
      id: line
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.margins: Style.space(8)
      anchors.verticalCenter: parent.verticalCenter
      spacing: Style.space(8)

      Text {
        width: parent.width - pill.width - remove.width - parent.spacing * 2
        anchors.verticalCenter: parent.verticalCenter
        elide: Text.ElideRight
        textFormat: Text.PlainText
        text: rule.label
        color: rule.foreground
        font.family: rule.fontFamily
        font.pixelSize: Style.font.bodySmall
      }

      // The profile pill: accent fill, opens the picker.
      Rectangle {
        id: pill
        anchors.verticalCenter: parent.verticalCenter
        implicitWidth: pillText.implicitWidth + Style.space(18) + (rule.warn ? warnRing.width + Style.space(4) : 0)
        implicitHeight: pillText.implicitHeight + Style.space(6)
        radius: Style.cornerRadius
        color: rule.picking ? rule.accent
          : pillArea.containsMouse ? Qt.rgba(rule.accent.r, rule.accent.g, rule.accent.b, 0.4)
          : Qt.rgba(rule.accent.r, rule.accent.g, rule.accent.b, 0.25)
        Behavior on color { ColorAnimation { duration: Style.duration(120) } }
        scale: pillArea.pressed ? Tokens.PRESS_SCALE : 1
        Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

        Text {
          id: pillText
          anchors.verticalCenter: parent.verticalCenter
          x: Style.space(9)
          textFormat: Text.PlainText
          text: rule.profileLabel
          color: rule.picking ? Commons.Color.background : rule.foreground
          font.family: rule.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }
        // Risky and never kept: the dim ring Chip draws (a mark, not a
        // fill and not a fault).
        Rectangle {
          id: warnRing
          visible: rule.warn
          width: Style.space(8)
          height: width
          radius: width / 2
          anchors.verticalCenter: parent.verticalCenter
          anchors.left: pillText.right
          anchors.leftMargin: Style.space(4)
          color: "transparent"
          border.width: Math.max(1, Style.space(1.5))
          border.color: rule.picking ? Commons.Color.background : rule.dim
        }
        MouseArea {
          id: pillArea
          anchors.fill: parent
          enabled: rule.enabled
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: rule.toggled()
        }
        ToolTip {
          visible: rule.warn && rule.warnTooltip !== "" && pillArea.containsMouse
          text: rule.warnTooltip
          delay: 400
          contentItem: Text {
            textFormat: Text.PlainText
            text: rule.warnTooltip
            color: Commons.Color.tooltip.text
            font.family: rule.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
          background: Rectangle {
            color: Commons.Color.tooltip.background
            border.width: 1
            border.color: Commons.Color.tooltip.border
          }
        }
      }

      Rectangle {
        id: remove
        anchors.verticalCenter: parent.verticalCenter
        width: Style.space(22)
        height: Style.space(22)
        radius: Style.cornerRadius
        color: removeArea.containsMouse ? Qt.rgba(rule.urgent.r, rule.urgent.g, rule.urgent.b, 0.18) : "transparent"
        Behavior on color { ColorAnimation { duration: Style.duration(120) } }
        scale: removeArea.pressed ? Tokens.PRESS_SCALE : 1
        Behavior on scale { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

        Text {
          anchors.centerIn: parent
          textFormat: Text.PlainText
          text: "✕"
          color: removeArea.containsMouse ? rule.urgent : rule.dim
          font.family: rule.fontFamily
          font.pixelSize: Style.font.caption
          font.bold: true
        }
        MouseArea {
          id: removeArea
          anchors.fill: parent
          enabled: rule.enabled
          hoverEnabled: true
          cursorShape: Qt.PointingHandCursor
          onClicked: rule.removed()
        }
        ToolTip {
          visible: rule.removeTooltip !== "" && removeArea.containsMouse
          text: rule.removeTooltip
          delay: 400
          contentItem: Text {
            textFormat: Text.PlainText
            text: rule.removeTooltip
            color: Commons.Color.tooltip.text
            font.family: rule.fontFamily
            font.pixelSize: Style.font.bodySmall
          }
          background: Rectangle {
            color: Commons.Color.tooltip.background
            border.width: 1
            border.color: Commons.Color.tooltip.border
          }
        }
      }
    }
  }

  // The picker unfolds under the row (Style.duration, ease-out).
  Item {
    width: parent.width
    implicitHeight: rule.picking ? picker.implicitHeight + Style.space(6) : 0
    visible: rule.picking || picker.opacity > 0
    clip: true
    Behavior on implicitHeight { NumberAnimation { duration: Style.duration(160); easing.type: Easing.OutCubic } }

    Segmented {
      id: picker
      x: Style.space(8)
      y: Style.space(6)
      options: rule.profiles
      // A never-kept risky profile: the dim ring, as on the Overview chips.
      warnMarks: true
      urgent: rule.dim
      value: rule.profile
      enabled: rule.enabled
      opacity: rule.picking ? 1 : 0
      Behavior on opacity { NumberAnimation { duration: Style.duration(rule.picking ? 160 : 120); easing.type: Easing.OutCubic } }
      foreground: rule.foreground; accent: rule.accent; fontFamily: rule.fontFamily
      onChanged: function(v) { rule.picked(v) }
    }
  }
}
