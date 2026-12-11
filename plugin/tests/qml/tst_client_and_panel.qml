import QtQuick
import QtTest
import Quickshell.Hyprland
import "../.." as Oc

Item {
  id: stage
  width: 600
  height: 700

  QtObject {
    id: fakeBar
    property color barForeground: "#c0caf5"
    property color urgent: "#f7768e"
    property string fontFamily: "monospace"
    function moduleWidgets(name) {
      return name === "qqq.oc" ? [mon1, mon2] : []
    }
  }

  Oc.Panel { id: mon1; bar: fakeBar; testScreenName: "DP-1" }
  Oc.Panel { id: mon2; bar: fakeBar; testScreenName: "HDMI-A-1" }

  TestCase {
    name: "ocClientAndPanel"
    when: windowShown

    function sentMessages() {
      var out = []
      var raw = Oc.Client.socket.written
      for (var i = 0; i < raw.length; i++) {
        out.push(JSON.parse(raw[i]))
      }
      return out
    }

    function resetOffline() {
      Oc.Client.retry.stop()
      Oc.Client.disconnect()
      Oc.Client.discardStaged()
      Oc.Client.error = ""
      Oc.Client.keyErrors = ({})
      Oc.Client.socket.clearWritten()
    }

    function connectWithStatus(activeProfile) {
      Oc.Client.retry.stop()
      Oc.Client.disconnect()
      Oc.Client.discardStaged()
      Oc.Client.error = ""
      Oc.Client.keyErrors = ({})
      Oc.Client.socket.clearWritten()
      Oc.Client.connect()
      Oc.Client.socket.deliver({
        event: "status",
        active: activeProfile || "custom",
        confirm_seconds: 20,
        caps: { smu: true, pm_table: true },
        cpu: { mhz_avg: 4563, temp: 71, package_w: 65 },
        gpu: { name: "Arc A580", stock_power_w: 150, reading: { act_mhz: 2400, temp: 52, power_w: 40 } },
        profiles: [
          { name: "stock", tune: {} },
          { name: "custom", tune: {} }
        ]
      })
      Oc.Client.socket.clearWritten()
    }

    function test_1_disconnected_refusal_and_reconnect_subscribe_only() {
      resetOffline()
      verify(!Oc.Client.connected)

      // Both reads and mutations fail immediately while disconnected.
      var readCalled = false
      var readOk = true
      var readErr = ""
      var readId = Oc.Client.request("status", null, function(ok, err) {
        readCalled = true
        readOk = ok
        readErr = err
      })
      verify(readCalled, "read callback fires synchronously")
      compare(readOk, false)
      compare(readErr, "disconnected")
      compare(readId, 0)

      var mutCalled = false
      var mutOk = true
      var mutErr = ""
      var mutId = Oc.Client.request("test-start", { kind: "cpu", seconds: 120 }, function(ok, err) {
        mutCalled = true
        mutOk = ok
        mutErr = err
      })
      verify(mutCalled, "mutation callback fires synchronously")
      compare(mutOk, false)
      compare(mutErr, "disconnected")
      compare(mutId, 0)

      // Safe liveEdit is also refused immediately while disconnected.
      compare(Oc.Client.liveEdit("cpu.epp", "power"), false)
      compare(sentMessages().length, 0)

      // Reconnecting sends ONLY subscribe (never replays refused offline requests).
      Oc.Client.connect()
      var afterConnect = sentMessages()
      compare(afterConnect.length, 1)
      compare(afterConnect[0].cmd, "subscribe")

      // In-flight request fails immediately if the daemon disconnects mid-flight.
      var inflightResult = null
      var reqId = Oc.Client.request("apply", { profile: "stock" }, function(ok, res) {
        inflightResult = { ok: ok, res: res }
      })
      verify(reqId > 0)
      Oc.Client.disconnect()
      verify(inflightResult !== null)
      compare(inflightResult.ok, false)
      compare(inflightResult.res, "disconnected")

      // Reconnecting again sends ONLY subscribe.
      Oc.Client.socket.clearWritten()
      Oc.Client.connect()
      var afterReconnect = sentMessages()
      compare(afterReconnect.length, 1)
      compare(afterReconnect[0].cmd, "subscribe")
    }

    function test_2_concurrent_apply_preserves_inflight_and_failed_edits() {
      connectWithStatus("custom")
      verify(Oc.Client.alive)

      // Stage all-core CO + fast_w + soc_tdc_a.
      Oc.Client.stageEdit("smu.co_all", -15)
      Oc.Client.stageEdit("smu.fast_w", 100)
      Oc.Client.stageEdit("smu.soc_tdc_a", 60)

      // Start Apply: verify wire message contains the submitted 3 keys.
      Oc.Client.applyStaged()
      var msgs = sentMessages()
      compare(msgs.length, 1)
      compare(msgs[0].cmd, "edit")
      compare(msgs[0].apply, true)
      compare(msgs[0].changes["smu.co_all"], -15)
      compare(msgs[0].changes["smu.fast_w"], 100)
      compare(msgs[0].changes["smu.soc_tdc_a"], 60)
      var applyId = msgs[0].id

      // While Apply is in flight (before reply arrives):
      // 1) Stage a brand-new per-core CO edit (e.g. from the other monitor).
      // 2) Update already-submitted smu.co_all to a newer value (-25).
      mon2.stageEdit("smu.co_cores.2", -20)
      mon2.stageEdit("smu.co_all", -25)

      // Reply arrives: smu.fast_w and smu.co_all succeeded; smu.soc_tdc_a failed.
      Oc.Client.socket.deliver({
        id: applyId,
        ok: true,
        result: {
          report: {
            errors: ["soc_tdc: SMU refused"]
          }
        }
      })

      // Only unchanged, successful, submitted key (smu.fast_w) is cleared.
      // Concurrent new key, newer value for submitted key, and failed key survive.
      var remaining = Oc.Client.staged.changes
      compare(remaining["smu.fast_w"], undefined, "submitted, succeeded, unchanged key cleared")
      compare(remaining["smu.co_cores.2"], -20, "concurrent per-core edit preserved")
      compare(remaining["smu.co_all"], -25, "newer concurrent value for submitted key preserved")
      compare(remaining["smu.soc_tdc_a"], 60, "failed submitted key preserved for retry")

      // A refused Apply (ok: false) keeps every staged key intact for retry.
      Oc.Client.socket.clearWritten()
      Oc.Client.applyStaged()
      var retryMsgs = sentMessages()
      compare(retryMsgs.length, 1)
      Oc.Client.socket.deliver({
        id: retryMsgs[0].id,
        ok: false,
        error: "daemon busy"
      })
      compare(Oc.Client.staged.changes["smu.co_cores.2"], -20)
      compare(Oc.Client.staged.changes["smu.co_all"], -25)
      compare(Oc.Client.staged.changes["smu.soc_tdc_a"], 60)
    }

    function test_3_panel_shell_ipc_routes_to_focused_or_open_monitor() {
      connectWithStatus("custom")
      verify(mon1.client === mon2.client, "both panels share one Client singleton")
      mon1.close()
      mon2.close()
      verify(!mon1.opened && !mon2.opened)

      // Hyprland focus is on monitor 2: calling IPC on monitor 1 opens monitor 2.
      Hyprland.focusedMonitor = { name: "HDMI-A-1" }
      mon1.ipc.toggle()
      verify(!mon1.opened, "unfocused monitor 1 stays closed")
      verify(mon2.opened, "focused monitor 2 opens")

      // Focus moves to monitor 1 while monitor 2 is open: IPC targets the open copy.
      Hyprland.focusedMonitor = { name: "DP-1" }
      mon1.ipc.page("cpu")
      verify(!mon1.opened)
      verify(mon2.opened)
      compare(mon2.page, "cpu")

      mon1.ipc.close()
      verify(!mon1.opened && !mon2.opened)

      // Now nothing is open and monitor 1 is focused: open/page routes to monitor 1.
      mon1.ipc.page("gpu")
      verify(mon1.opened)
      compare(mon1.page, "gpu")
      verify(!mon2.opened)

      mon1.ipc.close()
      verify(!mon1.opened)

      // Bar label shows explicit CPU/GPU °C tags and units.
      compare(mon1.barMode, "Temps")
      compare(Oc.Client.alive, true)
      verify(mon1.children.length > 0)
    }

    // The 8500G's SMU state (/run/omarchy-oc/status.json): STAPM reads 0 in
    // the table and at first start, so a profile that sets it cannot be
    // put back. Favourites are the default eco,balanced,performance; here
    // "balanced" sets STAPM.
    function connectWithStapm(activeProfile, pending) {
      resetOffline()
      Oc.Client.connect()
      Oc.Client.socket.deliver({
        event: "status",
        active: activeProfile,
        pending: pending || null,
        confirm_seconds: 10,
        caps: { smu: true, pm_table: true },
        cpu: { mhz_avg: 4563, temp: 71, package_w: 65 },
        gpu: { name: "Arc A580", stock_power_w: 150, reading: { act_mhz: 2400, temp: 52, power_w: 40 } },
        smu: {
          applied: { stapm_w: 110 },
          limits: { stapm_limit: 0.0, fast_limit: 1000.0, slow_limit: 1000.0, tctl_limit: 95.0 },
          stock: { stapm_limit: 0.0, fast_limit: 1000.0, slow_limit: 1000.0, tctl_limit: 95.0 },
          needs_reboot: ["stapm"]
        },
        profiles: [
          { name: "eco", builtin: true, tune: { smu: {} } },
          { name: "balanced", builtin: true, risky: true, tune: { smu: { stapm_w: 100 } } },
          { name: "performance", builtin: true, tune: { smu: {} } }
        ]
      })
      Oc.Client.socket.clearWritten()
    }

    function test_4_bar_right_click_arms_instead_of_applying_an_unrestorable_limit() {
      connectWithStapm("eco")
      mon1.close()
      mon2.close()
      mon1.navigateTo("cpu", "jump")
      compare(mon1.favourites, "eco,balanced,performance")

      mon1.barPressed(Qt.RightButton)
      compare(sentMessages().length, 0, "nothing applied from the bar")
      verify(mon1.opened, "the panel opens")
      compare(mon1.page, "home")
      tryVerify(function() { return mon1.currentPage && mon1.currentPage.armed === "balanced" }, 2000, "the row is armed on Home")

      // A favourite that needs no second click still applies at once.
      mon1.close()
      connectWithStapm("balanced")
      mon1.barPressed(Qt.RightButton)
      var msgs = sentMessages()
      compare(msgs.length, 1)
      compare(msgs[0].cmd, "apply")
      compare(msgs[0].profile, "performance")
      mon1.close()
    }

    function findText(item, pattern) {
      if (!item) return ""
      if (item.text !== undefined && pattern.test(String(item.text))) return String(item.text)
      var kids = [].concat(item.children ? Array.prototype.slice.call(item.children) : [],
        item.data ? Array.prototype.slice.call(item.data) : [], item.contentItem ? [item.contentItem] : [])
      for (var i = 0; i < kids.length; i++) {
        var hit = findText(kids[i], pattern)
        if (hit !== "") return hit
      }
      return ""
    }

    // Every visible button labelled `label`.
    function shownButtons(item, label, out) {
      out = out || []
      if (!item) return out
      if (item.text === label && item.hasCursor !== undefined && item.visible) out.push(item)
      var kids = item.children ? Array.prototype.slice.call(item.children) : []
      if (item.contentItem) kids.push(item.contentItem)
      for (var i = 0; i < kids.length; i++) shownButtons(kids[i], label, out)
      return out
    }

    function test_5_a_keep_window_offers_keep_and_revert() {
      connectWithStapm("balanced", { profile: "balanced", previous: "eco", remaining: 8, kind: "keep", stays: ["stapm"] })
      mon1.open()
      tryVerify(function() { return findText(mon1, /^Keep "/) !== "" }, 2000, "the Keep bar shows")
      compare(findText(mon1, /^Keep "/), "Keep \"Balanced\"? Reverts in 8 s; STAPM stays until reboot · Enter keeps")
      verify(mon1.barKeys().indexOf("keep") >= 0)
      verify(mon1.barKeys().indexOf("revert") >= 0)
      mon1.close()
    }

    function test_6_a_confirm_window_offers_keep_and_no_revert() {
      connectWithStapm("balanced", { profile: "balanced", previous: "eco", remaining: 8, kind: "confirm", stays: ["stapm"] })
      mon1.open()
      tryVerify(function() { return findText(mon1, /confirms in/) !== "" }, 2000, "the bar shows")
      compare(findText(mon1, /confirms in/), "STAPM stays until reboot · confirms in 8 s")
      verify(mon1.barKeys().indexOf("keep") >= 0)
      compare(mon1.barKeys().indexOf("revert"), -1)
      compare(shownButtons(mon1, "pending.revert").length, 0, "no Revert button")
      verify(shownButtons(mon1, "pending.keep").length > 0, "Keep stays")
      mon1.close()
    }
  }
}
