# Omarchy Facelock Bar Plugin

An [Omarchy](https://omarchy.org) status bar plugin to install, configure, and manage [Facelock](https://github.com/tyvsmith/facelock) biometric face authentication.

![Omarchy Facelock Preview](preview.png)

## Features

The bar icon opens a tabbed panel, fully keyboard navigable (Tab / Enter). All actions run in Omarchy's styled floating presentation terminal so you always see command output.

**Tab 1 - Face & Camera**

- **Installation Check**: Detects whether `facelock-bin` or `facelock` is installed. One-click install via your AUR helper (`yay`/`paru`).
- **Interactive Setup Wizard**: One-click launcher for `facelock setup`.
- **Biometric Face Enrollment & Testing**:
  - `facelock enroll`: Capture and train face models.
  - `facelock test`: Test real-time recognition.
  - Model management: List and clear enrolled faces.
- **Camera & Live Preview**:
  - `facelock preview`: Graphical face detection and recognition preview window.
  - `facelock devices`: List attached V4L2 cameras and IR capability.

**Tab 2 - Tools & System**

- **Security & Lock Screen**:
  - One-click toggle for `require_ir` in `/etc/facelock/config.toml` (automatically manages `abort_if_ssh = false` under `[security]` when disabled), with automatic IR camera detection.
  - Add or remove face unlock support for the Lock Screen Explorer plugin (`/etc/pam.d/omarchy-lock-face`).
  - Toggle Hyprlock lock screen face unlock integration (`facelock hyprlock enable` / `disable`) - the button only appears when Hyprlock is installed.
- **System & Diagnostics**:
  - Edit `/etc/facelock/config.toml` in your configured system editor (restarts the daemon when saved changes are detected).
  - Restart daemon (`facelock daemon restart`).
  - Detailed system status, TPM status, and performance benchmarks.
- **Uninstall**: Complete uninstall flow with PAM and face model cleanup, kept separate as a danger-zone action.

## Non-IR Cameras & Lock Screen Explorer (T2 MacBooks)

On computers without an infrared camera—such as Apple T2 MacBooks and laptops equipped with standard RGB webcams—setting `abort_if_ssh = false` under the `[security]` section in `/etc/facelock/config.toml` is required to get face unlock working reliably with the **Lock Screen Explorer** plugin.

Without `abort_if_ssh = false`, Facelock's caller session provenance checks can reject authentication attempts from the lock screen on these systems. This plugin manages this setting automatically:
- Disabling the IR camera requirement (`require_ir = false`) automatically adds or sets `abort_if_ssh = false` in `/etc/facelock/config.toml` and restarts `facelock-daemon.service`.
- Re-enabling the IR requirement automatically removes `abort_if_ssh` and its value, restoring Facelock's default secure posture.

## Installation

```bash
omarchy plugin add https://github.com/bramvanoploo/omarchy-facelock.git --enable
```

Or manually:

```bash
mkdir -p ~/.config/omarchy/plugins/bramvanoploo.omarchy-facelock
cp -r * ~/.config/omarchy/plugins/bramvanoploo.omarchy-facelock/
omarchy-shell shell rescanPlugins
omarchy plugin enable bramvanoploo.omarchy-facelock --section right
```

## Update or remove

```bash
omarchy plugin update bramvanoploo.omarchy-facelock --yes
omarchy plugin remove bramvanoploo.omarchy-facelock --yes
```

## The IR toggle and its root helper

The bar's IR camera setting writes to root-owned
`/etc/facelock/config.toml` through a helper installed at
`/usr/local/libexec/omarchy-facelock-set-ir`. The Setup Wizard installs it from
the published release fetched from this plugin's upstream over HTTPS - never from
the checkout, which is user-writable - and records the accepted digest in
`/etc/omarchy-facelock/root-helpers.sha256`. That record is what keeps the
root-owned helper bound to the release that was set up: if a later install
disagrees with it (a moved tag, a downgrade, a tampered checkout), it is refused
and the existing helper is left alone.

After a legitimate plugin update that changes the helper, accept the new release
deliberately:

```bash
sudo rm /etc/omarchy-facelock/root-helpers.sha256
```

Then open the Facelock panel in the bar and run **Setup** again (or run
`~/.config/omarchy/plugins/bramvanoploo.omarchy-facelock/scripts/facelock-helper do-setup`
in a terminal).

## Development

Run the test suites (helper backend + QML model):

```bash
bash tests/helper-test.sh      # sandboxed script tests, fake PATH/stubs
bash tests/require-ir-test.sh
bash tests/set-ir-helper-test.sh      # root-owned IR helper (TOML + restart)
bash tests/root-helper-install-test.sh # installs helper from the upstream release tag
QT_QPA_PLATFORM=offscreen qmltestrunner -input tests
```

Regenerate the banner image:

```bash
./preview/generate-preview.sh --capture   # re-shoot the live panel (Wayland session required)
./preview/generate-preview.sh             # re-render preview.png (version pill follows manifest.json)
```
