#!/usr/bin/env bash
# Opens the oc panel inside the shell's REAL KeyboardPanel, Panel and
# qs.Commons/qs.Ui (the card's window swapped for one that works
# offscreen), in a throwaway offscreen Quickshell, and checks what the owner
# would see: the card open, the body built, the glance, tabs, page and key
# line visible at full opacity; the body gone again once closed; and NO
# CARRIER once the daemon goes away. The QML tests run against stand-ins;
# this catches what they don't model (the card's fade, its morph, its
# focus, the real Socket).
#
# Isolated from everything real: the plugin runs from a copy whose daemon
# socket path is rewritten to one in the check's own runtime directory,
# served by tests/realshell/fake-ocd.cjs (the fixture status; every request
# refused). The check aborts if the copy still names /run/omarchy-oc.
# HOME is a temp directory, no Wayland display, no Hyprland signature.
# Only the active theme is read, through a symlink.
# Exits 0 and prints SKIP when quickshell or the Omarchy shell is missing.
#   tests/realshell-check.sh [plugin dir]
set -u
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
plugin="$(realpath -- "${1:-$here/..}")"
shell_dir=/usr/share/omarchy/shell
state="$HOME/.local/state/omarchy/current"
command -v quickshell >/dev/null && command -v node >/dev/null && [ -d "$shell_dir/Ui" ] && [ -d "$state" ] \
  || { echo "realshell-check: SKIP (no quickshell, node, Omarchy shell or theme)"; exit 0; }

