import QtQuick

Item {
  property QtObject bar: null
  property string moduleName: ""
  property var settings: ({})
  property string ipcTarget: ""
  property bool manageIpc: true
  property bool opened: false
  function setting(key, fallback) {
    return settings && settings[key] !== undefined ? settings[key] : fallback
  }
  function open() { opened = true }
  function close() { opened = false }
  function toggle() { opened ? close() : open() }
  function switchPanel(direction) { }
}
