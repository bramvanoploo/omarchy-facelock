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

## The IR camera setting

`/etc/facelock/config.toml` is root-owned, so toggling **IR Camera** in the bar
opens a terminal you can see and authenticate in. The plugin itself never runs
as root: the new TOML is validated and staged by an ordinary user command, and
the only privileged steps are fixed system commands (`sudo install`,
`sudo systemctl restart facelock-daemon.service`) given fixed arguments — the
same shape as Setup, Enroll and Uninstall. The plugin installs no helper and
nothing else that root executes; Setup also cleans up the helper that early
1.2.2 review candidates left behind.

## Development

Run the test suites (helper backend + QML model):

```bash
bash tests/helper-test.sh      # sandboxed script tests, fake PATH/stubs
bash tests/require-ir-test.sh
bash tests/require-ir-edit-test.sh  # TOML editing + daemon restart verification
QT_QPA_PLATFORM=offscreen qmltestrunner -input tests
```

Regenerate the banner image:

```bash
./preview/generate-preview.sh --capture   # re-shoot the live panel (Wayland session required)
./preview/generate-preview.sh             # re-render preview.png (version pill follows manifest.json)
```
