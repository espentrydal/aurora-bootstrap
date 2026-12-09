#!/bin/bash
# Persistent Aurora ALARM pacman.conf adjustments after `omarchy refresh pacman`:
# 1. Keep Plymouth's Arch spinner watermark excluded across plymouth upgrades.
# 2. Drop Arch Linux ARM's retired [aur] mirror so `omarchy update` stays clean.
set -euo pipefail

CONF="${OMARCHY_PACMAN_CONF:-/etc/pacman.conf}"
[[ -r "$CONF" ]] || exit 0

needs_noextract=0
if ! grep -Eq '^[[:space:]]*NoExtract[[:space:]]*=.*usr/share/plymouth/themes/spinner/watermark\.png' "$CONF"; then
  needs_noextract=1
fi

needs_aur_drop=0
if awk '
  /^\[aur\][[:space:]]*$/ { in_aur=1; next }
  /^\[/ { in_aur=0 }
  in_aur && /mirrorlist|archlinuxarm\.org/ { found=1 }
  END { exit !found }
' "$CONF"; then
  needs_aur_drop=1
fi

(( needs_noextract || needs_aur_drop )) || exit 0

runner=(sudo python3)
if [[ -w "$CONF" ]]; then
  runner=(python3)
fi

"${runner[@]}" - "$CONF" <<'PY'
from pathlib import Path
import re
import sys

conf = Path(sys.argv[1])
text = conf.read_text(encoding="utf-8")

wm_line = "NoExtract = usr/share/plymouth/themes/spinner/watermark.png"
if not re.search(r"^\s*NoExtract\s*=.*usr/share/plymouth/themes/spinner/watermark\.png", text, re.M):
    text = re.sub(r"(^\[options\]\s*\n)", r"\1" + wm_line + "\n", text, count=1, flags=re.M)

# Remove Arch Linux ARM's retired [aur] section (pointing at mirrorlist / archlinuxarm.org).
text = re.sub(
    r"\n?^\[aur\]\s*\n(?:(?!^\[)[^\n]*\n)*?(?=^\[|\Z)",
    lambda m: "" if re.search(r"mirrorlist|archlinuxarm\.org", m.group(0)) else m.group(0),
    text,
    flags=re.M,
)

conf.write_text(text.rstrip() + "\n", encoding="utf-8")
PY
