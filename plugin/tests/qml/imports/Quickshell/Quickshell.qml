pragma Singleton
import QtQuick

QtObject {
  property var envs: ({ HOME: "/home/test" })
  property var detached: []
  function env(name) { return envs[name] !== undefined ? envs[name] : "" }
  function execDetached(args) { detached = detached.concat([args]) }
}
