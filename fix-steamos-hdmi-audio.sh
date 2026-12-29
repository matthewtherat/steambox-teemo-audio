#!/usr/bin/env bash
set -Eeuo pipefail

TARGET=""
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
SSH_KEY="${STEAMOS_SSH_KEY:-}"
if [[ -z "$SSH_KEY" && -r "$HOME/.ssh/steamdeck_diag" ]]; then
    SSH_KEY="$HOME/.ssh/steamdeck_diag"
fi

usage() {
    cat <<'EOF'
Usage: fix-steamos-hdmi-audio.sh [-i SSH_KEY] [user@host]

Installs a boot-time repair on a SteamOS device. The repair restores the
legacy Intel HDA driver setting after updates and reboots at most once per
kernel if AVS is still active. The installer reboots once to apply the setting.

Options:
  -i SSH_KEY   SSH private key to use (also supports STEAMOS_SSH_KEY)
  -h           Show this help

If user@host is omitted, the script prompts for the SteamOS device IP and
uses the default username "deck".
EOF
}

prompt_yn() {
    local prompt="$1"
    local reply=""

    if [[ -t 0 ]]; then
        read -r -p "$prompt " reply
    elif [[ -r /dev/tty ]]; then
        read -r -p "$prompt " reply < /dev/tty
    else
        return 1
    fi

    [[ "$reply" =~ ^[Yy]([Ee][Ss])?$ ]]
}

maybe_install_decky_and_mqtt() {
    if [[ "${SKIP_DECKY:-0}" == "1" ]]; then
        printf 'SKIP_DECKY=1 set; skipping Decky Loader and MQTT plugin.\n'
        return 0
    fi

    local decky_ready=0

    if prompt_yn 'Install Decky Loader on the SteamOS device? [y/N]'; then
        printf 'Installing Decky Loader (may prompt for sudo password)...\n'
        if ssh -t "${SSH_OPTS[@]}" "$TARGET" \
            'curl -fsSL https://github.com/SteamDeckHomebrew/decky-installer/releases/latest/download/install.sh | bash'; then
            decky_ready=1
        else
            printf 'Warning: Decky Loader installer exited with a non-zero status.\n' >&2
        fi
    else
        printf 'Skipping Decky Loader install.\n'
    fi

    if [[ "${SKIP_DECKY_MQTT:-0}" == "1" ]]; then
        printf 'SKIP_DECKY_MQTT=1 set; skipping decky-ha-mqtt-plugin.\n'
        return 0
    fi

    if ((decky_ready != 1)) && [[ "${FORCE_DECKY_MQTT:-0}" != "1" ]]; then
        printf 'Decky Loader was skipped or failed; skipping decky-ha-mqtt-plugin (set FORCE_DECKY_MQTT=1 to override).\n'
        return 0
    fi

    if prompt_yn 'Install decky-ha-mqtt-plugin on the SteamOS device? [y/N]'; then
        printf 'Installing decky-ha-mqtt-plugin (may prompt for sudo password)...\n'
        if ! ssh -t "${SSH_OPTS[@]}" "$TARGET" \
            'curl -fsSL https://raw.githubusercontent.com/jjuuzzii/decky-ha-mqtt-plugin/main/scripts/install.sh | sudo bash'; then
            printf 'Warning: decky-ha-mqtt-plugin installer exited with a non-zero status.\n' >&2
        fi
    else
        printf 'Skipping decky-ha-mqtt-plugin install.\n'
    fi
}

while getopts ":i:h" opt; do
    case "$opt" in
        i) SSH_KEY="$OPTARG" ;;
        h) usage; exit 0 ;;
        :)
            printf 'Error: -%s requires a value.\n' "$OPTARG" >&2
            usage >&2
            exit 2
            ;;
        \?)
            printf 'Error: unknown option -%s\n' "$OPTARG" >&2
            usage >&2
            exit 2
            ;;
    esac
done
shift $((OPTIND - 1))

if [[ ! -t 0 || ! -t 1 ]]; then
    printf 'Error: run this script in an interactive terminal.\n' >&2
    exit 1
fi

if (($# > 1)); then
    usage >&2
    exit 2
elif (($# == 1)); then
    TARGET="$1"
else
    read -r -p 'SteamOS device IP address: ' device_ip
    if [[ -z "$device_ip" ]]; then
        printf 'Error: device IP address cannot be empty.\n' >&2
        exit 2
    fi
    TARGET="deck@$device_ip"
fi

if [[ -n "$SSH_KEY" ]]; then
    if [[ ! -r "$SSH_KEY" ]]; then
        printf 'Error: SSH key is not readable: %s\n' "$SSH_KEY" >&2
        exit 1
    fi
    SSH_KEY="$(cd "$(dirname "$SSH_KEY")" && pwd)/$(basename "$SSH_KEY")"
fi

SSH_OPTS=(-o BatchMode=yes -o ConnectTimeout=8 -o ServerAliveInterval=5)
if [[ -n "$SSH_KEY" ]]; then
    SSH_OPTS+=(-i "$SSH_KEY" -o IdentitiesOnly=yes)
fi

if ! command -v ssh >/dev/null 2>&1; then
    printf 'Error: ssh is required but was not found.\n' >&2
    exit 1
fi

printf 'Checking SSH access to %s...\n' "$TARGET"
if ! ssh "${SSH_OPTS[@]}" "$TARGET" \
    'grep -q "^ID=steamos$" /etc/os-release'; then
    printf 'Error: could not connect, or the target is not SteamOS.\n' >&2
    exit 1
fi

FILESYSTEM_STATE="$(ssh "${SSH_OPTS[@]}" "$TARGET" '
    options="$(findmnt --noheadings --output OPTIONS --target /etc)" || exit 1
    case ",$options," in
        *,ro,*) printf "read-only\n" ;;
        *) printf "writable\n" ;;
    esac
')" || {
    printf 'Error: could not determine whether /etc is writable on the device.\n' >&2
    exit 1
}
case "$FILESYSTEM_STATE" in
    read-only)
        printf '/etc is currently read-only. After confirmation, the installer will\n'
        printf 'temporarily enable writes, install the repair, then restore read-only mode.\n'
        ;;
    writable)
        printf '/etc is currently writable.\n'
        ;;
    *)
        printf 'Error: unexpected filesystem status from the device: %s\n' "$FILESYSTEM_STATE" >&2
        exit 1
        ;;
