import QtQuick
import QtTest

import "../FacelockModel.js" as Model

Item {
    id: root
    width: 400
    height: 300

    TestCase {
        name: "FacelockModelTests"
        when: windowShown

        function test_emptyStatusDefaults() {
            let base = Model.emptyStatus()
            compare(base.installed, false)
            compare(base.modelCount, 0)
            compare(base.requireIr, true)
            compare(base.lastUpdated, null)
        }

        function test_parseStatusRejectsGarbage() {
            compare(Model.parseStatus(""), null)
            compare(Model.parseStatus(null), null)
            compare(Model.parseStatus(42), null)
            compare(Model.parseStatus("not json"), null)
        }

        function test_parseStatusFull() {
            let raw = '{"installed":true,"version":"0.3.0","package":"facelock-bin",'
                + '"configured":true,"enrolled":true,"modelCount":2,"lastUpdated":"2026-12-01",'
                + '"daemonRunning":true,"hyprlockIntegrated":true,"requireIr":false,'
                + '"hasIrCamera":true,"lockExplorerInstalled":true,"lockExplorerEnabled":true,'
                + '"lockFacePamExists":true,"lockExplorerDismissed":false,"hyprlockInstalled":true}'
            let s = Model.parseStatus(raw)
            compare(s.installed, true)
            compare(s.version, "0.3.0")
            compare(s.package, "facelock-bin")
            compare(s.modelCount, 2)
            compare(s.lastUpdated, "2026-12-01")
            compare(s.requireIr, false)
            compare(s.hasIrCamera, true)
            compare(s.lockExplorerEnabled, true)
            compare(s.hyprlockInstalled, true)
        }

        function test_parseStatusIgnoresSurroundingNoise() {
            let s = Model.parseStatus("some stderr line\n{\"installed\":true,\"modelCount\":1}\ntrailing")
            compare(s.installed, true)
            compare(s.modelCount, 1)
        }

        function test_parseStatusDefaultsAndBadModelCount() {
            let empty = Model.parseStatus("{}")
            compare(empty.requireIr, true)
            compare(empty.requireIrKnown, true)
            let unknownIr = Model.parseStatus('{"requireIr": null}')
            compare(unknownIr.requireIrKnown, false)
            compare(empty.hasIrCamera, false)
            compare(empty.hyprlockInstalled, false)
            compare(empty.modelCount, 0)
            compare(Model.parseStatus('{"modelCount": -3}').modelCount, 0)
            compare(Model.parseStatus('{"modelCount": "abc"}').modelCount, 0)
        }

        function test_barIconIsStable() {
            compare(Model.barIcon(), "󰱻")
        }

        function test_tooltipReflectsStatus() {
            compare(Model.tooltip(Model.emptyStatus()), "Facelock \u00b7 Not installed (click to install)")
            let enrolled = Model.parseStatus('{"installed":true,"configured":true,"enrolled":true,"daemonRunning":true,"modelCount":1}')
            compare(Model.tooltip(enrolled), "Facelock \u00b7 Enrolled (1 model)")
            let daemonDown = Model.parseStatus('{"installed":true,"configured":true,"enrolled":true,"daemonRunning":false,"modelCount":2}')
            compare(Model.tooltip(daemonDown), "Facelock \u00b7 Daemon inactive (2 models)")
        }

        function test_enableConfirmationRequiresCompletedOperation() {
            // Even if config on disk already reads requireIr: true while pending,
            // confirmation must not announce until requireIrEnableState is "ok" with a new token.
            let pendingDiskTrue = Model.parseStatus('{"requireIr":true,"requireIrEnableState":"pending","requireIrEnableToken":""}')
            let ev1 = Model.evaluateEnableConfirmation(pendingDiskTrue, true, "")
            compare(ev1.clearPending, false)
            compare(ev1.announce, false)

            // Failed restart/sync clears pending without announcing.
            let failed = Model.parseStatus('{"requireIr":false,"requireIrEnableState":"failed","requireIrEnableToken":""}')
            let ev2 = Model.evaluateEnableConfirmation(failed, true, "oldtok")
            compare(ev2.clearPending, true)
            compare(ev2.announce, false)

            // Stale ok token matching baseline does not re-announce.
            let stale = Model.parseStatus('{"requireIr":true,"requireIrEnableState":"ok","requireIrEnableToken":"oldtok"}')
            let ev3 = Model.evaluateEnableConfirmation(stale, true, "oldtok")
            compare(ev3.clearPending, false)
            compare(ev3.announce, false)

            // Fresh ok token while daemon is stopped clears pending without announcing.
            let stopped = Model.parseStatus('{"requireIr":true,"daemonRunning":false,"requireIrEnableState":"ok","requireIrEnableToken":"newtok"}')
            let ev4 = Model.evaluateEnableConfirmation(stopped, true, "oldtok")
            compare(ev4.clearPending, true)
            compare(ev4.announce, false)

            // Fresh ok token after daemon restart succeeds and daemon is running announces confirmation.
            let done = Model.parseStatus('{"requireIr":true,"daemonRunning":true,"requireIrEnableState":"ok","requireIrEnableToken":"newtok"}')
            let ev5 = Model.evaluateEnableConfirmation(done, true, "oldtok")
            compare(ev5.clearPending, true)
            compare(ev5.announce, true)
        }
    }
}
