#!/usr/bin/env bash
set -euo pipefail

# Read-only hardware and Omarchy parity verification for Apple Silicon Aurora Macs.

PASS=0
WARN=0
FAIL=0

ok()   { printf '[PASS] %s\n' "$*"; PASS=$((PASS + 1)); }
warn() { printf '[WARN] %s\n' "$*"; WARN=$((WARN + 1)); }
fail() { printf '[FAIL] %s\n' "$*"; FAIL=$((FAIL + 1)); }

echo "=== Aurora / Omarchy Parity Check ==="
printf 'Host: %s | Kernel: %s\n' "$(uname -n)" "$(uname -r)"

# 1. Systemd failed units
failed_units="$(systemctl --failed --no-legend --no-pager | awk '{print $1}')"
if [[ -z "$failed_units" ]]; then
  ok "systemd: 0 failed units"
else
  fail "systemd failed units: $(echo "$failed_units" | tr '\n' ' ')"
fi

# 2. Kernel taint & boot errors
taint="$(cat /proc/sys/kernel/tainted 2>/dev/null || echo unknown)"
if [[ "$taint" == "0" || "$taint" == "8196" ]]; then
  ok "kernel taint: $taint"
else
  warn "kernel taint: $taint (expected 0 or 8196)"
fi

err_count="$(journalctl -b 0 -k -p err..emerg --no-pager --output=short 2>/dev/null | grep -vc '^-- No entries --$' || true)"
if (( err_count == 0 )); then
  ok "kernel log: 0 err..emerg entries this boot"
else
  warn "kernel log: $err_count err..emerg entries this boot (inspect journalctl -b 0 -k -p err..emerg)"
fi

# 3. Core Aurora services
for svc in aurora-stage2-commit.service aurora-sep-ready.service speakerguardd-v2.service bluetooth.service; do
  if systemctl is-active --quiet "$svc"; then
    ok "service active: $svc"
  else
    fail "service not active: $svc"
  fi
done

# 4. DRM connectors & GPU
connectors="$(ls -1 /sys/class/drm/ 2>/dev/null | grep -E '^card[0-9]+-' | tr '\n' ' ')"
if [[ -n "$connectors" ]]; then
  ok "DRM connectors: $connectors"
else
  fail "no DRM display connectors found"
fi

if command -v eglinfo >/dev/null 2>&1; then
  renderer="$({ eglinfo -B 2>/dev/null || true; } | awk -F': ' '/OpenGL core profile renderer:/ && !found {print $2; found=1}')"
  if [[ -n "$renderer" ]]; then
    ok "OpenGL renderer: $renderer"
  else
    warn "OpenGL renderer could not be queried (no display/render access?)"
  fi
fi

if command -v vulkaninfo >/dev/null 2>&1; then
  vk_dev="$({ vulkaninfo --summary 2>/dev/null || true; } | awk -F'= ' '/deviceName/ && !found {print $2; found=1}')"
  if [[ -n "$vk_dev" ]]; then
    ok "Vulkan device: $vk_dev"
  else
    warn "Vulkan device not detected"
  fi
fi

# 5. Network, Bluetooth, Sleep, Sensors
if ip -br link | grep -Eq '^wl[^ ]+[[:space:]]+UP'; then
  ok "Wi-Fi interface UP"
else
  warn "no Wi-Fi interface UP"
fi

if bluetoothctl show 2>/dev/null | grep -q 'Powered: yes'; then
  ok "Bluetooth powered"
else
  warn "Bluetooth not powered"
fi

mem_sleep="$(cat /sys/power/mem_sleep 2>/dev/null || echo unknown)"
ok "sleep modes: $mem_sleep"

iio_count="$(ls -d /sys/bus/iio/devices/iio:device* 2>/dev/null | wc -l)"
if (( iio_count > 0 )); then
  ok "AOP IIO sensors present: $iio_count"
else
  warn "no IIO sensors found"
fi

# 6. Omarchy desktop & Touch ID PAM timeout
if [[ -d /usr/share/omarchy ]]; then
  ok "Omarchy installed (/usr/share/omarchy)"
else
  warn "Omarchy not installed yet (/usr/share/omarchy missing)"
fi

if grep -Eq 'pam_fprintd\.so.*timeout=20' /etc/pam.d/sudo 2>/dev/null; then
  ok "Touch ID sudo timeout=20 configured"
else
  warn "Touch ID sudo timeout=20 not set in /etc/pam.d/sudo"
fi

if [[ ! -e /usr/share/plymouth/themes/spinner/watermark.png ]]; then
  ok "Plymouth Arch watermark absent"
else
  warn "Plymouth Arch watermark still present"
fi

echo
printf 'Summary: %d PASS, %d WARN, %d FAIL\n' "$PASS" "$WARN" "$FAIL"
cat <<'EOF'

Manual physical checks (run when peripherals / local seat are ready):
  1. Local seat audio & mic: log in on seat0, check `wpctl status`, speakers, and internal mic.
  2. Webcam: open camera app and verify privacy indicator LED.
  3. HDMI / USB-C DP: plug in monitor and verify mode + clean unplug (`0` DART faults).
  4. Sleep: `sudo rtcwake -d rtc1 -m freeze -s 10` (s2idle) and `sudo rtcwake -d rtc1 -m mem -s 15` (deep).
  5. Peripherals: SD card read/write (`mmc0`) and USB4/Thunderbolt device.
EOF

(( FAIL == 0 ))
