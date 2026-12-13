# SteamOS HDMI Audio Repair

This project works around an HDMI audio detection problem seen on some
SteamOS devices using Intel audio. On the affected device, the AVS driver
failed to initialize the HDMI audio card, leaving PipeWire with only the
`auto_null` output. Forcing the legacy Intel HDA driver exposed the HDMI
outputs and restored sound over HDMI.

> **Hardware-specific workaround:** This was diagnosed on one Intel-based
> SteamOS device. It may not apply to other devices. The legacy HDA driver can
> disable the 3.5 mm headset jack. Use this only if that trade-off is
> acceptable.

## What the installer does

`fix-steamos-hdmi-audio.sh` connects to the SteamOS device over SSH and installs:

- `hdmi-audio-fix.conf` as `/etc/modprobe.d/hdmi-audio-fix.conf`, forcing
  `snd-intel-dspcfg` to use the legacy HDA driver.
- `steamos-hdmi-audio-boot-check` as
  `/etc/steamos-hdmi-audio/boot-check`.
- `steamos-hdmi-audio-fix.service` as a systemd service enabled at boot.

The boot check restores the modprobe configuration if it has disappeared.
If the audio controller is still using `snd_soc_avs`, it requests one reboot
to apply the setting. It records the kernel version before doing so and will
not repeatedly reboot on the same kernel if the driver switch fails. If the
legacy driver is active, it clears that guard.

Before installing, the installer checks whether `/etc` is read-only. If it
is, it tells you and, after you confirm, uses SteamOS's `steamos-readonly`
utility to temporarily allow writes. It restores the original read-only mode
after installation, including if installation fails. The boot check uses the
same temporary mode change when it needs to repair files after an update, and
restores read-only mode before exiting or rebooting.

The installer itself reboots the device once after installation. After the
device returns, it checks the driver and lists ALSA and PipeWire audio outputs.

## Requirements

- Bash, `ssh`, and `scp` on the computer running the installer (`git` is
  needed to clone this repository).
- SSH key access to the SteamOS device. The device must accept the selected
  key without an interactive SSH password prompt. Connect to it once with SSH
  beforehand to verify and accept its host key.
- A SteamOS user with sudo access. The installer prompts for the sudo password
  when it installs the files.
- SteamOS's `steamos-readonly` utility, used only if `/etc` is read-only.
  The installer never leaves read-only mode disabled intentionally.

For SSH key authentication, set up a key on the computer and add its public
key to the device's `~/.ssh/authorized_keys`. Do not put SSH or sudo passwords
in this repository or in the script.

## Install

Clone this repository on the computer that can SSH to the device:

```bash
git clone https://github.com/matthewtherat/steambox-teemo-audio.git
cd steambox-teemo-audio
```

Run the installer:

```bash
./fix-steamos-hdmi-audio.sh
```

It prompts for the device IP and connects as `deck`. You can instead provide a
different SSH user and host:

```bash
./fix-steamos-hdmi-audio.sh deck@192.168.1.50
```

To select a particular private key:

```bash
./fix-steamos-hdmi-audio.sh -i ~/.ssh/id_ed25519
```

You can also set `STEAMOS_SSH_KEY` to choose the key. If neither is specified,
the installer uses `~/.ssh/steamdeck_diag` when that file exists, otherwise
the default SSH key selection applies.

The installer describes the changes and asks for confirmation before writing
to the device or rebooting. Review the scripts before running them, especially
when using a public copy of the project.

## Verify after installation

After the device restarts, the installer checks that the controller uses
`snd_hda_intel` and lists available audio devices and sinks. You can also
check the boot-time service over SSH:

```bash
systemctl status steamos-hdmi-audio-fix.service
journalctl -u steamos-hdmi-audio-fix.service -b
```

Select the HDMI/TV output in SteamOS audio settings if it is not already
selected.

## Uninstall

Run these commands on the SteamOS device to remove the workaround:

```bash
sudo steamos-readonly disable
sudo systemctl disable --now steamos-hdmi-audio-fix.service
sudo rm -f /etc/systemd/system/steamos-hdmi-audio-fix.service
sudo rm -f /etc/steamos-hdmi-audio/boot-check
sudo rmdir /etc/steamos-hdmi-audio 2>/dev/null || true
sudo rm -f /etc/modprobe.d/hdmi-audio-fix.conf
sudo rm -rf /var/lib/steamos-hdmi-audio-fix
sudo systemctl daemon-reload
sudo steamos-readonly enable
sudo reboot
```

After uninstalling, the system returns to the audio driver selected by the
installed SteamOS kernel and configuration. If an update removes the service
or boot-check helper, rerun the installer to reinstall the workaround.
