# DroidLink v3.1.0 — Biometric `sudo` / SSH Approval & CLI/Raycast Setup

Built with DroidLink by Vaibhav Tripathi.

## 1. Opt-In `sudo` & SSH Approval via Android Fingerprint (`[FEAT-8]`)

1. Open **DroidLink -> Security & Health** on your Mac and enable **sudo / SSH Touch/Phone Approval Bridge**.
2. DroidLink creates a strictly permissioned (`0600`, same-UID verified) local Unix-domain socket at:
   `~/Library/Application Support/DroidLink/auth.sock`
3. Every approval request uses a **30-second single-use 256-bit cryptographic nonce**, displays the exact Mac hostname, username, and command summary on your paired Android phone, requires **Android `BiometricPrompt`**, and verifies the returned hardware-backed **ECDSA P-256** signature against your pinned peer certificate.

### SSH (`SSH_ASKPASS`) Opt-In Setup
```bash
chmod +x /path/to/droidlink/macos/Scripts/droidlink-ssh-askpass
export SSH_ASKPASS="/path/to/droidlink/macos/Scripts/droidlink-ssh-askpass"
export SSH_ASKPASS_REQUIRE="prefer"
# Add your SSH key with confirmation enabled:
ssh-add -c ~/.ssh/id_ed25519
```
If your phone is disconnected or you cancel the prompt, OpenSSH automatically falls back to standard terminal authentication.

### `sudo` Wrapper Opt-In Setup (Zero `/etc/pam.d/sudo` Lockout Risk)
```bash
chmod +x /path/to/droidlink/macos/Scripts/pam_droidlink_helper.sh
alias dsudo='/path/to/droidlink/macos/Scripts/pam_droidlink_helper.sh'

# Example:
dsudo brew services restart dnsmasq
```
If DroidLink is closed, the phone is out of range, or you tap **Deny**, `pam_droidlink_helper.sh` immediately falls back to standard macOS `/usr/bin/sudo` (Touch ID or password).

## 2. Local CLI, Raycast & Apple Shortcuts (`[FEAT-9]`)

Build the local CLI executable from `macos/`:
```bash
cd macos && swift build --product droidlink-cli
```
Examples (all traffic stays strictly on local `0600` `ipc.sock` with per-session token — zero network ports):
```bash
droidlink-cli status
droidlink-cli contacts "Alex"
droidlink-cli clipboard --json
droidlink-cli call "+15551234567"
droidlink-cli sms "+15551234567" "On my way"
droidlink-cli send ~/Downloads/report.pdf
droidlink-cli mirror --app com.whatsapp
droidlink-cli action ring_phone
```
Import `scripts/raycast/` in **Raycast -> Extensions -> Script Commands -> Add Directories** to trigger all actions from Raycast.
