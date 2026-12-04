.pragma library

function emptyStatus() {
  return {
    installed: false,
    version: "",
    package: "",
    configured: false,
    enrolled: false,
    modelCount: 0,
    lastUpdated: null,
    daemonRunning: false,
    hyprlockIntegrated: false,
    hyprlockInstalled: false,
    requireIr: true,
    requireIrKnown: true,
    requireIrEnableState: "idle",
    requireIrEnableToken: "",
    hasIrCamera: false,
    lockExplorerInstalled: false,
    lockExplorerEnabled: false,
    lockFacePamExists: false,
    lockExplorerDismissed: false
  }
}

function parseStatus(raw) {
  var base = emptyStatus()
  if (!raw || typeof raw !== "string") return null

  try {
    var text = raw.trim()
    var start = text.indexOf('{')
    var end = text.lastIndexOf('}')
    if (start !== -1 && end !== -1 && end > start) {
      text = text.substring(start, end + 1)
    }
    var parsed = JSON.parse(text)
    if (typeof parsed !== "object" || parsed === null) return null

    base.installed = Boolean(parsed.installed)
    base.version = String(parsed.version || "")
    base.package = String(parsed.package || "")
    base.configured = Boolean(parsed.configured)
    base.enrolled = Boolean(parsed.enrolled)
    var count = parseInt(parsed.modelCount, 10)
    base.modelCount = (!isNaN(count) && count >= 0) ? count : 0
    base.lastUpdated = parsed.lastUpdated || null
    base.daemonRunning = Boolean(parsed.daemonRunning)
    base.hyprlockIntegrated = Boolean(parsed.hyprlockIntegrated)
    base.hyprlockInstalled = Boolean(parsed.hyprlockInstalled)
    if (parsed.requireIr === null) {
      base.requireIr = true
      base.requireIrKnown = false
    } else if (parsed.requireIr !== undefined) {
      base.requireIr = Boolean(parsed.requireIr)
      base.requireIrKnown = true
    } else {
      base.requireIr = true
      base.requireIrKnown = true
    }
    base.requireIrEnableState = parsed.requireIrEnableState ? String(parsed.requireIrEnableState) : "idle"
    base.requireIrEnableToken = parsed.requireIrEnableToken ? String(parsed.requireIrEnableToken) : ""
    base.hasIrCamera = parsed.hasIrCamera !== undefined ? Boolean(parsed.hasIrCamera) : false
    base.lockExplorerInstalled = Boolean(parsed.lockExplorerInstalled)
    base.lockExplorerEnabled = Boolean(parsed.lockExplorerEnabled)
    base.lockFacePamExists = Boolean(parsed.lockFacePamExists)
    base.lockExplorerDismissed = Boolean(parsed.lockExplorerDismissed)
    return base
  } catch (e) {
    return null
  }
}

function evaluateEnableConfirmation(parsed, pending, baselineToken) {
  if (!pending || !parsed) {
    return { clearPending: false, announce: false }
  }
  if (parsed.requireIrEnableState === "failed") {
    return { clearPending: true, announce: false }
  }
  if (
    parsed.requireIrEnableState === "ok" &&
    parsed.requireIrEnableToken !== "" &&
    parsed.requireIrEnableToken !== baselineToken &&
    (!parsed.requireIrKnown || parsed.requireIr)
  ) {
    return { clearPending: true, announce: Boolean(parsed.daemonRunning) }
  }
  return { clearPending: false, announce: false }
}

function barIcon() {
  // Uses Material Design / Nerd Font face recognition / unlock glyph (󰱻 \uf0c7b) matching Lock Screen Explorer
  return "󰱻"
}

function tooltip(status) {
  if (!status || !status.installed) return "Facelock · Not installed (click to install)"
  if (!status.configured) return "Facelock · Setup needed"
  if (!status.enrolled) return "Facelock · No face enrolled"
  if (!status.daemonRunning) return "Facelock · Daemon inactive (" + status.modelCount + (status.modelCount === 1 ? " model)" : " models)")
  return "Facelock · Enrolled (" + status.modelCount + (status.modelCount === 1 ? " model)" : " models)")
}

