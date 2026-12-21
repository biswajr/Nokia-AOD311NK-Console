# Nokia AOD311NK Console

**Version:** v1.0.0 · [GitHub repository](https://github.com/biswajr/Nokia-AOD311NK-Console)

A lightweight, self-hosted management dashboard for the rooted Nokia FastMile AOD311NK outdoor 5G receiver. It runs on the device, works without cloud services, and keeps the stock Airtel web interface intact.

- Console: `https://192.168.0.1:8443/`
- Stock web UI: `https://192.168.0.1/`

## Features

| Screen | Information and controls |
| --- | --- |
| Overview | Carrier, data connection indicator, signal strength, cellular usage, CPU, RAM, temperature, uptime and IPA status |
| Cellular | 4G/5G radio measurements, serving band, PCI, ARFCN, cell ID, SIM information, APN editor, carrier presets and network mode |
| Network | LAN/WAN addresses, Ethernet speed and duplex, connected clients, DHCP information, routes and IPA controls |
| System | CPU frequency/load, memory, swap, storage, thermal summary, kernel, web build, operator ID, service/listener status, Bluetooth if supported, ping, reboot and dashboard password |
| Logs | Radio collector, IPA status, kernel and relevant system logs |

The console supports mobile/desktop layouts, 1/3/5-second polling, password authentication, Remember me and root-only password recovery.

## Compatibility and requirements

- **Hardware:** Nokia AOD311NK.
- **Tested firmware:** Airtel stock R3, Linux kernel `5.4.268`, ARMv7 (`armv7l`). The header intentionally does not assert a firmware revision. The kernel and available web build information are read from the device.
- **Root access is required before installation.** The installer does not root or SIM-unlock the device, enable remote shell access, or install firmware.
- Management address `192.168.0.1/24` on `bridge0`.
- OEM lighttpd with CGI/OpenSSL support, systemd, OpenSSL, jq, ubus and cfgcli. The installer verifies the required programs.
- Several MB of free persistent storage in `/systemrw`.
- An existing root SSH connection (or another authorized root shell). The instructions below use port **2222** as an example; substitute your actual root SSH port.
- IPA/FullSpeed offload is optional and must already be installed to use its controls.

**Important:** Other firmware revisions and kernel versions, including R4, have not been validated. The installer refuses an untested kernel or unexpected platform layout rather than guessing. It is not an installer for generic OpenWrt.

## 1. Download the installer

Download [the standalone installer](https://raw.githubusercontent.com/biswajr/Nokia-AOD311NK-Console/main/aod-console-v1.sh) to your Downloads folder, or save it from the repository's file view. Once a tagged release is published, the same file will also be available on the [Releases page](https://github.com/biswajr/Nokia-AOD311NK-Console/releases). This single file contains the complete dashboard; **no additional script is needed on the router**.

Read the installer before executing it as root. Compare its SHA-256 checksum with [SHA256SUMS](SHA256SUMS) from the same revision.

**Optional: download from the terminal** (requires internet on your computer/phone, not on the router):

Linux/macOS/Termux:

```bash
curl -fL --retry 2 -o aod-console-v1.sh https://raw.githubusercontent.com/biswajr/Nokia-AOD311NK-Console/main/aod-console-v1.sh
```

Windows PowerShell:

```powershell
Invoke-WebRequest -Uri "https://raw.githubusercontent.com/biswajr/Nokia-AOD311NK-Console/main/aod-console-v1.sh" -OutFile "aod-console-v1.sh"
```

If downloading into the current directory rather than Downloads, use `./aod-console-v1.sh` (PowerShell: `.\aod-console-v1.sh`) as the local path in the SCP command.

The computer/phone only transfers the file. The router does not need internet access during installation.

> If you downloaded the source code instead of the release asset, see [Install from source](#install-from-source) below.

## 2. Verify root access

Connect to the router's local management network. In a terminal on your computer or phone, use:

```sh
ssh -p 2222 root@192.168.0.1
```

Enter your existing router SSH password or authenticate with your configured SSH key. Verify the environment inside the router:

```sh
id
uname -a
ip -4 addr show dev bridge0
df -h /systemrw
```

Expected: `uid=0(root)`, `armv7l`, kernel `5.4.268`, address `192.168.0.1/24`. Exit back to your local terminal:

```sh
exit
```

## 3. Transfer and install

Choose the instructions for your computer or phone. Run both commands in its **local terminal**, not inside the router's SSH shell.

### Windows (PowerShell)

Use Windows OpenSSH Client. If SSH is missing, enable **OpenSSH Client** under Windows Optional Features.

```powershell
scp -O -P 2222 "$env:USERPROFILE\Downloads\aod-console-v1.sh" root@192.168.0.1:/tmp/
ssh -t -p 2222 root@192.168.0.1 "bash /tmp/aod-console-v1.sh"
```

### Linux (terminal)

Install your distribution's OpenSSH client if needed.

```bash
scp -O -P 2222 ~/Downloads/aod-console-v1.sh root@192.168.0.1:/tmp/
ssh -t -p 2222 root@192.168.0.1 'bash /tmp/aod-console-v1.sh'
```

### macOS (Terminal)

```bash
scp -O -P 2222 ~/Downloads/aod-console-v1.sh root@192.168.0.1:/tmp/
ssh -t -p 2222 root@192.168.0.1 'bash /tmp/aod-console-v1.sh'
```

### Android (Termux)

If necessary, install the SSH client and allow storage access:

```bash
pkg install openssh
termux-setup-storage
```

Transfer and install:

```bash
scp -O -P 2222 ~/storage/downloads/aod-console-v1.sh root@192.168.0.1:/tmp/
ssh -t -p 2222 root@192.168.0.1 'bash /tmp/aod-console-v1.sh'
```

**Notes:**
- Uppercase `-P` specifies the SCP port; lowercase `-p` specifies the SSH port.
- `-O` requests legacy SCP for devices without an SFTP server. If your SCP client does not recognize it, try the same command without `-O`.
- If you transferred the installer using another trusted method, run `bash /tmp/aod-console-v1.sh` inside an interactive root shell.
- If your download lives in a different folder, adjust the local filename.

### During installation

1. Select a dashboard password and confirm it. The username is `admin`; passwords may contain **4–16 printable ASCII characters**. A strong unique 12–16 character password is recommended. There is no public default password.
2. The installer checks the firmware environment, tests authentication and saving a new password in an isolated test account, and generates a device-local TLS certificate.
3. It starts the dashboard and checks HTTPS, anonymous access rejection, login/logout and both background collectors.
4. Wait for `Nokia AOD311NK Console v1 ready`. No reboot is required to open the console.

The installer is designed for a clean installation and refuses to overwrite an existing dashboard. If verification fails, it removes only the new dashboard installation. Stock UI, SSH, APN, operator ID and IPA settings are unchanged by installation.

## 4. Open the console

Visit `https://192.168.0.1:8443/` while connected to the local network.

The certificate is locally generated and self-signed. Verify its SHA-256 fingerprint against the installer output before trusting it. To display it again, run inside the router:

```sh
sh /systemrw/aod-panel/manage.sh fingerprint
```

Sign in with username `admin` and the password selected during installation.

Remember me keeps a browser session for up to 30 days, subject to router clock and session state. Only use it on a trusted device. Passwords are stored as salted PBKDF2-HMAC-SHA256 verifiers (600,000 iterations), not plaintext.

**Keep port 8443 private to the LAN. Do not forward it to the internet.**

## 5. Enable automatic startup

After confirming login and basic functionality, connect to the router via root SSH and run:

```sh
sh /systemrw/aod-panel/manage.sh enable
sh /systemrw/aod-panel/manage.sh status
```

The helper recognizes supported AIC startup layouts and adds a guarded startup entry without replacing other services. If it reports an unrecognized layout, do not overwrite the existing boot hook. Start the console manually instead.

Verify persistence after a normal reboot:

```sh
systemctl is-active aod-panel.service
netstat -lntp | grep ':8443'
sh /systemrw/aod-panel/manage.sh status
```

Expected: active service, listener on `192.168.0.1:8443`, and auto-start enabled. A successful post-reboot check confirms persistence on the particular device.

## 6. Manage the console

Run these commands inside the router's root shell:

| Task | Command |
| --- | --- |
| Start | `sh /systemrw/aod-panel/manage.sh start` |
| Stop | `sh /systemrw/aod-panel/manage.sh stop` |
| Auto-start on | `sh /systemrw/aod-panel/manage.sh enable` |
| Auto-start off | `sh /systemrw/aod-panel/manage.sh disable` |
| Service status | `sh /systemrw/aod-panel/manage.sh status` |
| Certificate fingerprint | `sh /systemrw/aod-panel/manage.sh fingerprint` |
| Reset forgotten dashboard password | `bash /systemrw/aod-panel/reset-password.sh` |

The System tab can change the dashboard password directly. Changing or resetting it revokes existing dashboard sessions; it does not change stock UI or SSH passwords.

### Feature limitations

- Radio fields depend on the firmware and modem's reported data. Unreported values stay unavailable; a configured access mode is not proof of the actual serving technology.
- Data usage is measured from modem counter deltas. Tracking begins after installation; resets or gaps may omit traffic. History is periodically saved and may not match the carrier's billing.
- APN presets are starting points. Use the APN required by your SIM and plan. APN or access-mode changes may temporarily interrupt internet connectivity.
- IPA status/control uses an existing `/systemrw/offload/offload.sh`. A running daemon alone does not prove that traffic is hardware-offloaded.
- Bluetooth controls appear only when a supported controller/radio is detected.
- LAN and DHCP information is read-only. Changing the management address outside the console can make the dashboard unreachable.
- SMS, voice calling, eSIM provisioning, SIM-slot switching and band/cell locking are not implemented.

### Troubleshooting

```sh
sh /systemrw/aod-panel/manage.sh status
systemctl status aod-panel.service --no-pager
netstat -lntp | grep ':8443'
tail -n 20 /run/aod-panel-auth/radio.log
```

Check that the router is reachable and the URL uses HTTPS and port 8443. If login is rate-limited, wait one minute; for a forgotten password, use the root-only reset command above. If the console does not start after reboot, use the status/start commands and inspect the existing AIC hook rather than replacing it.

### Remove the console

Disable auto-start and stop the dedicated service:

```sh
sh /systemrw/aod-panel/manage.sh disable
sh /systemrw/aod-panel/manage.sh stop
mv /systemrw/aod-panel "/systemrw/aod-panel.backup-$(date +%Y%m%d-%H%M%S)"
```

Keep the backup private because it contains local credentials and state. The shared startup hook is left guarded by the absent marker; do not delete it because it may also start unrelated services. Reboot before a clean reinstall to clear the volatile runtime directory. A clean reinstall creates a new password, certificate and usage history.

## Install from source

Extract the source archive or clone this repository:

```sh
git clone https://github.com/biswajr/Nokia-AOD311NK-Console.git
cd Nokia-AOD311NK-Console
```

From the repository directory on your computer, copy **both** the installer and payload folder:

```sh
ssh -p 2222 root@192.168.0.1 'mkdir -p /tmp/nokia-console'
scp -O -P 2222 -r install.sh payload root@192.168.0.1:/tmp/nokia-console/
ssh -t -p 2222 root@192.168.0.1 'bash /tmp/nokia-console/install.sh'
```

These commands work from bash, macOS Terminal, Termux or PowerShell in the extracted repository directory. The modular installer and standalone release perform the same installation.

## Repository structure

```text
aod-console-v1.sh           Generated standalone installer
SHA256SUMS                  Installer checksum
install.sh                  Modular fresh-install entry point
build-release.py            Generates the single-file release asset
payload/
  index.html                Responsive dashboard UI
  aod-panel-api.cgi         Authenticated HTTPS API
  odu-api.sh                Allowlisted device operations
  admin-kdf.sh               Password validation and derivation
  reset-password.sh         Root-only password recovery
  manage.sh                 Start/stop and optional boot integration
  start.sh                  Firewall, collectors and HTTPS server
  radio-probe.sh            Native modem-data reader
  radio-worker.sh           Periodic radio collector
  usage-worker.sh           Cellular data usage collector
  lighttpd.conf             Dedicated HTTPS configuration
  cert.cnf                  Local TLS certificate configuration
tests/                      Local simulated API and UI tests
README.md
```

The installation creates runtime secrets and local usage state on the router. Do **not** commit generated certificates/private keys, password verifiers, session files, usage history or logs.

### Build a release (maintainers)

From the repository directory, with Python 3.10+:

```sh
python3 build-release.py
```

On Windows with Python installed, use `py -3 build-release.py`.

The builder regenerates `aod-console-v1.sh` and `SHA256SUMS` in the repository root. The script is self-contained and committed for convenient downloads; do not edit it directly. Attach the installer and checksum to a GitHub release tagged `v1.0.0`.

Calculate the checksum of the release asset:

- Linux/Termux: `sha256sum aod-console-v1.sh`
- macOS: `shasum -a 256 aod-console-v1.sh`
- Windows: `Get-FileHash .\aod-console-v1.sh -Algorithm SHA256`

### Run local tests (maintainers)

Use Linux with Python 3, Node.js, OpenSSL, jq and standard shell utilities. Execute from the repository root, never on the ODU:

```sh
bash -n install.sh
python3 tests/test_auth.py
python3 tests/test_backend.py
python3 tests/test_usage.py
node tests/test_ui.js
node tests/test_auth_ui.js
python3 build-release.py
bash -n aod-console-v1.sh
```

Tests use simulated data and temporary local files. They cover authentication, password changes, radio parsing, cellular usage, APN/mode operations, read-only networking, Bluetooth handling and dashboard rendering. The final installer also performs an on-device authentication and HTTPS self-test. A fresh installation and reboot of this packaged release should be verified on actual hardware before claiming additional compatibility.

## Publishing a release

This repository is ready to publish from its extracted source archive.

1. Sign in to GitHub and create a repository named `Nokia-AOD311NK-Console` with the default branch `main`.
2. Upload the entire extracted archive contents at the root of the repository, preserving directories. Do not upload router backups or development scripts from outside the archive.
3. Choose your preferred license, if you want to license the project for redistribution or modification.
4. Open **Releases → Draft a new release**, create the tag `v1.0.0` targeting `main`, and name the release `Nokia AOD311NK Console v1.0.0`.
5. Attach `aod-console-v1.sh` and `SHA256SUMS`, then publish the release.
6. Verify the installer download and the footer's project hyperlink.

The footer, raw installer link and clone command target `biswajr/Nokia-AOD311NK-Console`. If publishing under a different owner, replace that repository slug in `payload/index.html` and this README, then rerun `python3 build-release.py`.

## Related projects

Optional IPA offload tools, maintained separately:

- [Nokia-Fastmile-IPA](https://github.com/dexapro-on-lexapro/Nokia-Fastmile-IPA)
- [Nokia-FastMile-AOD311NK-FullSpeed](https://github.com/dexdigi-tech/Nokia-FastMile-AOD311NK-FullSpeed)

This is an independent community project, not an official Nokia or Airtel product. Use only on devices you own or are permitted to administer.