esac

printf '\nThis will install an automatic boot-time repair, force the legacy\n'
printf 'Intel HDA driver, and reboot %s once to apply the setting.\n' "$TARGET"
printf 'If /etc is read-only, the installer will restore that mode after installation.\n'
printf 'The 3.5mm headset jack may be disabled while this setting is active.\n'
read -r -p 'Continue? [y/N] ' answer
if [[ ! "$answer" =~ ^[Yy]$ ]]; then
    printf 'Cancelled; no changes made.\n'
    exit 0
fi

for file in hdmi-audio-fix.conf steamos-hdmi-audio-boot-check steamos-hdmi-audio-fix.service steamos-hdmi-audio-install; do
    if [[ ! -r "$SCRIPT_DIR/$file" ]]; then
        printf 'Error: required companion file is missing: %s\n' "$SCRIPT_DIR/$file" >&2
        exit 1
    fi
done

printf '\nPreparing to install the repair files on %s...\n' "$TARGET"
REMOTE_TMP="$(ssh "${SSH_OPTS[@]}" "$TARGET" 'mktemp -d /tmp/steamos-hdmi-audio.XXXXXX')" || {
    printf 'Error: could not create a temporary staging directory on the device.\n' >&2
    exit 1
}
if [[ ! "$REMOTE_TMP" =~ ^/tmp/steamos-hdmi-audio\.[[:alnum:]]+$ ]]; then
    printf 'Error: received an unexpected staging path from the device.\n' >&2
    exit 1
fi

if ! scp "${SSH_OPTS[@]}" \
    "$SCRIPT_DIR/hdmi-audio-fix.conf" \
    "$SCRIPT_DIR/steamos-hdmi-audio-boot-check" \
    "$SCRIPT_DIR/steamos-hdmi-audio-fix.service" \
    "$SCRIPT_DIR/steamos-hdmi-audio-install" \
    "$TARGET:$REMOTE_TMP/"; then
    ssh "${SSH_OPTS[@]}" "$TARGET" "rm -rf -- '$REMOTE_TMP'" >/dev/null 2>&1 || true
    printf 'Error: could not copy the repair files to the device.\n' >&2
    exit 1
fi

printf '\nSSH may prompt for your sudo password on the SteamOS device.\n'
set +e
ssh -t "${SSH_OPTS[@]}" "$TARGET" \
    "sudo -v && sudo bash '$REMOTE_TMP/steamos-hdmi-audio-install' '$REMOTE_TMP'"
ssh_status=$?
set -e
if ((ssh_status != 0)); then
    printf 'SSH disconnected during reboot (or the remote command failed); checking device state...\n'
fi

printf '\nWaiting for the reboot to start...\n'
went_down=0
for ((attempt = 1; attempt <= 30; attempt++)); do
    if ! ssh -n "${SSH_OPTS[@]}" -o ConnectTimeout=2 \
        "$TARGET" true >/dev/null 2>&1; then
        went_down=1
        break
    fi
    sleep 2
done

if ((went_down == 0)); then
    ssh "${SSH_OPTS[@]}" "$TARGET" "rm -rf -- '$REMOTE_TMP'" >/dev/null 2>&1 || true
    printf 'Error: the device did not go offline; the reboot may not have started.\n' >&2
    exit 1
fi

printf 'Device is rebooting; waiting for it to return (up to 5 minutes)...\n'
ready=0
for ((attempt = 1; attempt <= 60; attempt++)); do
    if ssh -n -o BatchMode=yes -o ConnectTimeout=3 "${SSH_OPTS[@]}" \
        "$TARGET" true >/dev/null 2>&1; then
        ready=1
        break
    fi
    sleep 5
done

if ((ready == 0)); then
    printf 'Error: device did not become reachable within 5 minutes.\n' >&2
    exit 1
fi

printf 'Device is back. Checking driver and HDMI audio...\n'
ssh "${SSH_OPTS[@]}" "$TARGET" '
    if ! lspci -nnk -s 00:1f.3 | grep -q "Kernel driver in use: snd_hda_intel"; then
        echo "Error: snd_hda_intel is not bound to the audio controller." >&2
        exit 1
    fi
    echo "Audio driver: snd_hda_intel"
    echo
    echo "ALSA playback devices:"
    aplay -l
    echo
    echo "PipeWire/PulseAudio sinks:"
    if ! pactl list short sinks; then
        echo "Warning: could not query PipeWire sinks in this SSH session."
    fi
'

maybe_install_decky_and_mqtt

printf '\nDone. Select the HDMI/TV output in the SteamOS audio settings if needed.\n'