s="$(mktemp -d "${TMPDIR:-/tmp}/oc-realshell.XXXXXX")"
fake=""
trap '[ -n "$fake" ] && kill "$fake" 2>/dev/null; rm -rf "$s"' EXIT
home="$s/home"
mkdir -p "$s/cfg" "$s/run" "$home/.local/state/omarchy"
chmod 700 "$s/run"
sock="$s/run/oc.sock"
ln -s "$shell_dir/Commons" "$s/cfg/Commons"
# qs.Ui is the shell's own, file by file, except KeyboardPanel: there the
# PanelWindow becomes a FloatingWindow (offscreen has no layer shell); see
# realshell/window-shim.cjs for what that changes and what it keeps.
mkdir "$s/cfg/Ui"
for f in "$shell_dir"/Ui/*; do ln -s "$f" "$s/cfg/Ui/$(basename "$f")"; done
rm "$s/cfg/Ui/KeyboardPanel.qml"
node "$here/realshell/window-shim.cjs" "$shell_dir/Ui/KeyboardPanel.qml" "$s/cfg/Ui/KeyboardPanel.qml" || exit 1
ln -s "$state" "$home/.local/state/omarchy/current"

cp -r "$plugin" "$s/oc"
rm -rf "$s/oc/.git" "$s/oc/tests"
grep -rlF "/run/omarchy-oc/control.sock" "$s/oc" --include='*.qml' --include='*.js' \
  | while read -r f; do sed -i "s|/run/omarchy-oc/control.sock|$sock|g" "$f"; done
if grep -rqF "/run/omarchy-oc" "$s/oc" --include='*.qml'; then
  echo "realshell-check: FAILED, the copy still names /run/omarchy-oc; refusing to run" >&2; exit 1
fi

node "$here/realshell/fake-ocd.cjs" "$sock" "$here/shot/fixtures/status.json" 7000 > "$s/fake.log" 2>&1 &
fake=$!
for _ in $(seq 50); do [ -S "$sock" ] && break; sleep 0.1; done
[ -S "$sock" ] || { cat "$s/fake.log" >&2; echo "realshell-check: FAILED, the fake daemon did not start" >&2; exit 1; }

cat > "$s/cfg/shell.qml" <<QML
import QtQuick
import Quickshell
import qs.Commons as Commons
ShellRoot {
  id: shell
  property var panel: null

  QtObject {
    id: fakeBar
    property string position: "top"
    property int barSize: 30
    property bool vertical: false
    property var activePopout: null
    property color barForeground: Commons.Color.foreground
    property color urgent: "red"
    property string fontFamily: Commons.Style.font.family
    property bool foregroundAnimationEnabled: false
    property int iconSize: 16
    property bool sizeHorizontal: true
    property var iconSlot: null
    property var iconCanvas: null
    function showTooltip(item, text) {}
    function hideTooltip(item) {}
    function requestPopout(k) { activePopout = k }
    function releasePopout(k) { if (activePopout === k) activePopout = null }
    function run(cmd) { console.log("CHECK ran " + JSON.stringify(cmd)) }
    function moduleWidgets(name) { return [] }
  }

  FloatingWindow {
    id: host
    implicitWidth: 400
    implicitHeight: 40
    visible: true
  }

  function find(item, name) {
    if (!item) return null
    if (item.objectName === name) return item
    var kids = item.children || []
    for (var i = 0; i < kids.length; i++) {
      var hit = find(kids[i], name)
      if (hit) return hit
    }
    return null
  }

  // Shown means: visible all the way up, and the product of every opacity
  // on the way is 1.
  function seen(item) {
    var op = 1
    for (var it = item; it; it = it.parent) {
      if (!it.visible) return "hidden at " + it
      op *= it.opacity
    }
    return op > 0.999 ? "yes" : "opacity " + op.toFixed(3)
  }

  Component.onCompleted: {
    Commons.Color.accent   // start the theme load
    var c = Qt.createComponent("file://$s/oc/Panel.qml", Component.PreferSynchronous)
    if (c.status !== Component.Ready) { console.log("CHECK fail load: " + c.errorString()); Qt.quit(); return }
    panel = c.createObject(host.contentItem, { bar: fakeBar })
    if (!panel) { console.log("CHECK fail create"); Qt.quit(); return }
    openTimer.start()
  }

  Timer { id: openTimer; interval: 1200; onTriggered: { shell.panel.open(); checkTimer.start() } }

  Timer {
    id: checkTimer
    interval: 2500
    onTriggered: {
      var p = shell.panel
      var card = p.card
      var body = p.bodyItem
      console.log("CHECK socket " + (p.socketPath === "$sock"))
      console.log("CHECK alive " + p.alive)
      console.log("CHECK open " + (p.opened && card.open && card.visible))
      console.log("CHECK body " + (!!body && body.visible))
      console.log("CHECK height " + (card.contentHeight > 300))
      var names = ["ocGlance", "ocKeys"]
      for (var i = 0; i < names.length; i++) {
        var it = shell.find(body, names[i])
        console.log("CHECK seen " + names[i] + " " + (it ? shell.seen(it) : "missing"))
      }
      console.log("CHECK seen page " + (p.currentPage ? shell.seen(p.currentPage) : "missing"))
      console.log("CHECK seen tabs " + (p.tabs ? shell.seen(p.tabs) : "missing"))
      var g = shell.find(body, "ocGlance")
      console.log("CHECK headline " + (!!g && g.headline.length > 0))
      console.log("CHECK bar " + (p.barText.length > 0))
      p.close()
      closeTimer.start()
    }
  }

  Timer {
    id: closeTimer
    interval: 1200
    onTriggered: {
      var p = shell.panel
      console.log("CHECK closed " + (!p.opened && !p.card.open && !p.card.visible))
      console.log("CHECK unloaded " + (p.bodyItem === null))
      offlineTimer.start()
    }
  }

  // The fake daemon stops at 7 s: the panel reopens on NO CARRIER.
  Timer {
    id: offlineTimer
    interval: 4500
    onTriggered: { shell.panel.open(); carrierTimer.start() }
  }

  Timer {
    id: carrierTimer
    interval: 2500
    onTriggered: {
      var p = shell.panel
      console.log("CHECK offline " + !p.alive)
      var nc = shell.find(p.bodyItem, "ocNoCarrier")
      console.log("CHECK seen ocNoCarrier " + (nc ? shell.seen(nc) : "missing"))
      console.log("CHECK no glance " + !(shell.find(p.bodyItem, "ocGlance") || {}).visible)
      p.close()
      Qt.quit()
    }
  }
}
QML

log="$(cd "$s" && env -u WAYLAND_DISPLAY -u HYPRLAND_INSTANCE_SIGNATURE -u DISPLAY \
       -u QT_QPA_PLATFORMTHEME -u XDG_CONFIG_HOME -u XDG_CACHE_HOME -u XDG_STATE_HOME -u XDG_DATA_HOME \
       HOME="$home" XDG_RUNTIME_DIR="$s/run" QT_QPA_PLATFORM=offscreen \
       timeout 40 quickshell -p "$s/cfg" 2>&1)"
[ -n "${OC_CHECK_LOG:-}" ] && { printf "%s\n" "$log" >&2; cat "$s/fake.log" >&2; }
out="$(sed -n 's/.*CHECK //p' <<<"$log")"
printf '%s\n' "$out" | sed 's/^/  /'
# The fake daemon must have been asked for nothing but the subscription.
asked="$(sed -n 's/^FAKE got //p' "$s/fake.log" | sort -u | tr '\n' ' ')"
echo "  daemon asked: ${asked:-nothing}"
[ "$asked" = "subscribe " ] || { echo "realshell-check: FAILED, the panel asked the daemon for more than a subscription: $asked" >&2; exit 1; }
# Any QML warning or error fails the check. Expected here and nowhere else:
# no Hyprland to connect to, the offscreen platform refusing the input mask
# Quickshell sets on every window it makes, and the socket's own log of the
# fake daemon going away (closed, then not there on each retry).
warns="$(sed 's/\x1b\[[0-9;]*m//g' <<<"$log" | grep -E 'WARN|ERROR|CRIT|FATAL' \
  | grep -v -e 'HYPRLAND_INSTANCE_SIGNATURE is unset' -e 'This plugin does not support setting window masks' \
    -e 'quickshell.io.socket: Socket error for Socket(.*) QLocalSocket::\(PeerClosedError\|ServerNotFoundError\)$')"
[ -z "$warns" ] || { printf '%s\n' "$warns" >&2; echo "realshell-check: FAILED, Quickshell logged warnings" >&2; exit 1; }
want() { grep -qxF -- "$1" <<<"$out" || { echo "realshell-check: FAILED, expected '$1'" >&2; exit 1; }; }
for w in "socket true" "alive true" "open true" "body true" "height true" "seen ocGlance yes" "seen ocKeys yes" \
  "seen page yes" "seen tabs yes" "headline true" "bar true" "closed true" "unloaded true" \
  "offline true" "seen ocNoCarrier yes" "no glance true"; do want "$w"; done
echo "realshell-check: passed (real Quickshell, KeyboardPanel and qs.Commons; theme $(cat "$state/theme.name" 2>/dev/null))"
