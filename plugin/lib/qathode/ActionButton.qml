import QtQuick
import qs.Commons as Commons

// One matte action key and its optional shortcut. Focus never changes its size.
Row {
  id: root

  property string text: ""
  property string key: "enter"
  property bool actionEnabled: true
  property bool focused: false
  property color labelInk: Phos.textRoles.bodyTextOnSurface

  signal clicked()

  readonly property alias labelItem: label
  readonly property alias face: face
  readonly property alias keyItem: keyText
  readonly property alias focusRing: focusOutline
  readonly property bool hovered: area.containsMouse
  readonly property bool lit: focused || activeFocus
  readonly property bool _defaultInk: Qt.colorEqual(labelInk, Phos.textRoles.bodyTextOnSurface) || Qt.colorEqual(labelInk, Phos.ink)
  readonly property bool _accentInk: Qt.colorEqual(labelInk, Phos.accentText) || Qt.colorEqual(labelInk, Phos.phosphor)
  readonly property color _surfaceInk: _defaultInk ? Phos.textRoles.bodyTextOnSurface
    : (_accentInk ? Phos.textRoles.accentTextOnSurface : labelInk)
  readonly property color _trackInk: _defaultInk ? Phos.textRoles.bodyTextOnTrack
    : (_accentInk ? Phos.textRoles.accentTextOnTrack : labelInk)

  function trigger() {
    if (actionEnabled && text.length > 0) clicked()
  }

  spacing: Commons.Style.spacing.md
  opacity: actionEnabled ? 1 : 0.45

  Keys.onReturnPressed: trigger()
  Keys.onEnterPressed: trigger()

  Rectangle {
    id: face
    implicitWidth: label.implicitWidth + 2 * Commons.Style.spacing.lg
    implicitHeight: label.implicitHeight + 2 * Commons.Style.spacing.sm + Phos.keyStep
    color: root.lit ? Phos.phosphor : (root.hovered ? Phos.track : Phos.surface)
    border.color: root.lit ? Phos.phosphor : Phos.track
    Rectangle {
      anchors.bottom: parent.bottom
      width: parent.width
      height: Phos.keyStep
      color: root.lit ? Phos.mix(Phos.phosphor, Phos.deep, 0.4) : Phos.deep
    }
    Rectangle {
      id: focusOutline
      visible: root.activeFocus
      anchors.fill: parent
      anchors.margins: Commons.Style.space(2)
      anchors.bottomMargin: Phos.keyStep + Commons.Style.space(2)
      color: "transparent"
      border.width: 1
      border.color: Phos.onAccent
    }
    Txt {
      id: label
      anchors.centerIn: parent
      anchors.verticalCenterOffset: area.pressed ? 0 : -Phos.keyStep / 2
      text: root.text
      font.weight: Font.Medium
      color: root.lit ? Phos.onAccent : (root.hovered ? root._trackInk : root._surfaceInk)
    }

    MouseArea {
      id: area
      anchors.fill: parent
      enabled: root.actionEnabled
      hoverEnabled: true
      cursorShape: Qt.PointingHandCursor
      onClicked: root.trigger()
    }
  }

  Txt {
    id: keyText
    visible: root.key.length > 0
    anchors.verticalCenter: face.verticalCenter
    font.family: Phos.dataFamily
    text: root.key
    color: Phos.secondaryText
  }
}
