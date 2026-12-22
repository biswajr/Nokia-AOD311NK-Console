# Nokia AOD311NK Console

A lightweight, self-hosted web dashboard for rooted Nokia FastMile AOD311NK 5G outdoor receivers. Monitor and manage the device locally without replacing the stock Airtel web UI or relying on cloud services.

**Console:** `https://192.168.0.1:8443/` · **Version:** v1.0.0 · **License:** [MIT](LICENSE)

## Features

- **Overview:** Connection status, signal strength, cellular data usage, CPU, RAM, temperature, uptime and IPA status.
- **Cellular:** 4G/5G radio metrics (RSRP, RSRQ, SNR, band, PCI, ARFCN and cell ID), SIM information, custom APN, carrier presets and network mode.
- **Network:** LAN/WAN addresses, Ethernet speed and duplex, connected clients, DHCP information and IPA controls.
- **System:** CPU frequency/load, memory, storage, firmware information, service status, supported Bluetooth controls, ping and reboot.
- **Logs:** Radio, IPA and relevant system logs.
- Mobile-friendly interface, configurable refresh intervals, password login and Remember me.

## Requirements

- Rooted Nokia AOD311NK with existing root SSH access.
- Tested on Airtel stock R3 firmware, Linux `5.4.268`, ARMv7. Other revisions (including R4) are unverified; the installer rejects unsupported kernels or layouts.
- Management IP `192.168.0.1/24` on `bridge0`, persistent space in `/systemrw`, and OEM lighttpd, systemd, OpenSSL, jq, ubus and cfgcli.
- Optional IPA offload must already be installed to use its controls.

This project does not root, unlock or flash the router. It is not a generic OpenWrt installer.

## Installation

### 1. Download

Download [aod-console-v1.sh](https://raw.githubusercontent.com/biswajr/Nokia-AOD311NK-Console/main/aod-console-v1.sh) to your Downloads folder. This standalone script contains the entire console; no other files or router internet connection are required.

Review the script and compare its SHA-256 checksum against [SHA256SUMS](SHA256SUMS) from the same revision before running it as root.

### 2. Transfer and install

Connect your computer or phone to the router's local network. Use the commands below in your local terminal. Replace port `2222` with your existing root SSH port, if different.

**Windows (PowerShell)**

```powershell
scp -O -P 2222 "$env:USERPROFILE\Downloads\aod-console-v1.sh" root@192.168.0.1:/tmp/
ssh -t -p 2222 root@192.168.0.1 "bash /tmp/aod-console-v1.sh"
```

**Linux / macOS**

```bash
scp -O -P 2222 ~/Downloads/aod-console-v1.sh root@192.168.0.1:/tmp/
ssh -t -p 2222 root@192.168.0.1 'bash /tmp/aod-console-v1.sh'
```

**Android (Termux)**

```bash
pkg install openssh
termux-setup-storage
scp -O -P 2222 ~/storage/downloads/aod-console-v1.sh root@192.168.0.1:/tmp/
ssh -t -p 2222 root@192.168.0.1 'bash /tmp/aod-console-v1.sh'
```

Use your existing SSH credentials. The `-O` option selects legacy SCP; if your client does not recognize it, try without it. Windows requires OpenSSH Client.

Choose and confirm a dashboard password (4–16 printable ASCII characters; a unique 12–16 character password is recommended). The installer validates the environment and tests authentication before completing.

The installer is for **fresh installations only** and will not overwrite an existing console. Installation leaves the stock UI, SSH settings, APN, operator ID and IPA configuration unchanged.

### 3. Open the dashboard

Visit **https://192.168.0.1:8443/** and sign in as `admin` with the password chosen during installation. There is no default password.

The console uses a self-signed TLS certificate. Verify the SHA-256 fingerprint displayed by the installer before trusting it. You can retrieve it again using the management command below. Keep port 8443 accessible only from your trusted local network; do not forward it to the internet.

### 4. Enable startup after reboot

After verifying the console works, run these commands in the router's root shell:

```sh
sh /systemrw/aod-panel/manage.sh enable
sh /systemrw/aod-panel/manage.sh status
```

The helper supports recognized AIC startup layouts. If it reports an unsupported layout, do not overwrite the existing boot hook. Start the console manually instead.

After reboot, verify persistence using `systemctl is-active aod-panel.service` and the status command above.

## Management

Run these commands in the router's root shell:

| Task | Command |
| --- | --- |
| Status | `sh /systemrw/aod-panel/manage.sh status` |
| Start | `sh /systemrw/aod-panel/manage.sh start` |
| Stop | `sh /systemrw/aod-panel/manage.sh stop` |
| Enable auto-start | `sh /systemrw/aod-panel/manage.sh enable` |
| Disable auto-start | `sh /systemrw/aod-panel/manage.sh disable` |
| TLS fingerprint | `sh /systemrw/aod-panel/manage.sh fingerprint` |
| Reset forgotten password | `bash /systemrw/aod-panel/reset-password.sh` |

You can change your dashboard password from the System tab. Changing or resetting it revokes existing dashboard sessions; stock UI and SSH passwords are unaffected.

### Troubleshooting

```sh
systemctl status aod-panel.service --no-pager
netstat -lntp | grep ':8443'
tail -n 20 /run/aod-panel-auth/radio.log
```

Check the router's reachability and use HTTPS on port 8443. If login is rate-limited, wait one minute. For a forgotten password, use the root-only reset command above.

### Uninstall

```sh
sh /systemrw/aod-panel/manage.sh disable
sh /systemrw/aod-panel/manage.sh stop
mv /systemrw/aod-panel "/systemrw/aod-panel.backup-$(date +%Y%m%d-%H%M%S)"
```

Keep the backup private; it contains local credentials and state. Do not delete the shared startup hook, which may start other services. Reboot before reinstalling.

## Limitations

- Radio metrics depend on firmware-reported values; unavailable fields are not fabricated.
- Cellular usage is estimated from modem counter deltas since installation and may differ from carrier billing.
- APN and network-mode changes may temporarily disconnect cellular service.
- IPA controls require an existing `/systemrw/offload/offload.sh` installation. Daemon status does not guarantee hardware-offloaded traffic.
- Bluetooth controls require a supported controller. LAN and DHCP information is read-only.
- SMS, calls, eSIM provisioning, SIM switching and band/cell locking are not implemented.

## Development

The modular source is in `payload/`. Rebuild the standalone installer and checksum with Python 3.10+:

```sh
python3 build-release.py
```

Alternatively, transfer `install.sh` and the complete `payload/` directory together to the router and execute `bash install.sh` from that directory. Local simulated tests are in `tests/`; hardware compatibility requires on-device testing.

## Related projects

Optional IPA offload, maintained independently:

- [Nokia-Fastmile-IPA](https://github.com/dexapro-on-lexapro/Nokia-Fastmile-IPA)
- [Nokia-FastMile-AOD311NK-FullSpeed](https://github.com/dexdigi-tech/Nokia-FastMile-AOD311NK-FullSpeed)

## License

[MIT License](LICENSE). This is an independent community project, not affiliated with Nokia or Airtel. Use only on devices you own or are authorized to administer.
