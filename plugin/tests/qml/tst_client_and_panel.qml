import QtQuick
import QtTest
import Quickshell
import Quickshell.Hyprland
import "../.." as Oc
import "../../components" as Parts

Item {
  id: stage
  width: 600
  height: 900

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
  Component { id: stageBar; Parts.StageBar { root: mon1; inPage: true } }
  Component {
    id: sliderOnPage
    Flickable {
      id: sliderScroller
      property alias slider: slider
      property var sent: []
      width: 500
      height: 240
      contentWidth: width
      contentHeight: 700
      Parts.LimitSlider {
        id: slider
        // What it reads of its page.
        host: ({ root: { labelWidth: 96, typeBody: 13, scrollable: false }, strings: mon1.strings, focused: null,
          fontFamily: "monospace", sans: "monospace", small: 12, noteSize: 11, figureColumn: 0, readoutWidth: 170 })
        ro: ({ figure: "50", unit: "", tail: "", kind: "none", changed: false })
        y: 100
        width: 500
        from: 0
        to: 100
        value: 50
        stock: 50
        onMoved: function(v) { sliderScroller.sent = sliderScroller.sent.concat([v]) }
      }
    }
  }
  // The fan curve's editor on a page taller than the panel, which scrolls.
  Component {
    id: curveOnPage
    Flickable {
      id: scroller
      property alias editor: editor
      property var sent: []
      width: 400
      height: 240
      contentWidth: width
      contentHeight: 700
      Parts.CurveEditor {
        id: editor
        width: 400
        height: 228
        points: [[40, 20], [60, 50], [80, 100]]
        onEdited: function(points) { scroller.sent = scroller.sent.concat([points]) }
      }
    }
  }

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
      Oc.Client.socket.clearWritten()
    }

    function connectWithStatus(activeProfile) {
      Oc.Client.retry.stop()
      Oc.Client.disconnect()
      Oc.Client.discardStaged()
      Oc.Client.error = ""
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
    function stapmStatus(activeProfile, pending, alert) {
      return {
        event: "status",
        active: activeProfile,
        pending: pending || null,
        alert: alert || null,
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
      }
    }

    function connectWithStapm(activeProfile, pending, alert) {
      resetOffline()
      Oc.Client.connect()
      Oc.Client.socket.deliver(stapmStatus(activeProfile, pending, alert))
      Oc.Client.socket.clearWritten()
    }

    // The next status of the same connection (the daemon sends one a second).
    function nextStapm(activeProfile, pending, alert) {
      Oc.Client.socket.deliver(stapmStatus(activeProfile, pending, alert))
    }

    // The panel's clock, so a test can let the Keep guard run out.
    property real fakeNow: 100000
    function useFakeClock(panel) {
      fakeNow = 100000
      panel.clock = function() { return fakeNow }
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

    // The object named `name` under `item` (objectName), or null.
    function findNamed(item, name) {
      if (!item) return null
      if (item.objectName === name) return item
      var kids = [].concat(item.children ? Array.prototype.slice.call(item.children) : [],
        item.data ? Array.prototype.slice.call(item.data) : [], item.contentItem ? [item.contentItem] : [])
      for (var i = 0; i < kids.length; i++) {
        var hit = findNamed(kids[i], name)
        if (hit) return hit
      }
      return null
    }
    // Shown: the object and every parent up to the panel visible.
    function shown(name) {
      var o = findNamed(mon1, name)
      return !!o && o.visible === true
    }

    function test_5_a_keep_window_offers_keep_and_revert() {
      connectWithStapm("balanced", { profile: "balanced", previous: "eco", remaining: 8, kind: "keep", stays: ["stapm"] })
      mon1.open()
      tryVerify(function() { return findText(mon1, /^Keep "/) !== "" }, 2000, "the Keep bar shows")
      compare(findText(mon1, /^Keep "/), "Keep \"Balanced\"? Reverts in 8 s; STAPM stays until reboot · Enter keeps")
      verify(mon1.barKeys().indexOf("keep") >= 0)
      verify(mon1.barKeys().indexOf("revert") >= 0)
      verify(shown("ocKeep"), "Keep")
      verify(shown("ocRevert"), "Revert")
      compare(mon1.barText, "KEEP 8s · STAPM stays")
      mon1.close()
    }

    function test_6_a_confirm_window_offers_keep_and_no_revert() {
      connectWithStapm("balanced", { profile: "balanced", previous: "eco", remaining: 8, kind: "confirm", stays: ["stapm"] })
      mon1.open()
      tryVerify(function() { return findText(mon1, /confirms in/) !== "" }, 2000, "the bar shows")
      compare(findText(mon1, /confirms in/), "STAPM stays until reboot · confirms in 8 s")
      verify(mon1.barKeys().indexOf("keep") >= 0)
      compare(mon1.barKeys().indexOf("revert"), -1)
      verify(!shown("ocRevert"), "no Revert button")
      verify(shown("ocKeep"), "Keep stays")
      compare(mon1.barText, "CONFIRMS 8s · STAPM stays")
      // The IPC keep is the daemon's confirm, at once.
      Oc.Client.socket.clearWritten()
      mon1.keep()
      var msgs = sentMessages()
      compare(msgs.length, 1)
      compare(msgs[0].cmd, "confirm", "Keep is the daemon's confirm (Client.keep)")
      mon1.close()
    }

    function keepWindow(remaining) {
      return { profile: "balanced", previous: "eco", remaining: remaining, kind: "keep", stays: [] }
    }

    // Enter with no cursor keeps, but not a window that only just appeared:
    // the press that applied a change must not also keep it.
    function test_11_enter_keeps_only_a_window_that_has_been_shown_a_moment() {
      useFakeClock(mon1)
      connectWithStapm("balanced", keepWindow(9))
      mon1.open()
      tryVerify(function() { return shown("ocKeep") }, 2000, "the Keep bar shows")

      mon1.enterKey()
      compare(sentMessages().length, 0, "Enter in the window's first moment keeps nothing")
      mon1.bodyItem.pendingBar.keep()
      compare(sentMessages().length, 0, "nor does a click on Keep")

      // The countdown ticking is the same window: the wait does not restart.
      fakeNow += 600
      nextStapm("balanced", keepWindow(8))
      fakeNow += 400
      mon1.enterKey()
      var msgs = sentMessages()
      compare(msgs.length, 1)
      compare(msgs[0].cmd, "confirm")

      // A new window waits again.
      Oc.Client.socket.clearWritten()
      nextStapm("performance", { profile: "performance", previous: "balanced", remaining: 10, kind: "keep", stays: [] })
      mon1.enterKey()
      compare(sentMessages().length, 0)
      fakeNow += 1000
      mon1.bodyItem.pendingBar.keep()
      compare(sentMessages().length, 1, "a click on Keep works once the window has been shown")
      mon1.clock = null
      mon1.close()
    }

    // Another Apply in the window, or another overclock opened from it,
    // starts it over: Keep waits again. Pressed at once, it kept settings
    // nobody had seen run.
    function test_44_keep_waits_again_when_the_window_starts_over() {
      useFakeClock(mon1)
      var confirms = function() { return sentMessages().filter(function(m) { return m.cmd === "confirm" }).length }
      var opensWindow = function(profile) {
        var m = sentMessages()
        Oc.Client.socket.deliver({ id: m[m.length - 1].id, ok: true, result: { profile: profile, pending: true, kind: "keep", report: { changed: [], errors: [], notes: [] } } })
      }
      connectWithStapm("balanced", keepWindow(9))
      mon1.open()
      tryVerify(function() { return shown("ocKeep") }, 2000, "the Keep bar shows")
      fakeNow += 1000

      Oc.Client.stageEdit("smu.fast_w", 100)
      Oc.Client.applyStaged()
      mon1.bodyItem.pendingBar.keep()
      compare(confirms(), 0, "the Apply is still on its way")
      opensWindow("balanced")
      mon1.bodyItem.pendingBar.keep()
      nextStapm("balanced", keepWindow(10))
      mon1.enterKey()
      compare(confirms(), 0, "the new settings have only just gone on")
      fakeNow += 1000
      mon1.bodyItem.pendingBar.keep()
      compare(confirms(), 1)

      connectWithStapm("balanced", keepWindow(9))
      fakeNow += 1000
      Oc.Client.applyProfile("performance")
      opensWindow("performance")
      mon1.bodyItem.pendingBar.keep()
      compare(confirms(), 0, "the bar still names the profile before")
      mon1.clock = null
      mon1.close()
    }

    // The cursor over the bars' buttons names its button. With the cursor
    // on Revert, the window running out must not put it on Apply.
    function test_12_the_bar_cursor_never_slides_onto_another_button() {
      useFakeClock(mon1)
      connectWithStapm("balanced", keepWindow(9))
      Oc.Client.stageEdit("smu.fast_w", 100)
      mon1.open()
      tryVerify(function() { return shown("ocKeep") }, 2000, "the Keep bar shows")
      compare(mon1.barKeys().join(","), "keep,revert,discard,apply")
      mon1.moveCursor(1)
      mon1.moveCursor(1)
      compare(mon1.barCursorKey, "revert")

      // The window runs out (the daemon reverted): the pending bar goes.
      fakeNow += 5000
      nextStapm("eco", null)
      compare(mon1.barKeys().join(","), "discard,apply")
      compare(mon1.barCursorKey, "", "the cursor dropped; it is not on Apply")
      Oc.Client.socket.clearWritten()
      mon1.enterKey()
      compare(sentMessages().length, 0, "Enter applies nothing")
      compare(Oc.Client.staged.changes["smu.fast_w"], 100, "the staged edit is still staged")

      // A bar appearing above the cursor leaves it on its button.
      mon1.moveCursor(1)
      mon1.moveCursor(1)
      compare(mon1.barCursorKey, "apply")
      nextStapm("eco", null, "Watchdog: CPU 97 °C, switched to stock")
      compare(mon1.barKeys().join(","), "clear,discard,apply")
      compare(mon1.barCursorKey, "apply")
      Oc.Client.discardStaged()
      mon1.clock = null
      mon1.close()
    }

    // With the cursor on Clear, the alert going away (cleared on another
    // monitor) must not turn the next Enter into Keep.
    function test_13_enter_after_its_button_went_does_nothing() {
      useFakeClock(mon1)
      connectWithStapm("balanced", keepWindow(9), "Watchdog: CPU 97 °C, switched to stock")
      mon1.open()
      tryVerify(function() { return shown("ocKeep") }, 2000, "the Keep bar shows")
      compare(mon1.barKeys().join(","), "clear,keep,revert")
      mon1.moveCursor(1)
      compare(mon1.barCursorKey, "clear")
      fakeNow += 3000
      nextStapm("balanced", keepWindow(6))
      compare(mon1.barCursorKey, "", "the cursor dropped with its button")
      mon1.enterKey()
      compare(sentMessages().length, 0, "the Enter meant for Clear keeps nothing")
      // A second, deliberate Enter is the usual cursor-less Keep.
      mon1.enterKey()
      var msgs = sentMessages()
      compare(msgs.length, 1)
      compare(msgs[0].cmd, "confirm")

      // With the cursor on Revert, Clear going away leaves it on Revert.
      Oc.Client.socket.clearWritten()
      nextStapm("balanced", keepWindow(5), "Watchdog: CPU 97 °C, switched to stock")
      mon1.moveCursor(1)
      mon1.moveCursor(1)
      mon1.moveCursor(1)
      compare(mon1.barCursorKey, "revert")
      nextStapm("balanced", keepWindow(4))
      compare(mon1.barCursorKey, "revert")
      mon1.enterKey()
      msgs = sentMessages()
      compare(msgs.length, 1)
      compare(msgs[0].cmd, "revert")
      mon1.clock = null
      mon1.close()
    }

    function test_7_the_body_exists_only_while_the_panel_is_shown() {
      connectWithStatus("custom")
      mon1.close()
      mon2.close()
      compare(mon1.bodyItem, null, "closed: no glance, page or timers")
      mon1.open()
      verify(mon1.bodyItem !== null)
      verify(shown("ocGlance"), "the glance comes first")
      mon1.close()
      compare(mon1.bodyItem, null)
    }

    function test_8_no_carrier_offers_one_fix_and_never_runs_the_daemon() {
      resetOffline()
      Quickshell.detached = []
      mon1.open()
      verify(shown("ocNoCarrier"), "NO CARRIER")
      verify(!shown("ocGlance"))
      compare(mon1.barKeys().length, 0, "nothing to keep, apply or clear")
      mon1.bodyItem.noCarrier.fix()
      compare(Quickshell.detached.length, 1)
      compare(Quickshell.detached[0][0], "wl-copy", "it copies the start command, it never starts the daemon")
      compare(sentMessages().length, 0)
      mon1.close()
    }

    // Every visible text under `item` equal to `text`.
    function shownTexts(item, text, out) {
      out = out || []
      if (!item) return out
      if (item.text === text && item.visible && out.indexOf(item) < 0) out.push(item)
      var kids = item.children ? Array.prototype.slice.call(item.children) : []
      if (item.contentItem) kids.push(item.contentItem)
      for (var i = 0; i < kids.length; i++) shownTexts(kids[i], text, out)
      return out
    }

    // A sysfs write the daemon reports failed (Model.errorRows) marks its
    // own row "not applied" on the CPU and GPU pages.
    function test_10_failed_sysfs_writes_mark_their_rows() {
      connectWithStatus("custom")
      mon1.ipc.page("cpu")
      compare(shownTexts(mon1.bodyItem, "not applied").length, 0)
      Oc.Client.socket.deliver(Object.assign({}, Oc.Client.status, { last_report: { profile: "custom", report: { errors: ["boost: Permission denied"] } } }))
      tryVerify(function() { return shownTexts(mon1.bodyItem, "not applied").length === 1 }, 2000, "boost says not applied")
      // The GPU page shows its rows only with the card's knobs.
      Oc.Client.socket.deliver({
        event: "status", active: "custom", confirm_seconds: 20,
        caps: { smu: true, pm_table: true, gpu: true },
        cpu: { mhz_avg: 4563, temp: 71, package_w: 65 },
        gpu: { name: "Arc A580", stock_power_w: 150, reading: { act_mhz: 2400, temp: 52, power_w: 40 },
          knobs: { max_mhz: 1800, min_mhz: 600, power_profile: "base", power_profiles: ["base", "power_saving"],
            power_w: 100, power_window_ms: 28000, rp0_mhz: 2400, rpe_mhz: 700, rpn_mhz: 300 } },
        profiles: [{ name: "stock", tune: {} }, { name: "custom", tune: {} }],
        last_report: { profile: "custom", report: { errors: ["max_freq: Invalid argument", "power_profile: EINVAL"] } }
      })
      mon1.ipc.page("gpu")
      tryVerify(function() { return shownTexts(mon1.bodyItem, "not applied").length === 2 }, 2000, "max clock and power profile say not applied")
      mon1.close()
    }

    // Every apply writes the whole profile, and its report names each
    // setting that did not go on. So the marked rows are those of the last
    // one, whoever asked for it: this page, a rule or the CLI.
    function test_66_the_marked_rows_are_those_of_the_last_apply() {
      connectWithStatus("custom")
      mon1.ipc.page("cpu")
      var marks = function() { return shownTexts(mon1.bodyItem, "not applied").length }
      var edit = function(key, value, errors) {
        Oc.Client.liveEdit(key, value)
        Oc.Client.flushLive()
        var sent = sentMessages()
        Oc.Client.socket.deliver({ id: sent[sent.length - 1].id, ok: true,
          result: { profile: "custom", pending: false, report: { changed: [], errors: errors, notes: [] } } })
      }
      var applied = function(profile, errors) {
        Oc.Client.socket.deliver(Object.assign({}, Oc.Client.status, { active: profile,
          last_report: { profile: profile, pending: false, report: { changed: [], errors: errors, notes: [] } } }))
      }
      edit("cpu.boost", false, ["boost: Permission denied"])
      compare(marks(), 1, "before a status says so")
      edit("cpu.epp", "power", [])
      compare(marks(), 0, "the next edit's apply put it on")
      applied("custom", ["boost: Permission denied"])
      compare(marks(), 1, "the CLI's apply")
      applied("stock", [])
      compare(marks(), 0, "a rule's profile went on whole")
      mon1.close()
    }

    // The GPU page lists four programs and counts the rest: nine use the
    // card here.
    function test_21_the_gpu_page_counts_every_program() {
      connectWithStatus("custom")
      var procs = []
      for (var i = 0; i < 9; i++) procs.push({ pid: 100 + i, name: "app" + i, vram_mib: 100 - i, busy: 0 })
      Oc.Client.socket.deliver({
        event: "status", active: "custom", confirm_seconds: 20, caps: { smu: true, pm_table: true, gpu: true },
        cpu: { mhz_avg: 4563, temp: 71, package_w: 65 },
        gpu: { name: "Arc A580", stock_power_w: 150, procs: procs, reading: { act_mhz: 2400, temp: 52, power_w: 40, vram_used_mib: 864 },
          knobs: { max_mhz: 1800, min_mhz: 600, power_profile: "base", power_profiles: ["base"], power_w: 100, rp0_mhz: 2400, rpe_mhz: 700, rpn_mhz: 300 } },
        profiles: [{ name: "stock", tune: {} }, { name: "custom", tune: {} }]
      })
      mon1.ipc.page("gpu")
      tryVerify(function() { return shownTexts(mon1.bodyItem, "app3").length === 1 }, 2000, "the fourth is listed")
      compare(shownTexts(mon1.bodyItem, "app4").length, 0)
      compare(shownTexts(mon1.bodyItem, "+5 more").length, 1)
      mon1.close()
    }

    // One module: the Memory page says what a single channel costs.
    function test_22_the_memory_page_says_one_channel_is_half_the_bandwidth() {
      connectWithStatus("custom")
      mon1.ipc.page("memory")
      var asks = sentMessages().filter(function(m) { return m.cmd === "info" })
      var ask = asks[asks.length - 1]
      var dimm = { populated: true, locator: "DIMM 1", bank_locator: "P0 CHANNEL A", size_mib: 16384, memory_type: "DDR5",
        speed_mts: 6400, configured_speed_mts: 6400, manufacturer: "G Skill", part_number: "F5-6400" }
      Oc.Client.socket.deliver({ id: ask.id, ok: true, result: { mem: { smbios_available: true, total_installed_mib: 16384, dimms: [dimm] } } })
      compare(mon1.currentPage.caption, "16 GiB · DDR5-6400 · single channel")
      compare(shownTexts(mon1.bodyItem, mon1.t("memory.timings") + " " + mon1.t("memory.single") + ".").length, 1, "the note under the table")
      mon1.close()
    }

    // Opening the panel built its page twice and threw the first away; each
    // copy asked for info.json twice.
    function test_23_opening_a_page_builds_it_once() {
      connectWithStatus("custom")
      mon1.ipc.page("memory")
      compare(sentMessages().filter(function(m) { return m.cmd === "info" }).length, 1)
      Oc.Client.socket.clearWritten()
      mon1.ipc.page("gpu")
      compare(sentMessages().filter(function(m) { return m.cmd === "info" }).length, 1, "a page change too")

      // Opened while the daemon is away, the page is built when it is back.
      mon1.close()
      resetOffline()
      mon1.ipc.page("memory")
      compare(mon1.currentPage, null)
      Oc.Client.connect()
      Oc.Client.socket.deliver(forkStatus("eco"))
      compare(mon1.currentPage.caption, "")
      compare(sentMessages().filter(function(m) { return m.cmd === "info" }).length, 1)
      mon1.close()
    }

    // Running `activeProfile`: the built-in "eco", or one of its `copies`.
    function forkStatus(activeProfile, copies) {
      return {
        event: "status",
        active: activeProfile,
        confirm_seconds: 20,
        caps: { smu: true, pm_table: true },
        cpu: { mhz_avg: 4563, temp: 71, package_w: 65 },
        gpu: { name: "Arc A580", stock_power_w: 150, reading: { act_mhz: 2400, temp: 52, power_w: 40 } },
        profiles: [{ name: "eco", builtin: true, tune: {} }]
          .concat((copies || []).map(function(n) { return { name: n, tune: { cpu: { boost: false } } } }))
      }
    }
    function connectOnEco(copies) {
      resetOffline()
      Oc.Client.connect()
      Oc.Client.socket.deliver(forkStatus("eco", copies))
      Oc.Client.socket.clearWritten()
    }
    // The daemon's reply to an edit, naming the profile it went into.
    function editReply(msg, profile) {
      Oc.Client.socket.deliver({ id: msg.id, ok: true, result: { profile: profile, report: { changed: [], errors: [], notes: [] } } })
    }

    // An edit of a built-in makes a copy, which the next status shows
    // running up to a second later. A change made in that second goes into
    // the copy: sent to the built-in it would make a second copy, without
    // the first change, and run that one.
    function test_14_a_quick_second_change_goes_into_the_first_ones_copy() {
      connectOnEco()
      Oc.Client.liveEdit("cpu.epp", "power")
      Oc.Client.flushLive()
      var msgs = sentMessages()
      compare(msgs.length, 1)
      compare(msgs[0].profile, "eco")
      editReply(msgs[0], "custom")

      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.flushLive()
      msgs = sentMessages()
      compare(msgs.length, 2)
      compare(msgs[1].profile, "custom")
      editReply(msgs[1], "custom")

      // The same for a staged change and its Apply.
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.applyStaged()
      msgs = sentMessages()
      compare(msgs.length, 3)
      compare(msgs[2].profile, "custom")
      compare(msgs[2].apply, true)

      // Back on the built-in, an edit of it is a new copy again.
      editReply(msgs[2], "custom")
      Oc.Client.socket.deliver(forkStatus("custom", ["custom"]))
      Oc.Client.socket.deliver(forkStatus("eco", ["custom"]))
      Oc.Client.liveEdit("cpu.epp", "power")
      Oc.Client.flushLive()
      compare(sentMessages()[3].profile, "eco")
      Oc.Client.discardStaged()
    }

    // Until the reply is in, nobody knows the copy's name: what is changed
    // meanwhile waits for it.
    function test_15_changes_wait_for_the_reply_that_names_the_copy() {
      connectOnEco()
      Oc.Client.liveEdit("cpu.epp", "power")
      Oc.Client.flushLive()
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.flushLive()
      Oc.Client.applyStaged()
      var msgs = sentMessages()
      compare(msgs.length, 1, "nothing goes to the built-in while its copy is being made")

      editReply(msgs[0], "custom")
      msgs = sentMessages()
      compare(msgs.length, 2)
      compare(msgs[1].profile, "custom")
      compare(msgs[1].changes["cpu.boost"], false)
      editReply(msgs[1], "custom")
      msgs = sentMessages()
      compare(msgs.length, 3)
      compare(msgs[2].profile, "custom")
      compare(msgs[2].apply, true)
      compare(msgs[2].changes["smu.fast_w"], 90)
      editReply(msgs[2], "custom")
      wait(300)
      compare(sentMessages().length, 3, "each change went out once")

      // Staging more takes the press back: it was for what was staged then.
      connectOnEco()
      Oc.Client.liveEdit("cpu.epp", "power")
      Oc.Client.flushLive()
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.applyStaged()
      Oc.Client.stageEdit("smu.fast_w", 120)
      editReply(sentMessages()[0], "custom")
      compare(sentMessages().length, 1)
      compare(Oc.Client.staged.changes["smu.fast_w"], 120)
      Oc.Client.discardStaged()

      // A connection lost meanwhile drops what waited.
      connectOnEco()
      Oc.Client.liveEdit("cpu.epp", "power")
      Oc.Client.flushLive()
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.applyStaged()
      Oc.Client.disconnect()
      Oc.Client.socket.clearWritten()
      Oc.Client.connect()
      Oc.Client.socket.deliver(forkStatus("eco"))
      msgs = sentMessages()
      compare(msgs.length, 1)
      compare(msgs[0].cmd, "subscribe")
      Oc.Client.discardStaged()
    }

    // OC-6: opening a copy the owner already has is a switch, not a fork:
    // the changes staged on the built-in stay aimed at it.
    function test_16_opening_an_older_copy_leaves_the_stage_where_it_was_made() {
      connectOnEco(["custom", "custom-2"])
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.socket.deliver(forkStatus("custom-2", ["custom", "custom-2"]))
      compare(Oc.Client.staged.profile, "eco")
      Oc.Client.discardStaged()

      // A live edit that makes a copy takes the stage along.
      connectOnEco(["custom"])
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.liveEdit("cpu.epp", "power")
      Oc.Client.flushLive()
      editReply(sentMessages()[0], "custom-2")
      Oc.Client.socket.deliver(forkStatus("custom-2", ["custom", "custom-2"]))
      compare(Oc.Client.staged.profile, "custom-2")
      Oc.Client.discardStaged()
    }

    // Deleting a profile leaves nothing staged for it. The next copy the
    // daemon makes gets its name, and got those changes offered to Apply.
    function test_65_what_was_staged_for_a_deleted_profile_goes_with_it() {
      connectOnEco(["custom", "custom-2"])
      Oc.Client.socket.deliver(forkStatus("custom-2", ["custom", "custom-2"]))
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.socket.deliver(forkStatus("eco", ["custom", "custom-2"]))
      compare(Oc.Client.staged.profile, "custom-2", "it stays with its profile")
      Oc.Client.socket.deliver(forkStatus("eco", ["custom"]))
      // A copy of eco by the same name.
      Oc.Client.socket.deliver(forkStatus("custom-2", ["custom", "custom-2"]))
      compare(Object.keys(Oc.Client.staged.changes).join(), "")

      // Deleted while the connection was down.
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.socket.connected = false
      Oc.Client.connect()
      Oc.Client.socket.deliver(forkStatus("eco", ["custom"]))
      compare(Object.keys(Oc.Client.staged.changes).join(), "")

      // A copy the statuses do not list yet is not a deleted one.
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.socket.clearWritten()
      Oc.Client.liveEdit("cpu.epp", "power")
      Oc.Client.flushLive()
      editReply(sentMessages()[0], "custom-2")
      Oc.Client.socket.deliver(forkStatus("eco", ["custom"]))
      compare(Oc.Client.staged.profile, "custom-2")
      Oc.Client.discardStaged()
    }

    // Changes staged on an own profile stay on it when a built-in takes
    // over (OC-6): the Apply tip names that profile, not a copy of the
    // built-in, which they do not go into.
    function test_17_the_apply_tip_names_where_the_changes_go() {
      connectOnEco()
      var bar = createTemporaryObject(stageBar, stage)
      Oc.Client.stageEdit("smu.fast_w", 90)
      verify(/go into Custom/.test(bar.applyTip), bar.applyTip)

      Oc.Client.discardStaged()
      Oc.Client.socket.deliver(forkStatus("mine", ["mine"]))
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.socket.deliver(forkStatus("eco", ["mine"]))
      compare(bar.applyText, "Apply to \"mine\"")
      compare(bar.applyTip, bar.applyText)
      Oc.Client.discardStaged()

      // Staged on the built-in, and the owner's profile runs since: still
      // into a copy.
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.socket.deliver(forkStatus("mine", ["mine"]))
      compare(bar.applyText, "Apply to Custom")
      compare(bar.applyTip, bar.applyText)
      Oc.Client.discardStaged()

      // "custom" has edits already: the daemon makes "custom-2".
      Oc.Client.socket.deliver(forkStatus("eco", ["custom"]))
      Oc.Client.stageEdit("smu.fast_w", 90)
      compare(bar.applyText, "Apply to custom-2")
      verify(/go into custom-2,/.test(bar.applyTip), bar.applyTip)
      Oc.Client.discardStaged()
    }

    // The foot of the CPU and GPU pages says where the last change was
    // saved, until the daemon reports something else.
    function test_48_the_foot_names_the_copy_a_change_went_into_data() {
      return [{ tag: "cpu" }, { tag: "gpu" }]
    }
    function test_48_the_foot_names_the_copy_a_change_went_into(data) {
      connectWithStatus("custom")
      Oc.Client.socket.deliver(Object.assign(forkStatus("eco", ["custom"]), { message: "Applied \"eco\" by request" }))
      mon1.ipc.page(data.tag)
      var page = mon1.currentPage
      var line = (data.tag === "cpu" ? page.strings.t("cpu.clock.max") : page.strings.t("gpu.max_clock")) + " → 2200 MHz · saved to custom-2"
      page.edit(data.tag + ".max_mhz", 2200)
      compare(shownTexts(page, line).length, 1)
      Oc.Client.flushLive()
      editReply(sentMessages().filter(function(m) { return m.cmd === "edit" })[0], "custom-2")
      var s = Object.assign(forkStatus("custom-2", ["custom", "custom-2"]), { message: "Applied \"custom-2\"" })
      s.profiles.filter(function(p) { return p.name === "custom-2" })[0].tune = { [data.tag]: { max_mhz: 2200 } }
      Oc.Client.socket.deliver(s)
      compare(shownTexts(page, line).length, 1, "still there")
      Oc.Client.socket.deliver(Object.assign(forkStatus("eco", ["custom", "custom-2"]), { message: "Applied \"eco\"" }))
      compare(shownTexts(page, line).length, 0)
      mon1.close()
    }

    // A profile opened by hand, or gone back to, runs from the daemon's
    // answer on; a status says so up to a second later. A change in that
    // time went into the profile before it, and off a built-in its copy
    // took over from the profile just opened.
    function test_31_a_change_right_after_a_switch_goes_to_the_new_profile() {
      var last = function() { var m = sentMessages(); return m[m.length - 1] }
      var edits = function() { return sentMessages().filter(function(m) { return m.cmd === "edit" }) }
      connectOnEco(["custom", "mine"])
      Oc.Client.applyProfile("mine")
      var opened = last()
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.flushLive()
      compare(edits().length, 0, "it waits for the switch")
      editReply(opened, "mine")
      tryVerify(function() { return edits().length === 1 }, 2000)
      compare(edits()[0].profile, "mine")
      editReply(edits()[0], "mine")
      Oc.Client.stageEdit("smu.fast_w", 90)
      compare(Oc.Client.staged.profile, "mine", "a staged change too")
      Oc.Client.discardStaged()

      // Revert goes back to the profile before the window.
      var s = forkStatus("mine", ["custom", "mine"])
      s.pending = { profile: "mine", previous: "custom", remaining: 9, kind: "keep", stays: [] }
      Oc.Client.socket.deliver(s)
      Oc.Client.revert()
      editReply(last(), "custom")
      Oc.Client.liveEdit("cpu.boost", true)
      Oc.Client.flushLive()
      compare(edits()[1].profile, "custom")
      editReply(edits()[1], "custom")

      // Apply on a set that belongs to another profile opens that one.
      Oc.Client.socket.deliver(forkStatus("mine", ["custom", "mine"]))
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.socket.deliver(forkStatus("eco", ["custom", "mine"]))
      Oc.Client.applyStaged()
      editReply(last(), "mine")
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.flushLive()
      compare(edits()[3].profile, "mine")

      // A change saved into a profile that is not running opens nothing.
      Oc.Client.socket.deliver(forkStatus("eco", ["custom", "mine"]))
      Oc.Client.request("edit", { profile: "mine", changes: { "cpu.boost": true } }, null)
      Oc.Client.socket.deliver({ id: last().id, ok: true, result: { profile: "mine", pending: false, applied: false,
        report: { changed: [], errors: [], notes: [] } } })
      compare(Oc.Client.target, "eco")
      Oc.Client.discardStaged()
    }

    // Changes wait 250 ms to go out as one. One made just before a switch
    // was sent to the profile switched to.
    function test_32_a_change_right_before_a_switch_stays_on_its_profile() {
      var asked = function() {
        return sentMessages().map(function(m) {
          return m.cmd + (m.args && m.args.profile ? " " + m.args.profile : m.profile ? " " + m.profile : "")
        }).filter(function(m) { return !/^(info|status)/.test(m) }).join(", ")
      }
      connectOnEco(["custom", "mine"])
      Oc.Client.socket.deliver(forkStatus("custom", ["custom", "mine"]))
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.applyProfile("mine")
      compare(asked(), "edit custom")
      editReply(sentMessages()[0], "custom")
      compare(asked(), "edit custom, apply mine")

      // Revert.
      connectOnEco(["custom", "mine"])
      var s = forkStatus("mine", ["custom", "mine"])
      s.pending = { profile: "mine", previous: "custom", remaining: 9, kind: "keep", stays: [] }
      Oc.Client.socket.deliver(s)
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.revert()
      editReply(sentMessages()[0], "mine")
      compare(asked(), "edit mine, revert")

      // Apply on a set that belongs to another profile.
      connectOnEco(["custom", "mine"])
      Oc.Client.socket.deliver(forkStatus("mine", ["custom", "mine"]))
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.socket.deliver(forkStatus("eco", ["custom", "mine"]))
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.applyStaged()
      compare(asked(), "edit eco", "Apply waits for the copy")
      editReply(sentMessages()[0], "custom-2")
      compare(asked(), "edit eco, edit mine")
      Oc.Client.discardStaged()

      // A rule or the watchdog opens another one.
      connectOnEco(["custom", "mine"])
      Oc.Client.socket.deliver(forkStatus("custom", ["custom", "mine"]))
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.socket.deliver(forkStatus("mine", ["custom", "mine"]))
      Oc.Client.flushLive()
      compare(asked(), "edit custom")
      editReply(sentMessages()[0], "custom")

      // Also while the change before has no answer yet: the daemon has it
      // wait for the rule's switch, and only saves it then.
      var saved = function(m) { Oc.Client.socket.deliver({ id: m.id, ok: true, result: { profile: "custom", applied: false } }) }
      connectOnEco(["custom", "mine"])
      Oc.Client.socket.deliver(forkStatus("custom", ["custom", "mine"]))
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.flushLive()
      Oc.Client.liveEdit("cpu.epp", "power")
      Oc.Client.socket.deliver(forkStatus("mine", ["custom", "mine"]))
      saved(sentMessages()[0])
      Oc.Client.flushLive()
      compare(asked(), "edit custom, edit custom")
      saved(sentMessages()[1])

      // With an Apply behind it.
      connectOnEco(["custom", "mine"])
      Oc.Client.socket.deliver(forkStatus("custom", ["custom", "mine"]))
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.flushLive()
      Oc.Client.liveEdit("cpu.epp", "power")
      Oc.Client.applyStaged()
      Oc.Client.socket.deliver(forkStatus("mine", ["custom", "mine"]))
      saved(sentMessages()[0])
      compare(asked(), "edit custom, edit custom, edit custom")
      compare(sentMessages()[2].changes, { "smu.fast_w": 90 })
      saved(sentMessages()[1])
      editReply(sentMessages()[2], "custom")

      // On a built-in it has to wait: the answer names the copy.
      connectOnEco(["custom", "mine"])
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.flushLive()
      Oc.Client.liveEdit("cpu.epp", "power")
      Oc.Client.socket.deliver(forkStatus("mine", ["custom", "mine"]))
      compare(asked(), "edit eco")
      editReply(sentMessages()[0], "custom-2")
      Oc.Client.flushLive()
      compare(asked(), "edit eco, edit custom-2")
      editReply(sentMessages()[1], "custom-2")
    }

    // The daemon syncs its files before it answers, which takes a while on
    // a busy disk. A change staged in that time was aimed at the profile
    // before, and its Apply put that one back on.
    function test_40_a_change_staged_while_a_profile_opens_goes_into_it() {
      var last = function() { var m = sentMessages(); return m[m.length - 1] }
      connectOnEco(["custom", "mine"])
      Oc.Client.applyProfile("mine")
      var opened = last()
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.applyStaged()
      editReply(opened, "mine")
      compare(last().apply, true)
      compare(last().profile, "mine")
      editReply(last(), "mine")

      // The same on the way back.
      var s = forkStatus("mine", ["custom", "mine"])
      s.pending = { profile: "mine", previous: "custom", remaining: 9, kind: "keep", stays: [] }
      Oc.Client.socket.deliver(s)
      Oc.Client.revert()
      Oc.Client.stageEdit("smu.fast_w", 95)
      editReply(last(), "custom")
      compare(Oc.Client.staged.profile, "custom")
      Oc.Client.discardStaged()

      // Refused, the change is for what still runs. One staged before the
      // click stays with its own profile.
      Oc.Client.socket.deliver(forkStatus("custom", ["custom", "mine"]))
      Oc.Client.applyProfile("mine")
      Oc.Client.stageEdit("smu.fast_w", 95)
      Oc.Client.socket.deliver({ id: last().id, ok: false, error: "stop the test first" })
      compare(Oc.Client.staged.profile, "custom")
      Oc.Client.applyProfile("mine")
      editReply(last(), "mine")
      compare(Oc.Client.staged.profile, "custom")
      Oc.Client.discardStaged()
    }

    // With the daemon still busy with the change before, a change went into
    // the profile opened after it, and an Apply came after that profile and
    // took over from it.
    function test_42_what_waits_for_a_reply_keeps_its_order() {
      var asked = function() {
        return sentMessages().map(function(m) { return m.cmd + " " + m.profile + (m.changes ? " " + Object.keys(m.changes) : "") })
      }
      connectOnEco(["custom", "mine"])
      Oc.Client.socket.deliver(forkStatus("custom", ["custom", "mine"]))
      Oc.Client.liveEdit("gpu.max_mhz", 2000)
      Oc.Client.flushLive()
      Oc.Client.liveEdit("cpu.boost", false)
      Oc.Client.stageEdit("smu.fast_w", 90)
      Oc.Client.applyStaged()
      Oc.Client.applyProfile("mine")
      Oc.Client.liveEdit("cpu.epp", "power")
      compare(asked().join(", "), "edit custom gpu.max_mhz")
      compare(Oc.Client.inflightChanges["cpu.boost"], false, "the pages go on showing what waits")
      for (var i = 0; i < 4; i++) editReply(sentMessages()[i], i < 3 ? "custom" : "mine")
      tryVerify(function() { return asked().length === 5 }, 2000)
      compare(asked().slice(1).join(", "), "edit custom cpu.boost, edit custom smu.fast_w, apply mine, edit mine cpu.epp")
      compare(sentMessages()[2].apply, true)
    }

    // Changes that need no Apply wait up to 250 ms to go out as one. Sent
    // after an Apply pressed in that time, one was inside its Keep window
    // and a Revert undid it too, or it put an older value of the same
    // setting over the applied one.
    function test_41_what_was_changed_before_an_apply_goes_out_before_it() {
      var edits = function() {
        return sentMessages().filter(function(m) { return m.cmd === "edit" }).map(function(m) { return (m.apply ? "apply " : "live ") + JSON.stringify(m.changes) })
      }
      connectOnEco(["mine"])
      Oc.Client.socket.deliver(forkStatus("mine", ["mine"]))
      Oc.Client.edit("smu.fast_w", 90)
      Oc.Client.edit("cpu.boost", false)
      Oc.Client.applyStaged()
      compare(edits()[0], 'live {"cpu.boost":false}')
      editReply(sentMessages()[0], "mine")
      compare(edits()[1], 'apply {"smu.fast_w":90}')
      editReply(sentMessages()[1], "mine")

      // The older value of the same setting does not go out at all.
      Oc.Client.edit("gpu.power_w", 145)
      Oc.Client.edit("gpu.power_w", 170)
      Oc.Client.applyStaged()
      editReply(sentMessages()[2], "mine")
      wait(300)
      compare(edits().slice(2).join(", "), 'apply {"gpu.power_w":170}')
      Oc.Client.discardStaged()
    }

    function dragPoint(ed, x, y, toX, toY) {
      mousePress(ed, x, y)
      for (var i = 1; i <= 10; i++) mouseMove(ed, x + (toX - x) * i / 10, y + (toY - y) * i / 10, 10, Qt.LeftButton)
      mouseRelease(ed, toX, toY)
    }

    // A point dragged up or down on a page that scrolls: the page took the
    // drag over after a few pixels, and the point, neither sent nor put
    // back, then followed the pointer with no button held.
    function test_18_a_curve_point_dragged_up_moves_and_the_page_does_not() {
      var page = createTemporaryObject(curveOnPage, stage)
      var ed = page.editor
      var x = ed.xOf(60), y = ed.yOf(50)
      mousePress(ed, x, y)
      for (var i = 1; i <= 10; i++) mouseMove(ed, x, y - 4 * i, 10, Qt.LeftButton)
      mouseRelease(ed, x, y - 40)
      compare(page.contentY, 0, "the page stays")
      compare(ed.dragIndex, -1, "the drag is over")
      compare(page.sent.length, 1, "the new curve went out once")
      verify(page.sent[0][1][1] > 60, JSON.stringify(page.sent))

      // A drag cut short (the page hides the editor while omarchy-fand is
      // away) puts the point back and sends nothing.
      ed.draft = null
      mousePress(ed, x, y)
      mouseMove(ed, x, y - 40, 10, Qt.LeftButton)
      verify(ed.shown[1][1] > 60)
      ed.visible = false
      compare(ed.dragIndex, -1)
      compare(ed.shown[1][1], 50)
      mouseRelease(page, x, y - 40)
      compare(page.sent.length, 1)
    }

    // The same for a slider: a drag that drifted off its row let go of the
    // knob half-way.
    function test_19_a_slider_drag_that_drifts_stays_on_the_slider() {
      var page = createTemporaryObject(sliderOnPage, stage)
      var bar = page.slider
      mousePress(bar, 150, 12)
      var before = page.sent[0]
      for (var i = 1; i <= 20; i++) mouseMove(bar, 150 + 4 * i, 12 - 2 * i, 10, Qt.LeftButton)
      verify(bar.dragging, "still on the knob")
      mouseRelease(bar, 230, -28)
      verify(!bar.dragging)
      compare(page.contentY, 0, "the page stays")
      verify(page.sent[page.sent.length - 1] - before > 30, JSON.stringify(page.sent))
    }

    // omarchy-fand's status for a CPU and a GPU fan with a curve each.
    function fandStatus() {
      var fan = function(id, kind) {
        return { id: id, role: id, kind: kind, label: id.toUpperCase() + " fan", connected: true, calibrated: true, responsive: true,
          rpm: 900, percent: 40, max_rpm: 2000 }
      }
      var sensor = function(id) { return { id: id, label: id.toUpperCase(), temp: 50, held: 50, ok: true, critical: 95 } }
      return {
        mode: "curve", profile: "custom", profiles: [{ id: "balanced", label: "Balanced" }, { id: "custom", label: "Custom" }],
        fans: [fan("cpu", "pwm"), fan("gpu", "gpu")], sensors: [sensor("cpu"), sensor("gpu")],
        curves: { cpu: { cpu: [[40, 20], [60, 50], [80, 100]] }, gpu: { gpu: [[50, 0], [70, 40], [90, 90]] } },
        tuning: { ramp_up: 30, ramp_down: 5, hysteresis: 2 }
      }
    }

    // A changed curve shows as a draft until omarchy-fand has it. Picking
    // another fan before that must show that fan's own curve: the draft
    // would else be saved as the other fan's with the next change.
    function test_20_a_curve_draft_stays_with_its_fan() {
      connectWithStatus("custom")
      mon1.ipc.page("fans")
      var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "fans" })[0] }
      tryVerify(function() { return asked() !== undefined }, 2000, "the page asks omarchy-fand")
      Oc.Client.socket.deliver({ id: asked().id, ok: true, result: fandStatus() })
      var page = mon1.currentPage
      var ed = page.focusables.filter(function(f) { return f && f.draft !== undefined })[0]
      compare(ed.shown[1][1], 50)
      Oc.Client.socket.clearWritten()

      ed.keyPoint = 1
      ed.keyMode = "duty"
      ed.keyStep(1)
      compare(ed.shown[1][1], 55, "the draft")
      page.pickFan(1)
      compare(JSON.stringify(ed.shown), "[[50,0],[70,40],[90,90]]", "the GPU fan's own curve")

      ed.keyPoint = 1
      ed.keyStep(1)
      var edit = sentMessages().filter(function(m) { return m.cmd === "edit" })[0]
      editReply(edit, "custom")
      edit = sentMessages().filter(function(m) { return m.cmd === "edit" })[1]
      compare(JSON.stringify(edit.changes["fans.curves"]),
        JSON.stringify({ cpu: { cpu: [[40, 20], [60, 55], [80, 100]] }, gpu: { gpu: [[50, 0], [70, 45], [90, 90]] } }))
      mon1.close()
    }

    // A fan edit made while a profile opens went into the profile before it;
    // off a built-in its copy then took over from the one just opened.
    function test_45_a_fan_edit_waits_for_the_profile_being_opened() {
      connectOnEco(["custom", "mine"])
      mon1.ipc.page("fans")
      var asked = function(cmd) { return sentMessages().filter(function(m) { return m.cmd === cmd }) }
      tryVerify(function() { return asked("fans").length > 0 }, 2000, "the page asks omarchy-fand")
      Oc.Client.socket.deliver({ id: asked("fans")[0].id, ok: true, result: fandStatus() })
      Oc.Client.applyProfile("mine")
      mon1.currentPage.chooseCurve("cool")
      mon1.currentPage.chooseCurve("silent")
      compare(asked("edit").length, 0)
      editReply(asked("apply")[0], "mine")
      compare(asked("edit").length, 1)
      editReply(asked("edit")[0], "mine")
      compare(asked("edit").map(function(m) { return m.profile + " " + m.changes["fans.profile"] }).join(", "), "mine cool, mine silent")
      editReply(asked("edit")[1], "mine")
      mon1.close()
    }

    // The curve asked for last is the one that runs, and the one the profile
    // has. A tab picked while the change before it was still out was measured
    // against the curves from before that one: picked back it did nothing,
    // and picked again it went to omarchy-fand alone.
    function test_69_the_curve_asked_for_last_counts_data() {
      return [
        { tag: "picked back", ask: ["balanced", "silent"] },
        { tag: "picked again", ask: ["balanced", "performance", "balanced"] },
        { tag: "after a drag", ask: ["drag", "silent"] },
        { tag: "after the BIOS had them", ask: ["bios", "silent"] },
        { tag: "with the page gone", ask: ["balanced", "silent", "leave"] },
      ]
    }
    function test_69_the_curve_asked_for_last_counts(data) {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.profiles[1].tune = { fans: { profile: "silent" } }
      Oc.Client.socket.deliver(s)
      mon1.ipc.page("fans")
      tryVerify(function() { return sentMessages().length > 0 }, 2000, "the page asks omarchy-fand")
      Oc.Client.socket.deliver({ id: sentMessages()[0].id, ok: true, result: Object.assign(fandStatus(), {
        profile: "silent", profiles: ["silent", "balanced", "performance"].map(function(id) { return { id: id, label: id } }) }) })
      Oc.Client.socket.clearWritten()
      var page = mon1.currentPage
      var tabs = findItem(page, function(i) { return i.shownValue === "silent" })
      data.ask.forEach(function(what) {
        if (what === "drag") page.saveCurve([[40, 20], [60, 60], [80, 100]])
        else if (what === "bios") page.setBios(true)
        else if (what === "leave") leaveFor("cpu")
        else tabs.request(what)
      })
      var saved = "silent", runs = "silent"
      for (var i = 0; i < sentMessages().length; i++) {
        var m = sentMessages()[i]
        if (m.cmd === "edit") saved = runs = m.changes["fans.profile"]
        else if (m.req.cmd === "profile") runs = m.req.name
        else if (m.req.cmd === "mode") runs = m.req.mode
        else continue
        editReply(m, "custom")
      }
      compare([saved, runs], ["silent", "silent"].map(function(v) { return data.tag === "picked again" ? "balanced" : v }))
      mon1.close()
    }

    // Two changes in the second before the next status: the page went by the
    // last one alone, and called the profile's own curve "Edited".
    function test_70_a_second_fan_change_keeps_the_first_in_view() {
      connectWithStatus("custom")
      var own = { cpu: { cpu: [[40, 30], [80, 100]] } }
      var s = forkStatus("custom", ["custom"])
      s.profiles[1].tune = { fans: { profile: "balanced", curves: own } }
      Oc.Client.socket.deliver(s)
      mon1.ipc.page("fans")
      var polls = function() { return sentMessages().filter(function(m) { return m.cmd === "fans" && m.req.cmd === "status" }) }
      var show = function(change) {
        tryVerify(function() { return polls().length > 0 }, 3000, "the page asks omarchy-fand")
        var id = polls()[0].id
        Oc.Client.socket.clearWritten()
        Oc.Client.socket.deliver({ id: id, ok: true, result: Object.assign(fandStatus(), change) })
      }
      show({ profile: "balanced" })
      var page = mon1.currentPage
      page.chooseCurve("own")
      editReply(sentMessages().filter(function(m) { return m.cmd === "edit" })[0], "custom")
      show({ profile: "custom", curves: own })
      compare(page.curveState.kind, "own")
      page.stepRate("ramp_up", 1)
      compare(page.curveState.kind, "own", "its smoothing is changed")
      mon1.close()
    }

    // The daemon and omarchy-fand for the Fans page: `own` holds the
    // profiles' fan parts, `run` is what the fans follow.
    function fanWorld(own, active) {
      var preset = function(low) {
        return { curves: { cpu: { cpu: [[40, low], [80, 100]] }, gpu: { gpu: [[50, low], [90, 100]] } }, tuning: { ramp_up: 20 + low, ramp_down: 1 + low / 10, hysteresis: 3 } }
      }
      var presets = { silent: preset(10), balanced: preset(20) }
      var w = { own: own, active: active, run: null }
      w.follow = function() {
        var f = w.own[w.active]
        w.run = Object.assign({ profile: f.profile }, f.profile === "custom" ? { curves: f.curves, tuning: f.tuning } : presets[f.profile])
      }
      w.tell = function() {
        var s = forkStatus(w.active, Object.keys(w.own))
        s.profiles.forEach(function(p) { if (w.own[p.name]) p.tune = { fans: Object.assign({}, w.own[p.name]) } })
        Oc.Client.socket.deliver(s)
      }
      // Answers what was asked, and what that brings.
      w.answer = function() {
        for (var m = sentMessages(); m.length > 0; m = sentMessages()) {
          Oc.Client.socket.clearWritten()
          m.forEach(function(q) {
            var r = {}
            if (q.cmd === "fans" && q.req.cmd === "status") {
              r = Object.assign(fandStatus(), { profiles: ["silent", "balanced", "custom"].map(function(id) { return { id: id, label: id } }) }, JSON.parse(JSON.stringify(w.run)))
            } else if (q.cmd === "edit") {
              for (var k in q.changes) w.own[q.profile][k.split(".")[1]] = q.changes[k]
              if (q.apply) w.active = q.profile
              r = { profile: q.profile, applied: q.profile === w.active }
            } else if (q.cmd === "apply") r = { profile: w.active = q.profile }
            w.follow()
            Oc.Client.socket.deliver({ id: q.id, ok: true, result: r })
          })
        }
      }
      w.follow()
      resetOffline()
      Oc.Client.connect()
      w.tell()
      mon1.ipc.page("fans")
      tryVerify(function() { return sentMessages().some(function(m) { return m.cmd === "fans" }) }, 2000, "the page asks omarchy-fand")
      w.answer()
      return w
    }

    function ownFans(low) {
      return { profile: "custom", curves: { cpu: { cpu: [[40, low], [80, 90]] }, gpu: { gpu: [[50, low], [90, 90]] } }, tuning: { ramp_up: 5, ramp_down: low, hysteresis: low / 10 } }
    }

    // A changed curve or smoothing goes out with the whole set, for every
    // fan. The page built that set from omarchy-fand's last status, up to two
    // seconds old: after another profile had been opened or another curve
    // picked, a change saved the set from before that over the new one.
    function test_77_a_fan_change_builds_on_the_curves_that_run_data() {
      return [
        { tag: "a rule opened another profile", then: function(w) { w.active = "b"; w.follow(); w.tell() }, runs: "custom" },
        { tag: "another profile is being opened", then: function() { Oc.Client.applyProfile("b") }, runs: "custom" },
        { tag: "changes are applied to another profile", then: function() { Oc.Client.staged = { profile: "b", changes: { "smu.fast_w": 90 } }; Oc.Client.applyStaged() }, runs: "custom" },
        { tag: "another curve is picked", then: function() { mon1.currentPage.chooseCurve("balanced") }, runs: "balanced" },
        { tag: "the own curve is picked", from: "silent", then: function() { mon1.currentPage.chooseCurve("own") }, runs: "custom" },
      ]
    }
    function test_77_a_fan_change_builds_on_the_curves_that_run(data) {
      var w = fanWorld({ a: Object.assign(ownFans(30), data.from ? { profile: data.from } : null), b: ownFans(50) }, "a")
      var page = mon1.currentPage
      data.then(w)
      page.stepRate("ramp_up", 1)
      page.saveCurve([[40, 35], [80, 90]])
      w.answer()
      w.tell()
      w.answer()
      var kept = function(f) { return [f.curves.gpu.gpu[0][1], f.tuning.ramp_down] }
      compare(kept(w.own.b), [50, 50], "b's")
      if (data.runs === "custom") compare(kept(w.own.a), [30, 30], "a's")
      compare(w.run.curves.gpu.gpu[0][1], data.runs === "balanced" ? 20 : w.active === "b" ? 50 : 30, "the one picked")
      var rate = w.run.tuning.ramp_up
      page.stepRate("ramp_up", 1)
      w.answer()
      verify(w.run.tuning.ramp_up < rate, "the next change is taken")
      mon1.close()
    }

    // A change that waits for the reply to the one before it belongs to the
    // profile it was made on, also when another one is opened meanwhile.
    function test_78_a_waiting_fan_change_stays_on_its_profile() {
      var w = fanWorld({ a: ownFans(30), b: ownFans(50) }, "a")
      var ed = mon1.currentPage.focusables.filter(function(f) { return f && f.draft !== undefined })[0]
      ed.keyPoint = 0
      ed.keyMode = "duty"
      ed.keyStep(1)
      ed.keyStep(1)
      Oc.Client.applyProfile("b")
      w.answer()
      w.tell()
      compare(w.active, "b")
      compare(w.own.a.curves.cpu.cpu[0][1], 40, "a's")
      compare(w.own.b.curves.cpu.cpu[0][1], 50, "b's")
      compare(ed.shown[0][1], 50, "shown")
      mon1.close()
    }

    // A daemon that goes away with requests unanswered: every one of them
    // hears of it. The first page that failed at that, being on its way out
    // itself, kept it from the rest: an unanswered apply counted as under
    // way for good, and nothing was applied any more once the daemon was
    // back.
    function test_71_a_lost_daemon_ends_every_request_data() {
      return [{ tag: "fans" }, { tag: "fans command" }, { tag: "test" }]
    }
    function test_71_a_lost_daemon_ends_every_request(data) {
      connectOnEco(["custom", "mine"])
      mon1.ipc.page(data.tag.split(" ")[0])
      var page = mon1.currentPage
      if (data.tag === "fans") { page.refresh(); page.refresh() }
      else if (data.tag === "fans command") page.setBios(true)
      else page.start("cpu")
      Oc.Client.applyProfile("mine")
      compare(sentMessages().pop().cmd, "apply")
      Oc.Client.disconnect()
      wait(0)
      Oc.Client.connect()
      Oc.Client.socket.deliver(forkStatus("eco", ["custom", "mine"]))
      Oc.Client.socket.clearWritten()
      Oc.Client.applyProfile("mine")
      compare(sentMessages().filter(function(m) { return m.cmd === "apply" }).length, 1, "sent")
      editReply(sentMessages().pop(), "mine")
      mon1.close()
    }

    // Fans that ignore PWM are re-tested at every start of omarchy-fand. The
    // step ran from one fan's column over the next one's, and off the card.
    function test_57_a_re_test_stays_in_its_fans_column() {
      connectWithStatus("custom")
      mon1.ipc.page("fans")
      var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "fans" })[0] }
      tryVerify(function() { return asked() !== undefined }, 2000, "the page asks omarchy-fand")
      var fst = fandStatus()
      fst.fans = [1, 2, 3].map(function(n) { return Object.assign({}, fst.fans[0], { id: "fan" + n, label: "System fan " + n, responsive: false }) })
      fst.calibration = { kind: "retest", step: "re-test: full speed", progress: 0.25, fans: ["fan1", "fan2", "fan3"] }
      Oc.Client.socket.deliver({ id: asked().id, ok: true, result: fst })
      var columns = findItems(mon1.currentPage, function(i) { return i.isPicked !== undefined && i.retesting === true })
      compare(columns.length, 3)
      waitForStill(columns[2])
      columns.forEach(function(c) {
        var button = findItem(c, function(i) { return i.visible && i.iconSpinning === true })
        verify(button.width <= c.width, button.text + ": " + button.width + " px in " + c.width)
      })
      failOnWarning(/TypeError/)
      Oc.Client.socket.clearWritten()
      mon1.currentPage.refresh()
      Oc.Client.socket.deliver({ id: asked().id, ok: true, result: Object.assign({}, fst, { calibration: null }) })
      compare(shownTexts(mon1.currentPage, mon1.strings.t("fans.retest")).length > 0, true, "over")
      mon1.close()
    }

    // The copy button says "Copied" for a moment. It kept room for that word
    // in a smaller font and without the button's frame, so the command
    // beside it moved with every copy.
    function test_63_copying_a_command_moves_nothing() {
      connectWithStatus("custom")
      mon1.ipc.page("fans")
      var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "fans" })[0] }
      tryVerify(function() { return asked() !== undefined }, 2000, "the page asks omarchy-fand")
      Oc.Client.socket.deliver({ id: asked().id, ok: false, error: "omarchy-fand is not running" })
      var card = findItem(mon1.currentPage, function(i) { return i.visible && i.copied !== undefined })
      var button = shownTexts(card, mon1.strings.t("offline.copy"))[0]
      var command = shownTexts(card, card.command)[0]
      var row = command.parent.parent
      var face = findItem(button, function(i) { return i.actionEnabled !== undefined })
      // The room beside the command, and how far the button is from the edge.
      var layout = function() { return [row.width - command.width, row.width - face.mapToItem(row, face.width, 0).x].map(Math.round).join() }
      waitForStill(button)
      var before = layout()
      compare(before.split(",")[1], "0", "at the card's edge")
      Quickshell.detached = []
      card.keyActivate()
      compare(Quickshell.detached.length, 1, "copied by the stand-in")
      compare(button.text, mon1.strings.t("offline.copied"))
      waitForStill(button)
      compare(layout(), before)
      mon1.close()
    }

    // The first item under `item` for which `test` holds.
    function findItem(item, test) {
      if (!item) return null
      if (test(item)) return item
      var kids = item.children ? Array.prototype.slice.call(item.children) : []
      for (var i = 0; i < kids.length; i++) {
        var hit = findItem(kids[i], test)
        if (hit) return hit
      }
      return null
    }
    // The panel has unfolded and `item` stands still: it can be clicked.
    // A row built just now gets its place with the next frame, which can be
    // late on a busy machine: laid out at once here.
    function waitForStill(item) {
      var last = null
      tryVerify(function() {
        for (var p = item.parent; p; p = p.parent) if (typeof p.forceLayout === "function") p.forceLayout()
        var top = item.mapToItem(null, 0, 0).y
        var still = top === last && item.mapToItem(null, 0, item.height).y - top > item.height - 0.5
        last = top
        return still
      }, 5000, "the panel has unfolded")
    }
    // A click that a new status lands in the middle of: `item` pressed,
    // `status` delivered, the button released at the same place on `page`.
    function clickAcross(page, item, status) {
      waitForStill(item)
      var at = item.mapToItem(page, item.width / 2, item.height / 2)
      mousePress(page, at.x, at.y)
      Oc.Client.socket.deliver(status)
      wait(0)
      mouseRelease(page, at.x, at.y)
    }

    // Every status carries new clocks and fan speeds. The rows showing them
    // were rebuilt for each, so a click with a status in the middle of it
    // was lost.
    function test_24_a_status_in_the_middle_of_a_click_does_not_lose_it() {
      var status = function(mhz, rpm) {
        var s = forkStatus("custom", ["custom"])
        s.cpu = { cores: [{ core: 0, cpu: 0, tier: "fast" }, { core: 1, cpu: 1, tier: "fast" }],
          knobs: { hw_max_mhz: 5000, max_mhz: 5000 },
          reading: { temp: 50, package_w: 30, threads: [{ cpu: 0, mhz: mhz }, { cpu: 1, mhz: mhz }] } }
        s.fans = { available: true, fans: [{ id: "cpu", rpm: rpm, percent: 40 }, { id: "gpu", rpm: rpm, percent: 40 }] }
        return s
      }
      connectWithStatus("custom")
      Oc.Client.socket.deliver(status(4000, 900))
      mon1.ipc.page("cpu")
      var page = mon1.currentPage
      clickAcross(page, findItem(page, function(i) { return i.key === "1" && i.picked !== undefined }), status(4100, 910))
      compare(page.coPick, "1", "the Curve Optimizer cell")

      Oc.Client.socket.clearWritten()
      mon1.ipc.page("fans")
      page = mon1.currentPage
      var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "fans" })[0] }
      tryVerify(function() { return asked() !== undefined }, 2000, "the page asks omarchy-fand")
      Oc.Client.socket.deliver({ id: asked().id, ok: true, result: fandStatus() })
      clickAcross(page, findItem(page, function(i) { return i.isPicked === false && i.index === 1 }), status(4200, 920))
      compare(page.pickedId, "gpu", "the fan picker")
      mon1.close()
    }

    // The search runs one test after another; its own tab, with the result
    // and "Use auto-co", stays open when the last one ends.
    function test_25_a_finished_search_stays_on_its_tab() {
      var status = function(search, stress) {
        var s = forkStatus("custom", ["custom"])
        s.optimize = search
        s.stress = stress
        return s
      }
      connectWithStatus("custom")
      Oc.Client.socket.deliver(status({ state: "idle" }, null))
      mon1.open()
      mon1.openPage("test", { kind: "optimize" })
      var page = mon1.currentPage
      compare(page.shownKind, "optimize")
      Oc.Client.socket.deliver(status({ state: "running", cores: [], current: { phase: "final", seconds: 600, elapsed: 9 } },
        { kind: "cpu", profile: "auto-co", started: 990, seconds: 600 }))
      compare(page.shownKind, "optimize", "while it runs")
      Oc.Client.socket.deliver(status({ state: "done", profile: "auto-co", cores: [], current: null, result: { "0": -20 } }, null))
      compare(page.shownKind, "optimize", "once it is done")
      mon1.close()
    }

    // The finished search's card went by the search alone: it asked for a
    // per-core test that had passed since, and once its profile was deleted
    // it said "Saved as auto-co" and "In use".
    function test_64_a_finished_search_goes_by_its_profile() {
      var show = function(found) {
        var s = forkStatus("eco", [])
        if (found) s.profiles.push(Object.assign({ name: "auto-co", builtin: false, tune: { smu: { co_cores: { "0": -20, "1": -15 } } } }, found))
        s.optimize = { state: "done", available: true, profile: "auto-co", current: null, cores: [], result: { "0": -20, "1": -15 } }
        Oc.Client.socket.deliver(s)
      }
      var says = function(text) { return shownTexts(mon1.currentPage, text).length > 0 }
      connectOnEco([])
      mon1.open()
      mon1.openPage("test", { kind: "optimize" })
      show({ cpu_test: { time: 900, passed: true, seconds: 120, kind: "cpu" } })
      compare(says("Saved as auto-co · per-core untested"), true, "the search's own run is no per-core test")
      compare(says("Use auto-co"), true)
      show({ cpu_per_core_test: { time: 940, passed: false, errors: 2, seconds: 300, kind: "cpu-per-core" } })
      compare(says("Saved as auto-co · per-core failed"), true, "a failed test is a test")
      show({ cpu_per_core_test: { time: 950, passed: true, seconds: 3600, kind: "cpu-per-core" } })
      compare(says("Saved as auto-co · per-core untested"), false, "tested since")
      compare(says("Saved as auto-co"), true)
      show(null)
      compare(says("Saved as auto-co · per-core untested"), false, "deleted since")
      compare(says("In use"), false, "deleted since")
      compare(says("auto-co no longer exists"), true)
      mon1.ipc.page("cpu")
      compare(says("Candidate offsets in auto-co"), false, "deleted since")
      show({})
      compare(says("Candidate offsets in auto-co"), true)
      mon1.close()
    }

    // A second click before the answer is refused, as the first one has
    // started the search. The refusal stood under it for as long as it ran.
    function test_33_a_refused_second_click_goes_once_the_search_runs() {
      var status = function(state) {
        var s = forkStatus("custom", ["custom"])
        s.optimize = { state: state, available: true, cores: [], current: null }
        return s
      }
      connectWithStatus("custom")
      Oc.Client.socket.deliver(status("idle"))
      mon1.open()
      mon1.openPage("test", { kind: "optimize" })
      var page = mon1.currentPage
      var start = findItem(page, function(i) { return i.visible && i.primary === true && i.text === page.strings.t("opt.start") })
      waitForStill(start)
      Oc.Client.socket.clearWritten()
      mouseClick(start)
      wait(Qt.styleHints.mouseDoubleClickInterval + 50)
      mouseClick(start)
      var asked = sentMessages().filter(function(m) { return m.cmd === "optimize-start" })
      compare(asked.length, 2)
      Oc.Client.socket.deliver({ id: asked[0].id, ok: true, result: {} })
      Oc.Client.socket.deliver({ id: asked[1].id, ok: false, error: "a Curve Optimizer search is already under way (resume or stop it)" })
      Oc.Client.socket.deliver(status("running"))
      compare(page.optError, "")
      mon1.close()
    }

    // Every text shown under `item` that is cut short ("passed …").
    function cutTexts(item, out) {
      out = out || []
      if (!item || !item.visible) return out
      if (item.truncated === true) out.push(item.text)
      var kids = item.children || []
      for (var i = 0; i < kids.length; i++) cutTexts(kids[i], out)
      return out
    }

    // A tile of the search says under its ✓ or ✗ which offset bounds the
    // core. On a six-core part each one read "passed …" or "failed …".
    function test_54_a_search_tile_says_its_offset_whole() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      var ids = [0, 1, 2, 3, 4, 5]
      s.cpu.cores = ids.map(function(i) { return { core: i, cpu: i, tier: i % 4 ? "dense" : "fast" } })
      s.optimize = { state: "running", profile: "auto-co", available: true, current: { phase: "search", core: 5, offset: -5, seconds: 120, elapsed: 9 },
        cores: ids.map(function(i) {
          return { core: i, state: ["done", "failed", "waiting"][i % 3], offset: -20, deepest: -25, trials: [{ offset: -25, passed: false }] }
        }) }
      Oc.Client.socket.deliver(s)
      mon1.open()
      mon1.openPage("test", { kind: "optimize" })
      var card = findItem(mon1.currentPage, function(i) { return i.job !== undefined && i.coreTiles !== undefined })
      waitForStill(card)
      verify(card.visible)
      compare(cutTexts(card).join("|"), "")
      mon1.close()
    }

    // A pass of 30 minutes or more has one note, which was cut short beside
    // the figure ("per-core u…"); a second note always had its own line.
    function test_55_the_results_say_their_notes_whole() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.time = 100000
      s.profiles = [600, 6660].map(function(seconds) {
        var run = { passed: true, errors: 0, seconds: seconds, time: 1000 }
        return { name: seconds === 600 ? "custom" : "custom-2", risky: true, tune: { smu: { co_all: -10 } }, cpu_test: run, gpu_test: run }
      })
      // Its per-core run failed before the all-core one passed.
      s.profiles.push(Object.assign({}, s.profiles[0], { name: "custom-3",
        cpu_per_core_test: { kind: "cpu-per-core", passed: false, errors: 2, seconds: 600, time: 900 } }))
      Oc.Client.socket.deliver(s)
      mon1.open()
      mon1.openPage("test")
      var notes = shownTexts(mon1.currentPage, mon1.strings.t("test.results.percore.untested"))
      compare(notes.length, 2)
      waitForStill(notes[1])
      compare(notes.map(function(n) { return n.truncated }).join(), "false,false")
      var failed = shownTexts(mon1.currentPage, mon1.strings.t("test.results.percore.failed"))
      compare(failed.length, 1)
      compare(failed[0].truncated, false)
      verify(Qt.colorEqual(failed[0].color, mon1.urgent))
      mon1.close()
    }

    // The trace of a CPU run has its scale in words on the left ("Clock avg
    // from 2400 MHz · max 4800 MHz") and cut the peak clock on the right
    // ("2747 MHz · peak 30…"), live and under the pointer alike.
    function test_56_the_trace_says_its_clocks_whole() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.time = 1000
      s.cpu.knobs = { max_mhz: 4800 }
      s.smu = { limits: { tctl_c: 95 } }
      s.stress = { kind: "cpu", profile: "custom", started: 990, seconds: 600 }
      s.history = { t: [998, 999, 1000], series: { cpu_mhz: [2700, 2740, 2747], cpu_mhz_max: [3000, 3000, 3001], cpu_temp: [70, 71, 71] } }
      Oc.Client.socket.deliver(s)
      mon1.open()
      mon1.openPage("test")
      var trace = findItem(mon1.currentPage, function(i) { return i.keySamples !== undefined })
      waitForStill(trace)
      verify(trace.visible)
      compare(cutTexts(trace).join("|"), "")
      mouseMove(trace, trace.width - 7, trace.height / 2)
      compare(trace.hoverIndex, 2)
      compare(cutTexts(trace).join("|"), "")
      mon1.close()
    }

    // The cell for all cores: "All" ran into a two-digit offset.
    function test_58_a_cells_name_and_offset_stand_apart() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.cpu.cores = [0, 1, 2, 3, 4, 5].map(function(i) { return { core: i, cpu: i, tier: i % 4 ? "dense" : "fast" } })
      s.profiles[1].tune = { smu: { co_all: -25 } }
      Oc.Client.socket.deliver(s)
      mon1.open()
      mon1.openPage("cpu")
      var cells = findItems(mon1.currentPage, function(i) { return i.key !== undefined && i.picked !== undefined })
      compare(cells.length, 7)
      waitForStill(cells[6])
      cells.forEach(function(c) {
        var name = shownTexts(c, c.name)[0], value = shownTexts(c, "\u221225")[0]
        var gap = value.mapToItem(c, 0, 0).x - name.mapToItem(c, name.width, 0).x
        verify(gap >= 2, c.name + ": " + gap + " px")
      })
      mon1.close()
    }

    // The line by the power profiles lost its end ("lower fl…") for want of
    // a few pixels, with room to spare before the switch.
    function test_59_the_power_profile_line_is_whole() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.caps.gpu = true
      s.gpu.knobs = { power_w: 140, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 600, max_mhz: 2400, power_profile: "base", power_profiles: ["base", "power_saving"] }
      Oc.Client.socket.deliver(s)
      mon1.open()
      mon1.openPage("gpu")
      var line = shownTexts(mon1.currentPage, mon1.strings.t("gpu.profile.line"))[0]
      waitForStill(line)
      compare(line.truncated, false)
      mon1.close()
    }

    // The tooltip of `item` (hovered `x` px from its left edge) is still the
    // same one after `status`: a new one shows only after its delay again.
    function tipStays(page, item, x, status) {
      var open = function() { return findItem(page, function(i) { return i.wanted === true && !!i.popup }) }
      waitForStill(item)
      var scroller = item.parent
      while (scroller && scroller.contentY === undefined) scroller = scroller.parent
      if (scroller && scroller.contentHeight > scroller.height)
        scroller.contentY = Math.max(0, Math.min(scroller.contentHeight - scroller.height,
          item.mapToItem(scroller.contentItem, 0, 0).y - scroller.height / 2))
      waitForStill(item)
      var at = item.mapToItem(page, x, item.height / 2)
      mouseMove(page, at.x, at.y)
      tryVerify(function() { return open() !== null }, 2000, "it has a tooltip")
      var popup = open().popup
      Oc.Client.socket.deliver(status)
      wait(0)
      verify(open() !== null && open().popup === popup, "the tooltip stays")
      mouseMove(page, 0, 0)
    }

    // The rows of live figures were rebuilt with every status, once a
    // second, and took the tooltip under the pointer with them.
    function test_26_a_tooltip_stays_while_the_figures_move_data() {
      return [
        { tag: "a memory row", page: "memory", x: 20, row: function(i) { return !!i.modelData && i.modelData.key === "ram" } },
        { tag: "the temperature strip", page: "cpu", x: 10, row: function(i) { return i.labelWidth !== undefined && !!i.tip } },
        { tag: "a core under test", page: "test", x: 20, row: function(i) { return i.beyond !== undefined && i.marked !== undefined && i.visible } },
        { tag: "a sensor", page: "fans", x: 10, row: function(i) { return !!i.modelData && i.modelData.label === "DIMM" } }
      ]
    }
    function test_26_a_tooltip_stays_while_the_figures_move(data) {
      var status = function(n) {
        var s = forkStatus("custom", ["custom"])
        s.cpu = { cores: [{ core: 0, cpu: 0, tier: "fast" }, { core: 1, cpu: 1, tier: "dense" }],
          knobs: { hw_max_mhz: 5000, max_mhz: 5000, has_dense: true },
          reading: { temp: 50 + n, package_w: 30, threads: [{ cpu: 0, mhz: 4000 + n }, { cpu: 1, mhz: 3000 + n }] } }
        s.mem = { reading: { used_mib: 8000 + 200 * n, total_mib: 15500, used_pct: 50 + n, dimm_temps: [{ temp: 40 + n, driver: "spd5118" }] } }
        s.history = { t: [1000 + n, 1001 + n], series: { cpu_temp: [50, 50 + n], cpu_w: [30, 30 + n], cpu_mhz_fast: [4000, 4000 + n] } }
        s.stress = { kind: "cpu", profile: "custom", started: 990, seconds: 600 }
        return s
      }
      connectWithStatus("custom")
      Oc.Client.socket.deliver(status(1))
      Oc.Client.socket.clearWritten()
      mon1.ipc.page(data.page)
      var page = mon1.currentPage
      if (data.page === "fans") {
        var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "fans" })[0] }
        tryVerify(function() { return asked() !== undefined }, 2000, "the page asks omarchy-fand")
        Oc.Client.socket.deliver({ id: asked().id, ok: true, result: fandStatus() })
        findItem(page, function(i) { return i.isSection === true && i.name === "Sensors" }).setExpanded(true)
      }
      tipStays(page, findItem(page, data.row), data.x, status(2))
      mon1.close()
    }

    // The boot picker asks only for what differs from the settings it
    // knows. Those were the last status's, up to a second old, or from
    // before a pick the daemon had not answered yet: a pick taken back in
    // that time asked for nothing, and the profile picked first stayed the
    // one boot applies.
    function test_34_a_boot_pick_taken_back_at_once_counts() {
      var boot = { base: "stock", boot_apply: false }
      connectWithStatus("custom")
      var s = Object.assign(forkStatus("custom", ["custom"]), boot)
      s.profiles.unshift({ name: "stock", builtin: true, tune: {} })
      Oc.Client.socket.deliver(s)
      mon1.open()
      mon1.openPage("safety")
      var pick = findItem(mon1.currentPage, function(i) { return i.objectName === "bootPick" })
      // The daemon's side: carries out what the page asked and replies.
      var answered = sentMessages().length
      var steps = function(all) {
        all.forEach(function(dx) { pick.keyStep(dx) })
        for (var sent = sentMessages(); answered < sent.length; sent = sentMessages()) {
          var m = sent[answered++]
          if (m.cmd === "base") boot.base = m.profile
          else if (m.cmd === "boot") boot.boot_apply = m.enabled
          else continue
          Oc.Client.socket.deliver({ id: m.id, ok: true,
            result: m.cmd === "base" ? { base: boot.base, boot_ready: true } : { boot_apply: boot.boot_apply } })
        }
        return boot.base + (boot.boot_apply ? " at boot" : ", nothing at boot")
      }
      compare(steps([1]), "eco at boot")
      compare(steps([-1]), "stock, nothing at boot")
      compare(steps([1, -1]), "stock, nothing at boot", "before the answer")
      mon1.close()
    }

    // The Safety page open on `rules` ([{ matcher, profile }], changed in
    // place), and the daemon's side of them: `answer()` carries out what the
    // page asked since the last call and replies with the new list.
    function openRules(rules) {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom", "quiet"])
      s.rules = rules.slice()
      Oc.Client.socket.deliver(s)
      mon1.open()
      mon1.openPage("safety", { section: "automation" })
      Oc.Client.socket.clearWritten()
      var answered = 0
      return function() {
        var sent = sentMessages()
        while (answered < sent.length) {
          var m = sent[answered++]
          if (m.cmd === "rule-del") rules.splice(m.index, 1)
          else if (m.cmd === "rule-set") rules[m.index] = { matcher: rules[m.index].matcher, profile: m.profile }
          else continue
          Oc.Client.socket.deliver({ id: m.id, ok: true, result: { rules: rules.slice() } })
        }
      }
    }

    // The rules go by their place in the list, and the page showed the old
    // list until the next status, up to a second: a second click on ✕ in
    // that time removed another rule.
    function test_27_a_second_click_never_removes_another_rule() {
      var rules = ["a", "b", "c", "d"].map(function(n) { return { matcher: "process:" + n, profile: "custom" } })
      var left = function() { return rules.map(function(r) { return r.matcher.substring(8) }).join(" ") }
      var answer = openRules(rules)
      var page = mon1.currentPage
      var rowOf = function(name) { return findItem(page, function(i) { return i.pillX !== undefined && i.label === name }) }
      var cross = function(name) {
        waitForStill(rowOf(name))
        return rowOf(name).mapToItem(page, rowOf(name).width - 8, 16)
      }

      var at = cross("a")
      mouseClick(page, at.x, at.y)
      mouseClick(page, at.x, at.y)
      answer()
      compare(left(), "b c d", "two clicks before the reply")

      at = cross("c")
      mouseClick(page, at.x, at.y)
      answer()
      compare(left(), "b d", "another rule before the next status")

      // The reply is quicker than a double click: the next rule is then
      // where the first one was.
      at = cross("b")
      var column = rowOf("b").parent
      var answerAtOnce = function() { answer(); column.forceLayout() }
      Oc.Client.socket.writtenChanged.connect(answerAtOnce)
      mouseDoubleClickSequence(page, at.x, at.y)
      Oc.Client.socket.writtenChanged.disconnect(answerAtOnce)
      compare(left(), "d", "a double click")
      mon1.close()
    }

    // ←/→ on a rule's open picker change its profile one by one. Each went
    // by the old list, so the second press sent the first one's again.
    function test_28_the_arrows_step_on_through_a_rules_profiles() {
      var rules = [{ matcher: "process:a", profile: "eco" }, { matcher: "process:b", profile: "eco" }]
      var answer = openRules(rules)
      var page = mon1.currentPage
      page.cursor = page.focusables.findIndex(function(f) { return f && f.keyAt !== undefined && f.count === 2 })
      page.activate()
      compare(page.pickingIndex, 0, "the first rule's picker is open")
      page.stepFocused(1)
      answer()
      compare(rules[0].profile, "custom")
      page.stepFocused(1)
      answer()
      compare(rules[0].profile, "quiet")
      compare(rules[1].profile, "eco")
      mon1.close()
    }

    // The boot picker and "fall back to" open on a click and close when the
    // pointer leaves. The open strip can stand lower than the click: under
    // the words it does not fit beside, or in a row grown taller as they
    // wrap. That counted as leaving, and it closed again at once.
    function test_50_a_clicked_picker_stays_open_data() {
      return [
        { tag: "boot", copies: ["custom", "quiet", "night", "summer", "movies", "limits"] },
        { tag: "fallback", copies: ["custom", "custom-2", "custom-3", "limits"] }
      ]
    }
    function test_50_a_clicked_picker_stays_open(data) {
      connectWithStatus("custom")
      var s = forkStatus("custom", data.copies)
      s.profiles[data.copies.length].tune = { smu: { fast_w: 80 } }
      Oc.Client.socket.deliver(Object.assign(s, { base: "custom", boot_apply: true, rules: [],
        watchdog: { enabled: true, cpu_max_c: 95, gpu_max_c: 90, seconds: 5, on_errors: true, fallback: "custom" } }))
      mon1.open()
      mon1.openPage("safety")
      var page = mon1.currentPage
      var picker = findItem(page, function(i) { return i.stripOptions !== undefined && (i.objectName === "bootPick") === (data.tag === "boot") })
      var pointAt = function(item) {
        waitForStill(item)
        var at = item.mapToItem(page, item.width / 2, item.height / 2)
        mouseMove(page, at.x, at.y)
        return at
      }
      var at = pointAt(picker)
      mouseClick(page, at.x, at.y)
      wait(100)
      verify(picker.picking, "open after the click")

      // Onto the strip and off it: closed.
      pointAt(picker)
      wait(100)
      verify(picker.picking)
      mouseMove(page, 5, 5)
      tryVerify(function() { return !picker.picking }, 1000, "closed when the pointer leaves")
      mon1.close()
    }

    // Every item under `item` that passes `test`.
    function findItems(item, test, out) {
      out = out || []
      var kids = item.children ? Array.prototype.slice.call(item.children) : []
      for (var i = 0; i < kids.length; i++) {
        if (test(kids[i])) out.push(kids[i])
        findItems(kids[i], test, out)
      }
      return out
    }

    // The Safety page's pickers list every profile. They were one line
    // however many there are: with a dozen copies most lay past the page's
    // edge, where no click reaches them.
    function test_49_every_profile_can_be_picked_data() {
      return [{ tag: "boot" }, { tag: "fallback" }, { tag: "rule" }, { tag: "new rule" }]
    }
    function test_49_every_profile_can_be_picked(data) {
      var copies = ["custom"]
      for (var n = 2; n <= 15; n++) copies.push("custom-" + n)
      connectWithStatus("custom")
      Oc.Client.socket.deliver(Object.assign(forkStatus("custom", copies), {
        base: "custom-3", boot_apply: true, rules: [{ matcher: "process:a", profile: "custom-3" }],
        watchdog: { enabled: true, cpu_max_c: 95, gpu_max_c: 90, seconds: 5, on_errors: true, fallback: "custom-3" }
      }))
      mon1.open()
      mon1.openPage("safety", { section: "automation" })
      var page = mon1.currentPage
      var picker = findItem(page, function(i) { return i.stripOptions !== undefined && (i.objectName === "bootPick") === (data.tag === "boot") })
      var openPicker = function() {
        if (data.tag === "rule") page.togglePick(0)
        else if (data.tag === "new rule") page.openAdd()
        else picker.picking = true
      }
      var picked = function() {
        if (data.tag === "new rule") return page.addProfile
        var m = sentMessages().pop()
        Oc.Client.socket.deliver({ id: m.id, ok: true, result: {} })
        return m.cmd === "watchdog" ? m.fallback : m.profile
      }
      ;["custom-15", "eco"].forEach(function(name) {
        openPicker()
        var strip = findItem(page, function(i) { return i.shownValue !== undefined && i.options.length === 16 && i.visible })
        var cells = findItems(strip, function(i) { return i.warned !== undefined })
        compare(cells.length, 16)
        tryVerify(function() { return strip.parent.height >= strip.y + strip.height }, 2000, "unfolded")
        var cell = cells.filter(function(c) { return c.v === name })[0]
        mon1.ensureVisible(cell)
        waitForStill(cell)
        cells.forEach(function(c) {
          var left = c.mapToItem(page, 0, 0).x
          verify(left >= 0 && left + c.width <= page.width, c.v + " at " + left)
        })
        var at = cell.mapToItem(page, cell.width / 2, cell.height / 2)
        mouseClick(page, at.x, at.y)
        compare(picked(), name)
      })
      mon1.close()
    }

    // A list is one stop for the keyboard. The page scrolled to the list,
    // not to its row: in a long one the cursor walked out of view.
    function test_53_the_page_follows_the_cursor_through_a_list_data() {
      return [{ tag: "profiles", rows: 26, dx: 0, dy: 1 }, { tag: "rules", rows: 16, dx: 1, dy: 0 }]
    }
    function test_53_the_page_follows_the_cursor_through_a_list(data) {
      var copies = ["custom"], rules = []
      for (var n = 2; n <= 26; n++) copies.push("custom-" + n)
      for (n = 1; n <= 16; n++) rules.push({ matcher: "process:p" + n, profile: "custom" })
      connectWithStatus("custom")
      Oc.Client.socket.deliver(Object.assign(forkStatus("custom", copies), { rules: rules }))
      mon1.open()
      if (data.tag === "rules") mon1.openPage("safety", { section: "automation" })
      var page = mon1.currentPage, view = mon1.scroller
      if (data.tag === "profiles") page.copiesOpen = true
      tryVerify(function() { return view.contentHeight > view.height + 100 }, 2000, "the page scrolls")
      var inView = function(find, what) {
        tryVerify(function() {
          var item = find(), top = item ? item.mapToItem(view, 0, 0).y : -1
          return top >= 0 && top + item.height <= view.height
        }, 2000, what + " is in view")
      }
      var row = function() { return findItem(page, function(i) { return i.hasCursor === true && i.width === page.width }) }
      var keys = findItem(mon1, function(i) { return i.moveRequested !== undefined })
      var list = findItem(page, function(i) { return i.keyAt !== undefined && (i.keyCount || i.count) === data.rows })
      while (page.focused !== list) keys.moveRequested(0, 1)
      inView(row, "the first row")
      while (list.keyAt < data.rows - 1) keys.moveRequested(data.dx, data.dy)
      inView(row, "the last row")
      while (list.keyAt > 0) keys.moveRequested(-data.dx, -data.dy)
      inView(row, "the first row again")
      if (data.tag === "rules") {
        while (list.keyAt < 8) keys.moveRequested(1, 0)
        inView(row, "row 9")
        keys.activateRequested()
        var strip = function() { return findItem(page, function(i) { return i.shownValue !== undefined && i.options.length === 27 && i.visible }) }
        tryVerify(function() { return strip() && strip().parent.height >= strip().y + strip().height }, 2000, "the picker is open")
        inView(strip, "the picker")
      }
      mon1.close()
    }

    // Enter on the boot or the fallback picker opened its list where it
    // stood: with the bars up, a good part of it lay below the panel's edge.
    function test_87_an_opened_picker_is_in_view_data() {
      return [{ tag: "boot" }, { tag: "fallback" }]
    }
    function test_87_an_opened_picker_is_in_view(data) {
      var copies = ["custom"]
      for (var n = 2; n <= 40; n++) copies.push("custom-" + n)
      connectWithStatus("custom")
      Oc.Client.socket.deliver(Object.assign(forkStatus("custom", copies), {
        base: "custom", boot_apply: true, alert: "GPU reset: fell back to stock", pending: keepWindow(9),
        watchdog: { enabled: true, cpu_max_c: 95, gpu_max_c: 90, seconds: 5, on_errors: true, fallback: "custom" } }))
      mon1.open()
      mon1.openPage("safety")
      Oc.Client.stageEdit("gpu.power_w", 170)
      var page = mon1.currentPage, view = mon1.scroller
      var picker = findItem(page, function(i) { return i.stripOptions !== undefined && (i.objectName === "bootPick") === (data.tag === "boot") })
      var keys = findItem(mon1, function(i) { return i.moveRequested !== undefined })
      tryVerify(function() { return shown("ocKeep") }, 2000)
      while (page.focused !== picker) keys.moveRequested(0, 1)
      waitForStill(picker)
      keys.activateRequested()
      verify(picker.picking)
      waitForStill(picker)
      var at = picker.mapToItem(view, 0, 0).y
      verify(at >= 0 && at + picker.height <= view.height, "the list is in view")
      mon1.close()
    }

    // The re-test buttons of the fans that ignore PWM are one stop for the
    // keyboard. The page did not scroll to it, and "?" brought no help.
    function test_75_the_page_follows_the_cursor_to_a_re_test() {
      connectWithStatus("custom")
      mon1.ipc.page("fans")
      var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "fans" })[0] }
      tryVerify(function() { return asked() !== undefined }, 2000, "the page asks omarchy-fand")
      var fst = fandStatus()
      fst.fans[1].responsive = false
      Oc.Client.socket.deliver({ id: asked().id, ok: true, result: fst })
      var page = mon1.currentPage, view = mon1.scroller
      findItems(page, function(i) { return i.expanded === false }).forEach(function(s) { s.expanded = true })
      tryVerify(function() { return view.contentHeight > view.height + 100 }, 2000, "the page scrolls")
      failOnWarning(/TypeError/)
      var keys = findItem(mon1, function(i) { return i.moveRequested !== undefined })
      var button = findItem(page, function(i) { return i.visible && i.text === mon1.strings.t("fans.retest") && i.hasCursor !== undefined })
      while (!button.hasCursor) keys.moveRequested(0, -1)
      view.contentY = view.contentHeight - view.height
      verify(button.mapToItem(view, 0, 0).y < 0, "scrolled past it")
      tryVerify(function() { return button.mapToItem(view, 0, 0).y >= 0 }, 2000, "the button is in view")
      mon1.toggleHelp()
      compare(mon1.helpTip ? mon1.helpTip.text : "", mon1.strings.t("fans.fans.info"))
      mon1.close()
    }

    // The programs come after the form has opened, and make it longer.
    function test_52_the_add_form_shows_whole() {
      openRules(["a", "b", "c", "d", "e", "f"].map(function(n) { return { matcher: "process:" + n, profile: "custom" } }))
      var page = mon1.currentPage, view = mon1.scroller
      waitForStill(findNamed(page, "bootPick"))
      page.openAdd()
      wait(100)
      var asked = sentMessages().filter(function(m) { return m.cmd === "processes" })[0]
      var before = view.contentHeight, names = []
      for (var n = 0; n < 40; n++) names.push({ name: "some-program-" + n })
      Oc.Client.socket.deliver({ id: asked.id, ok: true, result: names })
      tryVerify(function() { return view.contentHeight > before + 100 }, 1000, "the programs are in")
      var cancel = shownTexts(page, page.strings.t("auto.add.cancel"))[0]
      tryVerify(function() { return cancel.mapToItem(view, 0, cancel.height).y <= view.height }, 1000, "the form's end is in view")
      mon1.close()
    }

    // The form's end left the cursor on a control that was gone. Enter then
    // put it on the page's first one, out of sight, and the next Enter
    // switched the watchdog off.
    function test_85_the_cursor_goes_back_to_add_a_rule_data() {
      return [{ tag: "a rule added" }, { tag: "cancel" }, { tag: "esc" }]
    }
    function test_85_the_cursor_goes_back_to_add_a_rule(data) {
      openRules([])
      Oc.Client.socket.deliver(Object.assign({}, Oc.Client.status, {
        watchdog: { enabled: true, cpu_max_c: 95, gpu_max_c: 90, seconds: 5, on_errors: true, fallback: "stock" } }))
      var page = mon1.currentPage
      var keys = findItem(mon1, function(i) { return i.moveRequested !== undefined })
      page.openAdd()
      Oc.Client.socket.deliver({ id: sentMessages().pop().id, ok: true, result: [{ name: "blender" }] })
      if (data.tag === "a rule added") {
        findItem(page, function(i) { return i.placeholderText !== undefined }).text = "blen"
        page.addSingle()
        var added = sentMessages().pop()
        compare(added.cmd, "rule-add")
        Oc.Client.socket.deliver({ id: added.id, ok: true, result: { rules: [{ matcher: added.matcher, profile: added.profile }] } })
      } else if (data.tag === "cancel") {
        while (!page.focused || page.focused.text !== page.strings.t("auto.add.cancel")) keys.moveRequested(0, 1)
        keys.activateRequested()
      } else {
        page.cancel()
      }
      verify(!page.adding, "the form is closed")
      keys.activateRequested()
      keys.activateRequested()
      compare(sentMessages().filter(function(m) { return m.cmd === "watchdog" }).length, 0, "the watchdog stays on")
      verify(page.adding, "Enter opens the form again")
      mon1.close()
    }

    // A name can be 32 characters long. It ran over the rule's ✕ and pushed
    // the end of the CPU and GPU pages' first line off the page.
    function test_51_a_long_name_makes_room() {
      var name = "my-silent-gaming-night-profile-2"
      connectWithStatus(name)
      Oc.Client.socket.deliver(Object.assign(forkStatus(name, []), {
        cpu: { model: "AMD Ryzen 5 8500G" }, rules: [{ matcher: "process:a", profile: name }], base: name, boot_apply: true,
        profiles: [{ name: name, risky: true, tune: { smu: { co_all: -10 } } }]
      }))
      mon1.open()
      mon1.openPage("safety", { section: "automation" })
      var edge = function(item, x) { return item.mapToItem(mon1.currentPage, x, 0).x }
      var row = findItem(mon1.currentPage, function(i) { return i.removeTooltip !== undefined })
      waitForStill(row)
      var arrow = shownTexts(row, "󰅀")[0], cross = shownTexts(row, "✕")[0]
      verify(edge(arrow, arrow.width) < edge(cross, 0), "the ✕ stands free")
      var hint = shownTexts(mon1.currentPage, mon1.strings.t("safety.boot.notkept"))[0]
      verify(edge(hint, hint.contentWidth) < edge(findNamed(mon1.currentPage, "bootPick"), 0), "the boot row's words stand free")

      mon1.openPage("cpu")
      var last = shownTexts(mon1.currentPage, "edits save to it")[0]
      waitForStill(last)
      verify(edge(last, last.width) <= mon1.currentPage.width, "the line ends on the page")
      mon1.close()
    }

    // A GPU power limit up to stock goes out at once, but its slider went by
    // the last status: the knob jumped back to the old value for up to a
    // second, and quick wheel notches all counted from there.
    function test_29_the_gpu_power_slider_stays_where_it_was_put() {
      connectWithStatus("custom")
      var status = function(watts) {
        var s = forkStatus("custom", ["custom"])
        s.caps.gpu = true
        s.gpu.knobs = { power_w: watts, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 600, max_mhz: 2400 }
        s.profiles[1].tune.gpu = { power_w: watts }
        return s
      }
      Oc.Client.socket.deliver(status(140))
      Oc.Client.socket.clearWritten()
      mon1.ipc.page("gpu")
      var page = mon1.currentPage
      var slider = findItem(page, function(i) { return i.stagedFrom === 150 })
      compare(slider.shownValue, 140)
      slider.moved(120)
      compare(slider.shownValue, 120, "waiting for the batch")
      Oc.Client.flushLive()
      compare(sentMessages().filter(function(m) { return m.cmd === "edit" })[0].changes["gpu.power_w"], 120)
      compare(slider.shownValue, 120, "sent, not in a status yet")
      waitForStill(slider)
      for (var i = 0; i < 3; i++) mouseWheel(slider, slider.labelWidth + 40, slider.height / 2, 0, 120, Qt.NoButton, Qt.ShiftModifier)
      compare(slider.shownValue, 123, "three notches")
      // The reset waits for the status: only the daemon knows what it sets.
      slider.reset()
      Oc.Client.socket.deliver(status(150))
      compare(slider.shownValue, 150)
      mon1.close()
    }

    // A value sent stays on its slider until a status shows it. One that a
    // Revert took back in the same second never came: it stayed for good,
    // and the next step counted from it.
    function test_43_a_value_taken_back_leaves_its_slider() {
      var status = function(pending) {
        var s = forkStatus("custom", ["custom"])
        s.caps.gpu = true
        s.gpu.knobs = { power_w: 140, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 600, max_mhz: 2400 }
        s.profiles[1].tune.gpu = { power_w: 140 }
        s.pending = pending ? { profile: "custom", previous: "custom", remaining: 9, kind: "keep", stays: [] } : null
        return s
      }
      connectWithStatus("custom")
      Oc.Client.socket.deliver(status(true))
      Oc.Client.socket.clearWritten()
      mon1.ipc.page("gpu")
      var page = mon1.currentPage
      var slider = findItem(page, function(i) { return i.stagedFrom === 150 })
      slider.moved(120)
      Oc.Client.revert()
      var asked = function() { return sentMessages().filter(function(m) { return /^(edit|revert)$/.test(m.cmd) }) }
      Oc.Client.socket.deliver(status(true))
      compare(slider.shownValue, 120, "a status from before the edit")
      editReply(asked()[0], "custom")
      editReply(asked()[1], "custom")
      compare(slider.shownValue, 120)
      Oc.Client.socket.deliver(status(false))
      compare(slider.shownValue, 140)
      slider.moved(slider.shownValue + 1)
      Oc.Client.flushLive()
      compare(asked()[2].changes["gpu.power_w"], 141)
      mon1.close()
    }

    // Applied values are in the profile with the daemon's answer; a status
    // says so up to a second later. The sliders and the core cells went back
    // to the old values in between, and a step there started from those.
    function test_35_applied_values_stay_until_a_status_shows_them() {
      var status = function(fast, co, watts) {
        var s = forkStatus("custom", ["custom"])
        s.caps.gpu = true
        s.cpu = { cores: [{ core: 0, cpu: 0, tier: "fast" }, { core: 1, cpu: 1, tier: "fast" }],
          knobs: { hw_max_mhz: 5000, max_mhz: 5000 }, reading: { temp: 50, package_w: 30 } }
        s.gpu.knobs = { power_w: watts, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 600, max_mhz: 2400 }
        s.profiles[1].tune = { smu: { fast_w: fast, co_cores: { "1": co } }, gpu: { power_w: watts } }
        return s
      }
      var apply = function(page) {
        Oc.Client.socket.clearWritten()
        findItem(page, function(i) { return i.applyStaged !== undefined }).applyStaged()
        var sent = sentMessages().filter(function(m) { return m.cmd === "edit" })
        compare(sent.length, 1)
        editReply(sent[0], "custom")
        compare(Object.keys(Oc.Client.staged.changes).length, 0)
      }
      connectWithStatus("custom")
      Oc.Client.socket.deliver(status(65, 0, 150))
      mon1.ipc.page("cpu")
      var page = mon1.currentPage
      var limit = findItem(page, function(i) { return i.stagedFrom !== undefined && i.label === page.strings.t("cpu.ppt_fast") })
      var cell = findItem(page, function(i) { return i.key === "1" && i.picked !== undefined })
      page.coPick = "1"
      limit.moved(88)
      page.coEdit("smu.co_cores.1", -5)
      compare(limit.shownValue + " " + cell.value, "88 -5", "waiting for Apply")
      apply(page)
      compare(limit.shownValue + " " + cell.value, "88 -5", "applied, not in a status yet")
      // A step from there, and back to where it was before Apply.
      page.coEdit("smu.co_cores.1", cell.value - 1)
      compare(cell.value, -6)
      page.coEdit("smu.co_cores.1", 0)
      compare(cell.value, 0)
      Oc.Client.discardStaged()
      Oc.Client.socket.deliver(status(88, -5, 150))
      compare(limit.shownValue + " " + cell.value, "88 -5")

      mon1.ipc.page("gpu")
      page = mon1.currentPage
      var power = findItem(page, function(i) { return i.stagedFrom === 150 })
      power.moved(180)
      apply(page)
      compare(power.shownValue, 180, "the GPU power limit too")
      Oc.Client.socket.deliver(status(88, -5, 170))
      compare(power.shownValue, 170, "a status has the last word")
      mon1.close()
    }

    // A right click on the bar goes one favourite on from the profile that
    // runs. The status still names the one before it for up to a second: the
    // second of two clicks opened the first one's profile again.
    function test_36_two_right_clicks_on_the_bar_go_two_favourites_on() {
      connectOnEco(["quiet"])
      var s = forkStatus("eco", [])
      s.profiles = ["eco", "balanced", "performance"].map(function(n) { return { name: n, builtin: true, tune: {} } })
      Oc.Client.socket.deliver(s)
      var opened = []
      for (var i = 0; i < 3; i++) {
        mon1.barPressed(Qt.RightButton)
        var m = sentMessages()[i]
        opened.push(m.cmd + " " + m.profile)
        editReply(m, m.profile)
      }
      compare(opened.join(", "), "apply balanced, apply performance, apply eco")
    }

    // Home too: in that second a second click on the row just opened applied
    // it again, and one on the row before it, to go back, did nothing.
    function test_37_home_goes_by_the_profile_that_runs() {
      connectOnEco(["quiet"])
      mon1.open()
      var page = mon1.currentPage
      var click = function(name) {
        var row = findItem(page, function(i) { return i.visible && typeof i.clicked === "function" && i.label === name })
        waitForStill(row)
        mouseClick(row, 40, row.height / 2)
        return sentMessages().map(function(m) { return m.cmd + " " + m.profile }).join(", ")
      }
      compare(click("quiet"), "apply quiet")
      editReply(sentMessages()[0], "quiet")
      compare(click("quiet"), "apply quiet", "it runs already")
      compare(click("Eco"), "apply quiet, apply eco", "back")
      mon1.close()
    }

    // The daemon may take a while to answer (a mode switch alone waits 300
    // ms). Clicks made before that went by the profile from before it: the
    // second of two right clicks opened the first one's favourite again, a
    // double click started the Keep window over, and one to go back was lost.
    function test_76_a_click_before_the_answer_goes_by_what_was_asked_for() {
      connectOnEco(["quiet"])
      var s = forkStatus("eco", ["quiet"])
      ;["balanced", "performance"].forEach(function(n) { s.profiles.push({ name: n, builtin: true, tune: {} }) })
      Oc.Client.socket.deliver(s)
      var opened = function() { return sentMessages().filter(function(m) { return m.cmd === "apply" }) }
      var names = function() {
        for (var i = 0; i < opened().length; i++) editReply(opened()[i], opened()[i].profile)
        return opened().map(function(m) { return m.profile }).join(", ")
      }
      mon1.barPressed(Qt.RightButton)
      mon1.barPressed(Qt.RightButton)
      compare(names(), "balanced, performance")
      Oc.Client.socket.deliver(s)
      Oc.Client.socket.clearWritten()
      mon1.open()
      var click = function(name) {
        var row = findItem(mon1.currentPage, function(i) { return i.visible && typeof i.clicked === "function" && i.label === name })
        waitForStill(row)
        mouseClick(row, 40, row.height / 2)
      }
      ;["quiet", "quiet", "Eco"].forEach(click)
      compare(names(), "quiet, eco")
      // Refused: the one before runs on, and can be asked for once more.
      Oc.Client.socket.deliver(s)
      Oc.Client.socket.clearWritten()
      click("quiet")
      Oc.Client.socket.deliver({ id: opened()[0].id, ok: false, error: "stop the test first" })
      click("quiet")
      compare(names(), "quiet, quiet")
      mon1.close()
    }

    // The search makes a profile, or another client does. The cursor stayed
    // at its place in the list, now another profile's, and Enter opened that.
    function test_67_the_cursor_stays_on_its_profile() {
      connectOnEco(["quiet", "slow"])
      mon1.open()
      var page = mon1.currentPage
      var keys = findItem(mon1, function(i) { return i.moveRequested !== undefined })
      var list = findItem(page, function(i) { return i.keyAt !== undefined && i.keyCount === 2 })
      while (page.focused !== list) keys.moveRequested(0, 1)
      keys.moveRequested(0, 1)
      var marked = function() { return findItem(page, function(i) { return i.hasCursor === true && i.width === page.width }).label }
      compare(marked(), "slow")
      Oc.Client.socket.deliver(forkStatus("eco", ["auto-co", "quiet", "slow"]))
      compare(marked(), "slow")
      keys.activateRequested()
      compare(sentMessages().map(function(m) { return m.cmd + " " + m.profile }).join(", "), "apply slow")
      mon1.close()
    }

    // Steps on the watchdog wait 250 ms to go out as one. One made just
    // before another page was opened never went out.
    function test_38_a_watchdog_step_counts_when_the_page_goes() {
      connectWithStatus("custom")
      Oc.Client.socket.deliver(Object.assign(forkStatus("custom", ["custom"]),
        { watchdog: { enabled: true, cpu_max_c: 95, gpu_max_c: 95, seconds: 5, on_errors: true, fallback: "stock" } }))
      mon1.ipc.page("safety")
      Oc.Client.socket.clearWritten()
      mon1.currentPage.stepWatchdog("cpu_max_c", 90)
      mon1.ipc.page("cpu")
      var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "watchdog" }) }
      tryVerify(function() { return asked().length === 1 }, 2000, "the step goes out")
      compare(asked()[0].cpu_max_c, 90)
      wait(300)
      compare(asked().length, 1, "once")
      mon1.close()
    }

    // The first step showed only with the next status, and the ones made until
    // then all counted from the old value: a held button moved 1 °C a second.
    function test_73_every_quick_step_on_a_watchdog_limit_counts() {
      connectWithStatus("custom")
      Oc.Client.socket.deliver(Object.assign(forkStatus("custom", ["custom"]),
        { watchdog: { enabled: true, cpu_max_c: 80, gpu_max_c: 90, seconds: 5, on_errors: true, fallback: "stock" } }))
      mon1.ipc.page("safety")
      var stepper = findItem(mon1.currentPage, function(i) { return i.visible && i.stepBy !== undefined })
      var up = findItem(stepper, function(i) { return i.delta === 1 })
      waitForStill(up)
      Oc.Client.socket.clearWritten()
      for (var i = 1; i <= 3; i++) {
        mouseClick(up)
        compare(stepper.valueText, 80 + i + " °C")
      }
      var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "watchdog" }) }
      tryVerify(function() { return asked().length > 0 }, 2000, "the steps go out")
      compare(asked().pop().cpu_max_c, 83)
      mon1.close()
    }

    // The step was held until a status showed it. With another value set
    // elsewhere in that second none ever did: the page kept a limit that was
    // not in force, and sent it again with the next step on another one.
    function test_74_a_watchdog_limit_set_elsewhere_at_the_same_time_shows() {
      var limits = function(cpu) {
        return Object.assign(forkStatus("custom", ["custom"]),
          { watchdog: { enabled: true, cpu_max_c: cpu, gpu_max_c: 90, seconds: 5, on_errors: true, fallback: "stock" } })
      }
      connectWithStatus("custom")
      Oc.Client.socket.deliver(limits(80))
      mon1.ipc.page("safety")
      var page = mon1.currentPage
      var stepper = findItem(page, function(i) { return i.visible && i.stepBy !== undefined })
      var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "watchdog" }) }
      Oc.Client.socket.clearWritten()
      page.stepWatchdog("cpu_max_c", 81)
      tryVerify(function() { return asked().length === 1 }, 2000, "the step goes out")
      Oc.Client.socket.deliver(limits(80))
      compare(stepper.valueText, "81 °C", "until it is answered")
      Oc.Client.socket.deliver({ id: asked()[0].id, ok: true, result: {} })
      compare(stepper.valueText, "81 °C")
      Oc.Client.socket.deliver(limits(85))
      compare(stepper.valueText, "85 °C")
      page.stepWatchdog("gpu_max_c", 91)
      tryVerify(function() { return asked().length === 2 }, 2000)
      compare(asked()[1].gpu_max_c, 91)
      compare(asked()[1].cpu_max_c, undefined)
      mon1.close()
    }

    // Opens the page `name`, and returns once the one before it is gone.
    function leaveFor(name) {
      var gone = false
      mon1.currentPage.Component.destruction.connect(function() { gone = true })
      mon1.ipc.page(name)
      tryVerify(function() { return gone }, 2000, "the page is gone")
      wait(0)
    }

    // The steps of a held arrow key wait for the reply to the one before.
    // Those still waiting when the page closed were shown but never sent:
    // the fans kept a value on the way.
    function test_60_a_curve_moved_by_key_counts_when_the_page_goes() {
      connectWithStatus("custom")
      mon1.ipc.page("fans")
      var asked = function(cmd) { return sentMessages().filter(function(m) { return m.cmd === cmd }) }
      tryVerify(function() { return asked("fans").length > 0 }, 2000, "the page asks omarchy-fand")
      Oc.Client.socket.deliver({ id: asked("fans")[0].id, ok: true, result: fandStatus() })
      var page = mon1.currentPage
      var ed = page.focusables.filter(function(f) { return f && f.draft !== undefined })[0]
      ed.keyPoint = 1
      ed.keyMode = "duty"
      for (var i = 0; i < 3; i++) ed.keyStep(1)
      var shown = ed.shown[1][1]
      page.setBios(true)
      compare(asked("edit").length, 1)
      leaveFor("cpu")
      for (i = 0; i < asked("edit").length; i++) editReply(asked("edit")[i], "custom")
      var duties = asked("edit").map(function(m) { return m.changes["fans.curves"].cpu.cpu[1][1] })
      compare(duties.pop(), shown)
      compare(sentMessages().pop().req, { cmd: "mode", mode: "auto" }, "after the steps")
      mon1.close()
    }

    // A pick in the boot row can take two requests, the second after the
    // reply to the first. Leaving the page before that dropped it: "Stock"
    // left boot apply on, for whatever is applied by hand next.
    function test_61_a_boot_pick_counts_when_the_page_goes() {
      connectWithStatus("custom")
      var s = Object.assign(forkStatus("custom", ["custom"]), { base: "custom", boot_apply: true })
      s.profiles.unshift({ name: "stock", builtin: true, tune: {} })
      Oc.Client.socket.deliver(s)
      mon1.ipc.page("safety")
      Oc.Client.socket.clearWritten()
      mon1.currentPage.pickBoot("stock")
      leaveFor("cpu")
      Oc.Client.socket.deliver({ id: sentMessages()[0].id, ok: true, result: { base: "stock", boot_ready: true } })
      compare(sentMessages().map(function(m) { return m.cmd }).join(", "), "base, boot")
      compare(sentMessages()[1].enabled, false)
      mon1.close()
    }

    // An answer can come after its page is gone. A refusal then showed
    // nowhere, so the change looked made.
    function test_39_a_refusal_shows_when_its_page_is_gone() {
      connectWithStatus("custom")
      Oc.Client.socket.deliver(forkStatus("custom", ["custom"]))
      // The id of the last such request, once its page is gone.
      var left = function(cmd) {
        var m = sentMessages().filter(function(m) { return m.cmd === cmd }).pop()
        verify(m !== undefined, cmd)
        var gone = false
        mon1.currentPage.Component.destruction.connect(function() { gone = true })
        mon1.ipc.page("home")
        tryVerify(function() { return gone }, 2000, "the page is gone")
        wait(0)
        return m.id
      }
      var refuse = function(cmd) {
        Oc.Client.socket.deliver({ id: left(cmd), ok: false, error: "refused " + cmd })
        compare(Oc.Client.error, "refused " + cmd)
        Oc.Client.error = ""
        Oc.Client.socket.clearWritten()
      }
      mon1.ipc.page("safety")
      Oc.Client.socket.clearWritten()
      mon1.currentPage.request("auto", { enabled: false })
      refuse("auto")

      mon1.ipc.page("fans")
      tryVerify(function() { return sentMessages().some(function(m) { return m.cmd === "fans" }) }, 2000)
      Oc.Client.socket.deliver({ id: sentMessages().filter(function(m) { return m.cmd === "fans" })[0].id, ok: true, result: fandStatus() })
      mon1.currentPage.chooseCurve("cool")
      refuse("edit")

      mon1.ipc.page("fans")
      mon1.currentPage.calibrate()
      mon1.currentPage.calibrate()
      refuse("fans")

      mon1.ipc.page("test")
      mon1.currentPage.start("cpu")
      refuse("test-start")
      mon1.ipc.page("test")
      mon1.currentPage.stop()
      refuse("test-stop")
      mon1.ipc.page("test")
      mon1.currentPage.optimize("start")
      refuse("optimize-start")

      // The program list of the rule picker is for that page only.
      failOnWarning(/Error/)
      mon1.ipc.page("safety")
      mon1.currentPage.openAdd()
      Oc.Client.socket.deliver({ id: left("processes"), ok: true, result: { processes: [] } })
      mon1.close()
    }

    // The GPU chart's strips were rebuilt with every status, once a second.
    // One that came up under a resting pointer did not notice it leave, so
    // the chart stayed on that old sample.
    function test_47_a_past_sample_is_read_while_the_pointer_is_on_it_data() {
      return [{ tag: "cpu", page: "cpu" }, { tag: "gpu", page: "gpu" }]
    }
    function test_47_a_past_sample_is_read_while_the_pointer_is_on_it(data) {
      var status = function(n) {
        var s = forkStatus("custom", ["custom"])
        s.cpu.reading = { temp: 50 + n, package_w: 30, threads: [] }
        s.caps.gpu = true
        s.gpu.knobs = { power_w: 140, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 600, max_mhz: 2400 }
        var t = [], temp = []
        for (var i = 0; i < 60; i++) { t.push(1000 + n + i); temp.push(40 + (i + n) % 7) }
        s.history = { t: t, series: { cpu_temp: temp, gpu_temp: temp } }
        return s
      }
      connectWithStatus("custom")
      Oc.Client.socket.deliver(status(1))
      mon1.ipc.page(data.page)
      var page = mon1.currentPage
      var strip = findItem(page, function(i) { return i.cursorIndex !== undefined && i.values && i.values.length === 60 })
      verify(strip !== null)
      waitForStill(strip)
      var at = strip.mapToItem(page, strip.labelWidth + 60, strip.height / 2)
      mouseMove(page, at.x, at.y)
      tryVerify(function() { return strip.cursorIndex > 0 }, 2000, "a sample is read")
      var read = strip.cursorIndex
      Oc.Client.socket.deliver(status(2))
      wait(50)
      compare(strip.cursorIndex, read)
      mouseMove(page, 0, 0)
      wait(50)
      compare(strip.cursorIndex, -1, "back to now")
      mon1.close()
    }

    // The samples' clock jumps over a suspend. The mean step went for each
    // sample's, so for two minutes after waking one of 5 s ago read "-20 min".
    function test_62_a_sample_after_a_suspend_is_as_old_as_it_says() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.cpu.reading = { temp: 50, package_w: 30, threads: [] }
      var t = [], temp = []
      for (var i = 0; i < 120; i++) { t.push(1000 + i + (i < 60 ? 0 : 8 * 3600)); temp.push(40 + i % 7) }
      s.history = { t: t, series: { cpu_temp: temp } }
      Oc.Client.socket.deliver(s)
      mon1.ipc.page("cpu")
      var live = findItem(mon1.currentPage, function(i) { return i.ageText !== undefined && i.keyStep !== undefined })
      live.keyStep(-1)
      compare(live.ageText, "\u22125 s")
      for (i = 0; i < 12; i++) live.keyStep(-1)
      compare(live.ageText, "\u2212481 min", "before it")
      mon1.close()
    }

    // A daemon that stopped while a past sample was read left a TypeError
    // in the log: the page is still there when the status goes.
    function test_68_a_stopped_daemon_takes_the_sample_read_with_it() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.cpu.reading = { temp: 50, package_w: 30, threads: [] }
      s.history = { t: [1000, 1001, 1002], series: { cpu_temp: [50, 51, 50] } }
      Oc.Client.socket.deliver(s)
      mon1.ipc.page("cpu")
      var live = findItem(mon1.currentPage, function(i) { return i.ageText !== undefined && i.keyStep !== undefined })
      live.keyStep(-1)
      compare(live.ageText, "\u22122 s")
      failOnWarning(/TypeError/)
      Oc.Client.disconnect()
      wait(50)
      mon1.close()
    }

    // The arrows open and close the section the cursor is on. The Memory
    // page took them for its Timings and did nothing.
    function test_46_the_arrows_open_the_memory_timings() {
      connectWithStatus("custom")
      Oc.Client.socket.deliver(Object.assign(forkStatus("custom", ["custom"]), {
        mem: { timings: { source: "umc", mclk_mhz: 3200, cl: 40, trcd: 52, trp: 52, tras: 103, trc: 154 } } }))
      mon1.ipc.page("memory")
      var page = mon1.currentPage
      mon1.moveCursor(1)
      var section = page.focused.parent
      compare(section.name, "Timings")
      compare(section.expanded, false)
      verify(mon1.focusedTakesArrows(), "the arrows go to the page")
      page.stepFocused(1)
      compare(section.expanded, true)
      page.stepFocused(-1)
      compare(section.expanded, false)
      mon1.close()
    }

    // The link to a section's rarer settings went as soon as it had opened
    // them, and the cursor with it: the next →, or the same one held down,
    // left the page.
    function test_86_an_opened_link_keeps_the_cursor_data() {
      return [{ tag: "SMT · C-states" }, { tag: "TDC · EDC" }]
    }
    function test_86_an_opened_link_keeps_the_cursor(data) {
      connectWithStatus("custom")
      Oc.Client.socket.deliver(forkStatus("custom", ["custom"]))
      mon1.open()
      mon1.openPage("cpu")
      var page = mon1.currentPage
      var keys = findItem(mon1, function(i) { return i.moveRequested !== undefined })
      var link = findItem(page, function(i) { return i.toggled !== undefined && i.open !== undefined && i.text.indexOf(data.tag) >= 0 })
      while (page.focused !== link) keys.moveRequested(0, 1)
      keys.moveRequested(1, 0)
      verify(link.open)
      keys.moveRequested(1, 0)
      compare(mon1.page, "cpu")
      verify(link.visible && link.hasCursor, "the cursor stays on it")
      keys.moveRequested(-1, 0)
      verify(!link.open, "← closes it again")
      keys.moveRequested(1, 0)
      keys.moveRequested(0, 1)
      verify(!link.visible, "it goes when the cursor moves on")
      page.stateExtraOpen = page.limitExtraOpen = false
      while (page.focused !== link) keys.moveRequested(0, 1)
      keys.moveRequested(1, 0)
      failOnWarning(/Binding loop/)
      Oc.Client.disconnect()
      mon1.close()
    }

    // The daemon ends a Keep window at once, the status up to a second
    // later. A second press in that time (a double click, a held Enter)
    // brought up "nothing to confirm" over a profile that was kept.
    function test_30_a_second_keep_is_no_error() {
      var open = false, answered = 0
      var openWindow = function() {
        open = true
        var s = forkStatus("custom", ["custom"])
        s.pending = { profile: "custom", previous: "eco", remaining: 9, kind: "keep", stays: [] }
        Oc.Client.socket.deliver(s)
      }
      var answer = function(refusal) {
        var sent = sentMessages()
        while (answered < sent.length) {
          var id = sent[answered++].id
          if (open && !refusal) Oc.Client.socket.deliver({ id: id, ok: true, result: { profile: "custom" } })
          else Oc.Client.socket.deliver({ id: id, ok: false, error: refusal || "nothing to confirm" })
          if (!refusal) open = false
        }
      }
      connectWithStatus("custom")
      openWindow()
      Oc.Client.keep()
      answer()
      Oc.Client.keep()
      answer()
      compare(Oc.Client.error, "", "kept, then one more press")
      compare(sentMessages().length, 1)

      // A Revert is never passed over, not even while Keep has no answer:
      // it goes out, or says that it came too late.
      Oc.Client.revert()
      answer()
      compare(Oc.Client.error, "nothing to confirm")
      openWindow()
      Oc.Client.socket.clearWritten()
      answered = 0
      Oc.Client.keep()
      Oc.Client.revert()
      compare(sentMessages().map(function(m) { return m.cmd }).join(" "), "confirm revert")
      answer()
      Oc.Client.socket.clearWritten()
      answered = 0

      // The next window takes a press again, also after a refused one.
      openWindow()
      Oc.Client.revert()
      answer("only a reboot undoes STAPM")
      compare(Oc.Client.error, "only a reboot undoes STAPM")
      Oc.Client.keep()
      answer()
      compare(Oc.Client.error, "")
      compare(sentMessages().map(function(m) { return m.cmd }).join(" "), "revert confirm")

      // The daemon's next status can come before its answer.
      openWindow()
      Oc.Client.keep()
      openWindow()
      Oc.Client.keep()
      answer()
      Oc.Client.keep()
      answer()
      compare(Oc.Client.error, "")
      compare(sentMessages().length, 3)

      // One that waits behind an edit goes with the connection; the next
      // counts again.
      openWindow()
      Oc.Client.liveEdit("cpu.boost", true)
      Oc.Client.flushLive()
      Oc.Client.revert()
      Oc.Client.disconnect()
      Oc.Client.connect()
      Oc.Client.socket.clearWritten()
      openWindow()
      Oc.Client.revert()
      compare(sentMessages().map(function(m) { return m.cmd }).join(" "), "revert")
    }

    // The dim "(stock 88)" after a limit the profile sets is the way back:
    // a click on it did nothing on the CPU page.
    function test_72_a_click_on_a_limits_stock_value_clears_it() {
      resetOffline()
      Oc.Client.connect()
      var s = forkStatus("custom", ["custom"])
      s.profiles[1].tune = { smu: { fast_w: 65 } }
      s.smu = { applied: { fast_w: 65 }, limits: { fast_limit: 65 }, stock: { fast_limit: 88 }, needs_reboot: [] }
      Oc.Client.socket.deliver(s)
      mon1.ipc.page("cpu")
      var tail = findItem(mon1.currentPage, function(i) { return i.visible && i.resets === true })
      verify(tail, "the row offers its way back")
      waitForStill(tail)
      failOnWarning(/TypeError/)
      Oc.Client.socket.clearWritten()
      mouseClick(tail)
      Oc.Client.flushLive()
      var edits = sentMessages().filter(function(m) { return m.cmd === "edit" })
      compare(edits.length, 1)
      compare(edits[0].profile, "custom")
      compare(JSON.stringify(edits[0].changes), "{\"smu.fast_w\":null}")
      mon1.close()
    }

    // The same on a clock that was at stock until a moment ago: no status
    // has shown the change yet.
    function test_80_a_clock_just_changed_goes_back_with_a_click() {
      resetOffline()
      Oc.Client.connect()
      var s = forkStatus("custom", ["custom"])
      s.cpu.knobs = { hw_min_mhz: 400, hw_max_mhz: 5000, nonlinear_mhz: 2400, min_mhz: 2400, max_mhz: 5000 }
      Oc.Client.socket.deliver(s)
      mon1.ipc.page("cpu")
      var row = findItem(mon1.currentPage, function(i) { return i.figureNeed !== undefined && i.stock === 5000 })
      waitForStill(row)
      Oc.Client.socket.clearWritten()
      mouseWheel(row, row.width / 2, row.height / 2, 0, -120, Qt.NoButton, Qt.ShiftModifier)
      Oc.Client.flushLive()
      editReply(sentMessages()[0], "custom")
      var tail = findItem(row, function(i) { return i.visible && i.resets !== undefined })
      compare(tail.text, "(stock 5000)")
      waitForStill(tail)
      mouseClick(tail)
      Oc.Client.flushLive()
      compare(sentMessages().map(function(m) { return JSON.stringify(m.changes) }).join(" "), "{\"cpu.max_mhz\":4900} {\"cpu.max_mhz\":null}")
      mon1.close()
    }

    // A profile that is opened moves the rows: the daemon's message comes in
    // above them, a Keep window goes, a copy leaves the folded ones. The
    // second half of a double click then lies on another profile.
    function test_79_a_double_click_opens_one_profile_data() {
      return [
        { tag: "the message comes", from: "quick", name: "slow", then: { message: "Applied \"slow\"" } },
        { tag: "the Keep window goes", from: "custom", name: "stock", first: { pending: { profile: "custom", previous: "stock", remaining: 15, kind: "keep" } } },
        { tag: "a copy is no longer folded", from: "custom", name: "custom-4" },
      ]
    }
    function test_79_a_double_click_opens_one_profile(data) {
      var state = function(active, more) {
        var s = Object.assign(forkStatus(active, ["custom", "custom-2", "custom-3", "custom-4", "custom-5", "quick", "slow"]), more)
        s.profiles.unshift({ name: "stock", builtin: true, tune: {} })
        return s
      }
      resetOffline()
      Oc.Client.connect()
      Oc.Client.socket.deliver(state(data.from, data.first))
      mon1.open()
      var page = mon1.currentPage
      page.copiesOpen = true
      var row = findItem(page, function(i) { return i.armedNote !== undefined && i.modelData && i.modelData.name === data.name })
      waitForStill(row)
      var at = row.mapToItem(stage, 60, 15)
      Oc.Client.socket.clearWritten()
      var layOut = function(item) {
        for (var i = 0; i < item.children.length; i++) layOut(item.children[i])
        if (typeof item.forceLayout === "function") item.forceLayout()
      }
      var asked = []
      var answer = function() {
        var m = sentMessages()
        if (m.length === 0) return
        Oc.Client.socket.clearWritten()
        asked.push(m[0].cmd + " " + m[0].profile)
        editReply(m[0], m[0].profile)
        Oc.Client.socket.deliver(state(m[0].profile, data.then))
        layOut(mon1.bodyItem)
      }
      Oc.Client.socket.writtenChanged.connect(answer)
      mouseDoubleClickSequence(stage, at.x, at.y)
      Oc.Client.socket.writtenChanged.disconnect(answer)
      compare(asked.join(", "), "apply " + data.name)
      mon1.close()
    }

    // "Click again to delete", "click again": the second half of a double
    // click comes before anyone has read that.
    function test_81_a_double_click_answers_no_question() {
      resetOffline()
      Oc.Client.connect()
      var s = forkStatus("eco", ["custom", "custom-2", "custom-3"])
      s.profiles.unshift({ name: "max", builtin: true, risky: true, tune: { smu: { stapm_w: 110 } } })
      Oc.Client.socket.deliver(s)
      mon1.open()
      var page = mon1.currentPage
      page.copiesOpen = true
      var bin = findItem(page, function(i) { return i.deleteItem !== undefined && i.modelData && i.modelData.name === "custom-2" }).deleteItem
      waitForStill(bin)
      Oc.Client.socket.clearWritten()
      mouseDoubleClickSequence(bin)
      compare(page.deleting, "custom-2")
      var max = findItem(page, function(i) { return i.armedNote !== undefined && i.modelData && i.modelData.name === "max" })
      mouseDoubleClickSequence(max)
      compare(page.armed, "max")
      compare(sentMessages().length, 0)
      mouseClick(max)
      compare(sentMessages().map(function(m) { return m.cmd + " " + m.profile }).join(", "), "apply max")
      mon1.close()
    }

    // A rule that goes makes the page shorter: scrolled to its end, the
    // switch above the rules comes under the pointer, and the second half
    // of a double click on the first rule's ✕ switched the automation.
    function test_82_a_double_click_on_a_rule_leaves_the_switch_alone() {
      var rules = "abcdefghijkl".split("").map(function(n) { return { matcher: "process:" + n, profile: "custom" } })
      var answer = openRules(rules)
      var page = mon1.currentPage, view = mon1.scroller
      var row = findItem(page, function(i) { return i.pillX !== undefined && i.label === "a" })
      waitForStill(row)
      view.contentY = view.contentHeight - view.height
      var at = row.mapToItem(stage, row.width - 8, 16)
      var layOut = function(item) {
        for (var i = 0; i < item.children.length; i++) layOut(item.children[i])
        if (typeof item.forceLayout === "function") item.forceLayout()
      }
      // The page slides to its new end before the second press comes.
      var answerAtOnce = function() { answer(); layOut(mon1.bodyItem); view.contentY = view.contentHeight - view.height }
      var asked = function() { return sentMessages().map(function(m) { return m.cmd + (m.enabled === undefined ? "" : " " + m.enabled) }).join(", ") }
      Oc.Client.socket.writtenChanged.connect(answerAtOnce)
      mouseDoubleClickSequence(stage, at.x, at.y)
      Oc.Client.socket.writtenChanged.disconnect(answerAtOnce)
      compare(asked(), "rule-del")
      // One on the switch itself still is two clicks.
      Oc.Client.socket.clearWritten()
      mouseDoubleClickSequence(findItems(page, function(i) { return i.shownChecked !== undefined }).pop())
      compare(asked(), "auto true, auto false")
      mon1.close()
    }

    // With few names the picker's strip opens in the place of the pill just
    // clicked: the second half of a double click picked the name that came
    // under the pointer.
    function test_83_a_double_click_on_a_picker_picks_nothing_data() {
      return [{ tag: "boot" }, { tag: "fallback" }]
    }
    function test_83_a_double_click_on_a_picker_picks_nothing(data) {
      resetOffline()
      Oc.Client.connect()
      var s = forkStatus("balanced", [])
      s.profiles = ["stock", "eco", "balanced", "performance", "max"].map(function(n) { return { name: n, builtin: true, risky: n === "max", tune: {} } })
      s.base = "balanced"
      s.boot_apply = true
      s.watchdog = { enabled: true, cpu_max_c: 98, gpu_max_c: 100, seconds: 5, on_errors: true, fallback: "balanced" }
      Oc.Client.socket.deliver(s)
      mon1.open()
      mon1.openPage("safety")
      var page = mon1.currentPage
      var pick = data.tag === "boot" ? findNamed(page, "bootPick")
        : findItem(page, function(i) { return i.closedWidth !== undefined && i.objectName !== "bootPick" })
      waitForStill(pick)
      Oc.Client.socket.clearWritten()
      var layOut = function(item) {
        for (var i = 0; i < item.children.length; i++) layOut(item.children[i])
        if (typeof item.forceLayout === "function") item.forceLayout()
      }
      var opened = function() { layOut(page) }
      var at = pick.mapToItem(stage, pick.width / 2, pick.height / 2)
      pick.pickingChanged.connect(opened)
      mouseDoubleClickSequence(stage, at.x, at.y)
      pick.pickingChanged.disconnect(opened)
      compare(sentMessages().map(function(m) { return m.cmd }).join(", "), "")
      verify(pick.picking, "the names are open")
      mon1.close()
    }

    // The same for a button that asks: "Clean up" ("Delete 1?") on Home and
    // "Calibrate fans" on the Fans page.
    function test_84_a_double_click_does_not_answer_a_button_data() {
      return [{ tag: "clean up" }, { tag: "calibrate" }]
    }
    function test_84_a_double_click_does_not_answer_a_button(data) {
      fanWorld({ a: ownFans(30) }, "a")
      var asking
      if (data.tag === "clean up") {
        var s = forkStatus("a", ["a", "custom-2", "custom-3", "custom-4"])
        s.profiles[2].tune = {}   // what the built-in sets
        Oc.Client.socket.deliver(s)
        mon1.ipc.page("home")
        asking = function() { return mon1.currentPage.deleting === "*" }
      } else asking = function() { return mon1.currentPage.confirmCalibrate }
      var words = mon1.strings.t(data.tag === "clean up" ? "home.copies.clean" : "fans.calibrate")
      var button = findItem(mon1.currentPage, function(i) { return i.primary !== undefined && i.text === words })
      mon1.ensureVisible(button)
      waitForStill(button)
      var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "delete" || m.cmd === "fans" && m.req.cmd === "calibrate" }).length }
      mouseDoubleClickSequence(button)
      compare(asked(), 0)
      verify(asking(), "the question stands")
      wait(Qt.styleHints.mouseDoubleClickInterval + 50)
      mouseClick(button)
      compare(asked(), 1)
      mon1.close()
    }

    function test_88_a_long_tooltip_is_over_its_item() {
      connectWithStatus("custom")
      mon1.open()
      mon1.openPage("cpu")
      var line = findItem(mon1.currentPage, function(i) { return i.lead !== undefined })
      waitForStill(line)
      mouseMove(line, 20, 5)
      mouseMove(line, 21, 5)
      var tip = null
      tryVerify(function() { tip = findItem(line, function(i) { return i.wanted === true && !!i.popup && i.popup.visible }); return tip !== null }, 2000)
      compare(tip.popup.width, tip.maxWidth, "its text needs more than one line")
      compare(tip.popup.x, (line.width - tip.popup.width) / 2)
      mouseMove(line, 20, -50)
      mon1.close()
    }
    function test_89_a_tooltip_comes_after_its_own_delay() {
      connectWithStatus("custom")
      mon1.open()
      mon1.openPage("safety")
      var page = mon1.currentPage
      var section = findItem(page, function(i) { return i.isSection === true })
      section.setExpanded(false)
      page.cursor = page.focusables.indexOf(section.header)
      mon1.toggleHelp()
      var tip = findItem(section, function(i) { return i.wanted === true })
      compare(tip.delay, 0)
      tryVerify(function() { return !!tip.popup && tip.popup.visible }, 100, "help asked for by key is there at once")
      mon1.close()
    }
    function test_90_the_help_key_opens_the_sections_help_data() {
      return [{ tag: "cpu", helps: ["", "cpu.clocks.info", "cpu.limits.info", "cpu.co.info"] },
        { tag: "gpu", helps: ["", "gpu.limits.info", "gpu.profile.tip", "gpu.clients.info"] }]
    }
    function test_90_the_help_key_opens_the_sections_help(data) {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.caps.gpu = true
      s.gpu.knobs = { power_w: 140, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 600, max_mhz: 2400, power_profile: "base", power_profiles: ["base", "power_saving"] }
      s.cpu.knobs = { hw_min_mhz: 400, hw_max_mhz: 5000, nonlinear_mhz: 2400, min_mhz: 2400, max_mhz: 5000, pstate_mode: "active", pstate_modes: ["active", "passive"] }
      s.cpu.cores = [{ core: 0, cpu: 0, tier: "fast" }, { core: 1, cpu: 1, tier: "fast" }]
      Oc.Client.socket.deliver(s)
      mon1.open()
      mon1.openPage(data.tag)
      var page = mon1.currentPage, seen = []
      var keys = findItem(mon1, function(i) { return i.moveRequested !== undefined })
      var help = function() {
        var tip = findItem(page, function(i) { return i.wanted === true })
        return tip === null ? "" : tip.text
      }
      keys.moveRequested(0, 1)
      var first = page.focused
      do {
        keys.textKey("?", Qt.ShiftModifier)
        var text = help()
        var name = data.helps.filter(function(h) { return h !== "" && text.indexOf(mon1.strings.t(h)) === 0 })[0] || text
        if (seen.indexOf(name) < 0) seen.push(name)
        keys.moveRequested(0, 1)
        compare(help(), "", "it goes when the cursor moves on")
      } while (page.focused !== first)
      compare(seen.join(", "), data.helps.join(", "))
      mon1.close()
    }

    // A touchpad and a fine wheel send a notch in small parts, and each part
    // counted as a notch: one turn of the wheel by one click moved the GPU's
    // power limit by eight watts instead of one.
    function test_91_a_notch_in_parts_is_one_step() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.caps.gpu = true
      s.gpu.knobs = { power_w: 140, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 600, max_mhz: 2400 }
      s.profiles[1].tune.gpu = { power_w: 140 }
      Oc.Client.socket.deliver(s)
      mon1.ipc.page("gpu")
      var slider = findItem(mon1.currentPage, function(i) { return i.stagedFrom === 150 })
      waitForStill(slider)
      var turn = function(parts, times) {
        for (var i = 0; i < times; i++) mouseWheel(slider, slider.labelWidth + 40, slider.height / 2, 0, parts, Qt.NoButton, Qt.ShiftModifier)
        return slider.shownValue
      }
      compare(turn(15, 8), 141, "one notch in eighths")
      compare(turn(15, 4), 141, "half a notch")
      compare(turn(-15, 7), 141, "the other way: the half does not count")
      compare(turn(-15, 1), 140)
      compare(turn(120, 1), 141, "a whole one")
      compare(turn(360, 1), 142, "one event is one step at most")
      mon1.close()
    }

    // The first line of the CPU and GPU pages cut the verdict before the
    // part's name: "Ryzen… · co-20 active · edits save to it · test… 10 min
    // ago" of a failed test.
    function test_92_a_profiles_verdict_is_whole_data() {
      var test = function(passed) { return { kind: "cpu", time: 400, seconds: 600, passed: passed, errors: passed ? 0 : 3 } }
      return [
        { tag: "failed", name: "co-20", test: test(false), words: "test failed", says: "test failed 10 min ago" },
        { tag: "no room for the time", name: "custom-11-quiet", test: test(false), words: "test failed", says: "test failed" },
        { tag: "passed", name: "custom-11", test: test(true), words: "kept and tested" },
        { tag: "no test", name: "custom-11", test: null, words: "kept, not tested" }
      ]
    }
    function test_92_a_profiles_verdict_is_whole(d) {
      connectWithStatus("custom")
      var s = forkStatus(d.name, [d.name])
      s.time = 1000
      s.cpu.model = "AMD Ryzen 5 8500G w/ Radeon 740M Graphics"
      Object.assign(s.profiles.find(function(p) { return p.name === d.name }), { risky: true, confirmed: true, tune: { smu: { fast_w: 100 } }, cpu_test: d.test })
      Oc.Client.socket.deliver(s)
      mon1.open()
      ;["cpu", "gpu"].forEach(function(page) {
        mon1.openPage(page)
        var strip = findItem(mon1.currentPage, function(i) { return i.verdictState !== undefined })
        waitForStill(strip)
        var verdict = findItem(strip, function(i) { return i.visible && i.shrinkIndex !== undefined })
        compare(cutTexts(verdict), [], page)
        var says = verdict.items.map(function(i) { return i.text }).join(" ")
        if (d.says) compare(says, d.says, page)
        compare(says.indexOf(d.words), 0, page + ": " + says)
        verify(verdict.mapToItem(strip, verdict.width, 0).x <= strip.width + 0.5, page + ": inside the page")
      })
      mon1.close()
    }

    // The daemon skips a rule for a profile that was active during two
    // unclean shutdowns in a row; its row says so as for a never-kept one.
    function test_93_a_rule_the_daemon_skips_is_marked() {
      openRules([{ matcher: "steam-game", profile: "oc" }])
      var s = forkStatus("custom", ["custom", "oc"])
      s.rules = [{ matcher: "steam-game", profile: "oc" }]
      var told = [{}, { risky: true }, { risky: true, confirmed: true, crashes: 1 }, { risky: true, confirmed: true, crashes: 2 }].map(function(p) {
        Object.assign(s.profiles[2], p)
        Oc.Client.socket.deliver(JSON.parse(JSON.stringify(s)))
        var row = findItem(mon1.currentPage, function(i) { return i.warnTooltip !== undefined })
        return row.warn ? row.warnTooltip : ""
      })
      compare(told, ["", "Not kept: rules won't apply it until it is", "", "Crashed twice: rules skip it until it has run 30 min"])
      mon1.close()
    }

    function test_94_a_second_message_has_its_own_time() {
      connectWithStatus("custom")
      mon1.open()
      var line = findNamed(mon1, "ocResult")
      Oc.Client.socket.deliver(Object.assign({}, Oc.Client.status, { message: "Applied \"max\"" }))
      compare(line.text, "Applied Max")
      wait(mon1.toastMs - 1000)
      Oc.Client.socket.deliver(Object.assign({}, Oc.Client.status, { message: "Reverted to \"custom\" (by request)" }))
      wait(1500)
      compare(line.text, "Reverted to custom (by request)")
      tryCompare(line, "text", "", mon1.toastMs)
      mon1.close()
    }

    // Each status, so once a second, was taken for a new test: the marks
    // went, and the next line put the old errors at its own time.
    function test_95_a_tests_error_marks_stay() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.time = 1000
      s.stress = { kind: "cpu", profile: "custom", started: 990, seconds: 100 }
      Oc.Client.socket.deliver(s)
      mon1.open()
      mon1.openPage("test")
      var bar = findItem(mon1.currentPage, function(i) { return i.visible && i.errorTicks !== undefined })
      var line = function(t, errors) {
        Oc.Client.socket.deliver({ event: "test-progress", kind: "cpu", phase: "all cores", t: t, errors: errors, cores: [{ core: 0, blocks: 1, errors: errors }] })
      }
      var told = function() { return [bar.errorTicks.join(), bar.errorTips.join(), bar.failed].join("|") }
      line(10, 0)
      line(20, 1)
      var first = "0.2|error at 0:20 \u00b7 core 0|false"
      compare(told(), first)
      Oc.Client.socket.deliver(s)
      compare(told(), first, "a status")
      line(30, 1)
      compare(told(), first, "the next line")
      Oc.Client.socket.deliver({ event: "test-done", kind: "cpu", passed: false, errors: 1, recorded: true, detail: "" })
      Oc.Client.socket.deliver(Object.assign({}, s, { stress: null }))
      compare(told(), first, "after the test")
      mon1.close()
    }

    // "1h" ran the default 30 minutes, "-5" the daemon's two, and a test
    // there is none of was asked for: "ok" to all three.
    function test_96_the_shell_command_starts_what_it_was_asked_for() {
      connectWithStatus("custom")
      var hook = Array.prototype.find.call(mon1.resources, function(r) { return r.target === "qqq.oc.test" })
      var start = function(kind, minutes) {
        Oc.Client.socket.clearWritten()
        var said = hook.start(kind, minutes)
        return said + " " + sentMessages().map(function(m) { return m.kind + " " + (m.seconds || m.core_seconds) }).join()
      }
      compare(start("cpu", "2"), "ok cpu 120")
      compare(start("cpu-per-core", "10"), "ok cpu-per-core 600")
      compare(start("cpu", ""), "ok cpu 1800")
      ;["1h", "-5", "0"].forEach(function(m) { compare(start("cpu", m), "error: the minutes must be a number above 0 ") })
      compare(start("foo", "2"), "error: the test must be cpu, cpu-per-core, gpu or mem ")
      mon1.close()
    }

    // A point outside the chart's 20 to 100 °C is drawn at its edge: the one
    // of the "Full" curve is at 0 °C, and a point can be dragged up to 110.
    // It was looked for where it is not drawn, so nothing took hold of it.
    function test_97_a_point_is_taken_where_it_is_drawn_data() {
      return [
        { tag: "Full", points: [[0, 100]], index: 0 },
        { tag: "past the right edge", points: [[40, 20], [110, 100]], index: 1 },
      ]
    }
    function test_97_a_point_is_taken_where_it_is_drawn(d) {
      var page = createTemporaryObject(curveOnPage, stage)
      var ed = page.editor
      ed.points = d.points
      var dot = findItems(ed, function(i) { return i.keyed !== undefined && i.pt !== undefined })[d.index]
      var at = dot.mapToItem(ed, dot.width / 2, dot.height / 2)
      dragPoint(ed, at.x, at.y, ed.xOf(70), ed.yOf(80))
      compare(JSON.stringify(page.sent), JSON.stringify([d.points.slice(0, d.index).concat([[70, 80]])]))
    }

    // A double click of the right button took a point away and put one back.
    function test_98_a_double_right_click_adds_no_point() {
      var page = createTemporaryObject(curveOnPage, stage)
      var ed = page.editor
      mouseDoubleClickSequence(ed, ed.xOf(60), ed.yOf(50), Qt.RightButton)
      compare(JSON.stringify(page.sent), "[[[40,20],[80,100]]]")
    }

    // Straight above or under a point there is no room for another: the
    // double click changed nothing, but went out as a change, which on a
    // built-in makes a copy and opens it.
    function test_99_a_double_click_that_adds_nothing_is_no_change() {
      var page = createTemporaryObject(curveOnPage, stage)
      var ed = page.editor
      mouseDoubleClickSequence(ed, ed.xOf(60), ed.yOf(90))
      compare(JSON.stringify(page.sent), "[]")
      mouseDoubleClickSequence(ed, ed.xOf(70), ed.yOf(80))
      compare(JSON.stringify(page.sent), "[[[40,20],[60,50],[70,80],[80,100]]]")
    }

    // A drag that ends outside the chart, as one to 100 % easily does: the
    // point's figures stayed over the chart until the pointer came back.
    function test_100_the_readout_goes_with_the_drag() {
      var page = createTemporaryObject(curveOnPage, stage)
      var ed = page.editor
      ed.y = 60
      var readout = findItem(ed, function(i) { return i.probe !== undefined && i.has !== undefined })
      mouseMove(ed, ed.xOf(60), ed.yOf(50))
      verify(readout.visible, "over a point")
      dragPoint(ed, ed.xOf(60), ed.yOf(50), ed.xOf(60), -30)
      compare(JSON.stringify(page.sent), "[[[40,20],[60,100],[80,100]]]")
      verify(!readout.visible, "outside")
    }

    // Dragged back before the daemon has answered: the way back was no
    // change against the curve it still showed, and was not sent.
    function test_101_a_point_dragged_back_at_once_goes_back() {
      var page = createTemporaryObject(curveOnPage, stage)
      var ed = page.editor
      dragPoint(ed, ed.xOf(60), ed.yOf(50), ed.xOf(60), ed.yOf(80))
      dragPoint(ed, ed.xOf(60), ed.yOf(80), ed.xOf(60), ed.yOf(50))
      var both = "[[[40,20],[60,80],[80,100]],[[40,20],[60,50],[80,100]]]"
      compare(JSON.stringify(page.sent), both)
      ed.points = [[40, 20], [60, 80], [80, 100]]
      mouseClick(ed, ed.xOf(60), ed.yOf(50))
      compare(ed.shown[1][1], 50, "until the second one is there too")
      ed.points = page.sent[1]
      compare(ed.draft, null)
      compare(JSON.stringify(page.sent), both, "a click is no change")
    }

    // A sensor that cannot be read keeps its last temperature in
    // omarchy-fand's status, or has none: the live dot stood there, or at
    // the chart's left edge, while the fan ran at full speed.
    function test_102_a_lost_sensor_has_no_place_on_the_curve() {
      connectWithStatus("custom")
      mon1.ipc.page("fans")
      var asked = function() { return sentMessages().filter(function(m) { return m.cmd === "fans" })[0] }
      tryVerify(function() { return asked() !== undefined }, 2000, "the page asks omarchy-fand")
      var page = mon1.currentPage
      var ed = page.focusables.filter(function(f) { return f && f.draft !== undefined })[0]
      var seen = [{}, { ok: false }, { ok: false, temp: null, held: null }].map(function(change) {
        var st = fandStatus()
        Object.assign(st.sensors[0], change)
        page.fst = st
        return String(ed.currentTemp)
      })
      compare(seen.join(), "50,NaN,NaN")
      mon1.close()
    }

    // A key step showed its own value for 1.5 s, whatever the page had made
    // of it: a Min clock at the Max ran on, the way back did nothing until
    // it was down again, and a wheel notch counted from it as well.
    function test_103_a_key_step_starts_from_what_is_set() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.caps.gpu = true
      s.gpu.knobs = { power_w: 140, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 700, max_mhz: 800 }
      s.profiles[1].tune.gpu = { min_mhz: 700, max_mhz: 800 }
      Oc.Client.socket.deliver(s)
      mon1.ipc.page("gpu")
      var min = findItems(mon1.currentPage, function(i) { return i.ghostValue !== undefined && i.keyStep !== undefined })[2]
      compare(min.shownValue, 700)
      for (var i = 0; i < 5; i++) min.keyStep(1)
      compare(min.shownValue, 800, "no higher than the Max")
      min.keyStep(-1)
      compare(min.shownValue, 750)
      Oc.Client.revert()
      mon1.close()
    }

    // A row over the page opens the test it names also when the Test page is
    // open already, on a tab picked by hand.
    function test_104_a_row_picks_its_test_on_the_open_page() {
      connectWithStatus("custom")
      mon1.ipc.page("test")
      var page = mon1.currentPage
      var tab = findItem(page, function(i) { return i.visible && i.text === "GPU" })
      waitForStill(tab)
      mouseClick(tab)
      compare(page.shownKind, "gpu")
      var row = findItem(mon1.bodyItem, function(i) { return i.visible && /^Memory not tested/.test(i.text || "") })
      verify(row, "the row shows")
      mouseClick(row)
      compare(page.shownKind, "mem")
      mon1.close()
    }

    // A change that waited while a rule opened another profile showed on
    // that one until the status after its answer, and a step counted from it.
    function test_105_a_rules_profile_shows_its_own_values() {
      var on = function(active, max) {
        var s = forkStatus(active, ["custom", "mine"])
        s.caps.gpu = true
        s.gpu.knobs = { power_w: 150, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 300, max_mhz: max }
        s.profiles[1].tune.gpu = { max_mhz: 2000 }
        s.profiles[2].tune.gpu = { max_mhz: 2200 }
        return s
      }
      connectOnEco(["custom", "mine"])
      Oc.Client.socket.deliver(on("custom", 2000))
      mon1.ipc.page("gpu")
      var max = findItems(mon1.currentPage, function(i) { return i.ghostValue !== undefined && i.keyStep !== undefined })[1]
      compare(max.shownValue, 2000)
      max.keyStep(-1)
      compare(max.shownValue, 1950)
      Oc.Client.socket.deliver(on("mine", 2200))
      compare(max.shownValue, 2200)
      Oc.Client.discardStaged()
      mon1.close()
    }

    // The answer about a rule goes into the last status. The page took that
    // for the next one: a limit set just before went back to its old value
    // for up to a second, and the next step counted from there.
    function test_106_a_watchdog_limit_stays_when_a_rule_changes() {
      var rules = ["a", "b"].map(function(n) { return { matcher: "process:" + n, profile: "custom" } })
      var st = Object.assign(forkStatus("custom", ["custom"]), { rules: rules,
        watchdog: { enabled: true, cpu_max_c: 80, gpu_max_c: 90, seconds: 5, on_errors: true, fallback: "stock" } })
      connectWithStatus("custom")
      Oc.Client.socket.deliver(st)
      mon1.ipc.page("safety")
      var page = mon1.currentPage
      var stepper = findItem(page, function(i) { return i.visible && i.stepBy !== undefined })
      var asked = function(cmd) { return sentMessages().filter(function(m) { return m.cmd === cmd }) }
      Oc.Client.socket.clearWritten()
      page.stepWatchdog("cpu_max_c", 81)
      tryVerify(function() { return asked("watchdog").length === 1 }, 2000, "the step goes out")
      Oc.Client.socket.deliver({ id: asked("watchdog")[0].id, ok: true, result: {} })
      page.ruleRequest("rule-del", { index: 0 })
      Oc.Client.socket.deliver({ id: asked("rule-del")[0].id, ok: true, result: { rules: rules.slice(1) } })
      compare(page.rules.length, 1)
      compare(stepper.valueText, "81 °C")
      mon1.close()
    }

    // A change that waits for the answer to the one before it was meant for
    // the copy that one made of a built-in. After the next status it went to
    // the built-in again: a second copy, which took over from the first.
    function test_107_a_waiting_fan_change_goes_into_the_copy() {
      connectOnEco([])
      mon1.ipc.page("fans")
      var asked = function(cmd) { return sentMessages().filter(function(m) { return m.cmd === cmd && !(m.req && m.req.cmd === "status") }) }
      tryVerify(function() { return sentMessages().some(function(m) { return m.cmd === "fans" }) }, 2000, "the page asks omarchy-fand")
      Oc.Client.socket.deliver({ id: sentMessages().filter(function(m) { return m.cmd === "fans" })[0].id, ok: true, result: fandStatus() })
      Oc.Client.socket.clearWritten()
      var page = mon1.currentPage
      page.saveCurve([[40, 20], [60, 60], [80, 100]])
      page.setBios(true)
      page.chooseCurve("silent")
      compare(asked("edit").length, 1)
      editReply(asked("edit")[0], "custom")
      Oc.Client.socket.deliver(forkStatus("custom", ["custom"]))
      Oc.Client.socket.deliver({ id: asked("fans")[0].id, ok: true, result: {} })
      compare(asked("edit").map(function(m) { return m.profile }), ["eco", "custom"])
      mon1.close()
    }

    // The profile's newest CPU run may be the per-core one: its verdict, a
    // failed core above all, stood there as the all-core test's.
    function test_108_the_cpu_page_names_the_test_that_ran() {
      connectWithStatus("custom")
      mon1.open()
      mon1.openPage("cpu")
      var says = [["cpu", true], ["cpu-per-core", true], ["cpu-per-core", false]].map(function(t) {
        var s = forkStatus("custom", ["custom"])
        s.cpu.cores = [{ core: 0, cpu: 0, tier: "fast" }]
        s.profiles[1].cpu_test = { kind: t[0], time: 400, seconds: 600, passed: t[1], errors: t[1] ? 0 : 3 }
        Oc.Client.socket.deliver(s)
        var line = findItem(mon1.currentPage, function(i) { return i.visible && /core test (passed|failed)/.test(i.text || "") })
        return line ? line.text : ""
      })
      compare(says, ["All-core test passed · 10 min", "Per-core test passed · 10 min", "Per-core test failed · 10 min"])
      mon1.close()
    }

    // On its way over the stock limit the GPU's power slider passes values
    // that go out at once. The last one was sent after the drag: it stayed
    // in the profile when the staged value was discarded.
    function test_109_a_value_passed_on_the_way_is_not_sent() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.caps.gpu = true
      s.gpu.knobs = { power_w: 120, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 600, max_mhz: 2400 }
      s.profiles[1].tune.gpu = { power_w: 120 }
      Oc.Client.socket.deliver(s)
      Oc.Client.socket.clearWritten()
      mon1.ipc.page("gpu")
      var slider = findItem(mon1.currentPage, function(i) { return i.stagedFrom === 150 })
      ;[130, 149, 180].forEach(function(w) { slider.moved(w) })
      compare(slider.shownValue, 180)
      wait(400)
      compare(sentMessages().filter(function(m) { return m.cmd === "edit" }), [])
      Oc.Client.discardStaged()
      compare(slider.shownValue, 120)
      compare(findText(mon1.currentPage, /149/), "", "nor said to be saved")
      mon1.close()
    }

    // The line at the foot of the CPU and GPU pages calls the last change
    // saved. It went on saying so when the daemon had refused the change
    // (a stability test runs) and the slider was back at the old value.
    function test_110_a_refused_change_is_not_called_saved() {
      connectWithStatus("custom")
      var s = forkStatus("custom", ["custom"])
      s.caps.gpu = true
      s.gpu.knobs = { power_w: 120, rpn_mhz: 300, rpe_mhz: 600, rp0_mhz: 2400, min_mhz: 600, max_mhz: 2400 }
      s.profiles[1].tune.gpu = { power_w: 120 }
      Oc.Client.socket.deliver(s)
      mon1.ipc.page("gpu")
      var slider = findItem(mon1.currentPage, function(i) { return i.stagedFrom === 150 })
      var answer = function(watts, reply) {
        Oc.Client.socket.clearWritten()
        slider.moved(watts)
        Oc.Client.flushLive()
        Oc.Client.socket.deliver(Object.assign({ id: sentMessages()[0].id }, reply))
        return findText(mon1.currentPage, /saved to/)
      }
      var no = { ok: false, error: "stop the test first (a cpu stability test is running)" }
      var yes = { ok: true, result: { profile: "custom", report: { changed: [], errors: [], notes: [] } } }
      compare([answer(130, no), answer(131, no)], ["", ""])
      compare(slider.shownValue, 120)
      compare(answer(132, yes), "Power (PL1) → 132 W · saved to Custom")
      // Nor one that was taken back later (a Revert, another client): the
      // daemon's message can read the same again.
      var holds = function(watts) {
        s = JSON.parse(JSON.stringify(s))
        s.profiles[1].tune.gpu.power_w = watts
        Oc.Client.socket.deliver(s)
        return findText(mon1.currentPage, /saved to/)
      }
      compare([holds(132), holds(125)], ["Power (PL1) → 132 W · saved to Custom", ""])
      mon1.close()
    }

    // What is changed while a profile is being opened goes into that one
    // (test_31), and the foot says so.
    function test_111_the_foot_names_the_profile_being_opened() {
      connectOnEco(["custom", "mine"])
      mon1.ipc.page("cpu")
      var page = mon1.currentPage
      var line = page.strings.t("cpu.clock.max") + " → 2200 MHz · saved to mine"
      Oc.Client.applyProfile("mine")
      page.edit("cpu.max_mhz", 2200)
      compare(findText(page, /saved to/), line)
      editReply(sentMessages()[0], "mine")
      Oc.Client.flushLive()
      var sent = sentMessages()[1]
      compare([sent.profile, sent.changes["cpu.max_mhz"]], ["mine", 2200])
      editReply(sent, "mine")
      var s = Object.assign(forkStatus("mine", ["custom", "mine"]), { message: "Applied \"mine\"" })
      s.profiles[2].tune = { cpu: { max_mhz: 2200 } }
      Oc.Client.socket.deliver(s)
      compare(findText(page, /saved to/), line)

      // Off a built-in, into the copy the change before this one made.
      Oc.Client.socket.deliver(forkStatus("eco", ["custom"]))
      Oc.Client.socket.clearWritten()
      for (var mhz of [2300, 2400]) {
        page.edit("cpu.max_mhz", mhz)
        compare(findText(page, /saved to/), line.replace("2200", mhz).replace("mine", "custom-2"))
        Oc.Client.flushLive()
        editReply(sentMessages().pop(), "custom-2")
      }
      mon1.close()
    }

    // The daemon tries again what the SMU was too busy to take back. The
    // answer's "Not applied" stayed in red over a setting that was on.
    function test_112_what_went_on_a_second_later_is_no_error() {
      connectWithStatus("custom")
      var status = function(profile, errors) {
        Oc.Client.socket.deliver(Object.assign({}, Oc.Client.status, { active: profile,
          last_report: { profile: profile, pending: false, report: { changed: [], errors: errors, notes: [] } } }))
      }
      var busy = ["co_all: busy", "fast: busy"]
      Oc.Client.applyProfile("stock")
      Oc.Client.socket.deliver({ id: sentMessages().pop().id, ok: true,
        result: { profile: "stock", pending: false, report: { changed: [], errors: busy, notes: [] } } })
      status("stock", busy)
      compare(mon1.footerText, "Not applied: co_all: busy · fast: busy")
      status("stock", ["fast: busy"])
      compare(mon1.footerText, "Not applied: fast: busy")
      // Another profile's apply says nothing about this one.
      status("custom", [])
      compare(mon1.footerText, "Not applied: fast: busy")
      status("stock", ["fast: busy"])
      status("stock", [])
      compare(mon1.footerText, "")
      // Nor does it touch what a request was refused for.
      Oc.Client.request("revert", null, Oc.Client.requestDone)
      Oc.Client.socket.deliver({ id: sentMessages().pop().id, ok: false, error: "nothing to revert" })
      status("stock", [])
      compare(mon1.footerText, "nothing to revert")
      mon1.close()
    }

    function test_9_closing_returns_to_the_glance_and_profiles() {
      connectWithStatus("custom")
      mon1.ipc.page("gpu")
      compare(mon1.page, "gpu")
      mon1.close()
      mon1.open()
      compare(mon1.page, "home")
      mon1.close()
    }
  }
}
