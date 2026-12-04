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
    }
}
