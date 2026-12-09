#!/usr/bin/env bash
set -euo pipefail

# Bootstrap Omarchy Aurora on an Arch Linux ARM (Aurora ALARM) Apple Silicon Mac.
# Public script: keep free of secrets, host IPs, keys, and personal credentials.

readonly OMARCHY_KEY_URL="https://raw.githubusercontent.com/aurora-silicon/omarchy-aurora/main/keys/omarchy.asc"
readonly OMARCHY_KEY_FPR="40DFB630FF42BCFFB047046CF0134EE680CAC571"
readonly OMARCHY_AURORA_SERVER="https://aurorasilicon.org/omarchy-aurora/testing/aarch64"
readonly OMARCHY_EDGE_SERVER="https://pkgs.omarchy.org/edge/aarch64"
readonly PLYMOUTH_WATERMARK="/usr/share/plymouth/themes/spinner/watermark.png"
readonly SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

ONLY_OMARCHY=0
KEEP_BOOTLOADER=0
TAKEOVER_BOOTLOADER=0
DRY_RUN=0
TOUCHID_TIMEOUT=10
DOTFILES_REPO=""
ENABLE_SNAPPER_SYNC=1

usage() {
  cat <<'EOF'
Usage: bootstrap.sh [OPTIONS]

Bootstrap Omarchy Aurora on an Aurora ALARM Apple Silicon installation.

Options:
  --only-omarchy             Install and configure only the Omarchy Aurora desktop
                             layer, Plymouth watermark fix, and Touch ID PAM timeout.
                             Skips bootloader takeover (unless --takeover-bootloader
                             is also passed), dotfiles, Tailscale, and CLI extras.
  --keep-bootloader          Keep the existing bootloader (e.g. stock Aurora GRUB);
                             skip Limine takeover and limine-snapper-sync.
  --takeover-bootloader      Switch bootloader to Limine UKIs via
                             /usr/lib/omarchy-aurora/boot takeover and enable
                             limine-snapper-sync.service (default for full install).
  --no-snapper-sync          Do not enable limine-snapper-sync.service during takeover.
  --touchid-timeout SECONDS  Set pam_fprintd.so timeout in /etc/pam.d/sudo and
                             /etc/pam.d/polkit-1 (default: 10; 0 skips PAM edits).
  --dotfiles-repo OWNER/REPO Private or public chezmoi dotfiles repository to apply
                             in full mode (e.g. espentrydal/dotfiles).
  --dry-run                  Print planned actions without modifying the system.
  -h, --help                 Show this help text.

Examples:
  # Test only the Omarchy desktop layer on an existing Aurora ALARM install (keep GRUB):
  ./bootstrap.sh --only-omarchy --keep-bootloader

  # Full fresh install on Aurora ALARM with Limine + Snapper takeover and dotfiles:
  ./bootstrap.sh --dotfiles-repo espentrydal/dotfiles
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --only-omarchy)
      ONLY_OMARCHY=1
      shift
      ;;
    --keep-bootloader)
      KEEP_BOOTLOADER=1
      shift
      ;;
    --takeover-bootloader)
      TAKEOVER_BOOTLOADER=1
      shift
      ;;
    --no-snapper-sync)
      ENABLE_SNAPPER_SYNC=0
      shift
      ;;
    --touchid-timeout)
      TOUCHID_TIMEOUT="${2:?--touchid-timeout requires a value}"
      shift 2
      ;;
    --dotfiles-repo)
      DOTFILES_REPO="${2:?--dotfiles-repo requires OWNER/REPO}"
      shift 2
      ;;
    --dry-run)
      DRY_RUN=1
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

if (( KEEP_BOOTLOADER && TAKEOVER_BOOTLOADER )); then
  echo "ERROR: --keep-bootloader and --takeover-bootloader are mutually exclusive." >&2
  exit 2
fi

if ! [[ "$TOUCHID_TIMEOUT" =~ ^[0-9]+$ ]]; then
  echo "ERROR: --touchid-timeout must be a non-negative integer." >&2
  exit 2
fi

if (( TOUCHID_TIMEOUT > 0 && TOUCHID_TIMEOUT < 10 )); then
  echo "ERROR: pam_fprintd enforces a minimum timeout of 10 seconds (or 0 to skip)." >&2
  exit 2
fi

# Default bootloader policy: full install takes over Limine unless --keep-bootloader;
# --only-omarchy keeps stock bootloader unless --takeover-bootloader is explicitly set.
DO_BOOTLOADER_TAKEOVER=0
if (( TAKEOVER_BOOTLOADER )); then
  DO_BOOTLOADER_TAKEOVER=1
elif (( ! ONLY_OMARCHY && ! KEEP_BOOTLOADER )); then
  DO_BOOTLOADER_TAKEOVER=1
fi

log() {
  printf '\n==> %s\n' "$*"
}

run() {
  if (( DRY_RUN )); then
    printf '[dry-run]'
    printf ' %q' "$@"
    printf '\n'
  else
    "$@"
  fi
}

require_aurora_alarm() {
  if [[ "$(uname -m)" != "aarch64" ]]; then
    echo "ERROR: expected aarch64, got $(uname -m)." >&2
    exit 1
  fi
  if ! grep -q '^\[aurora\]' /etc/pacman.conf; then
    echo "ERROR: [aurora] repository not found in /etc/pacman.conf (expected Aurora ALARM)." >&2
    exit 1
  fi
  if [[ "$EUID" -eq 0 ]]; then
    echo "ERROR: run as your normal user (sudo will be invoked as needed), not root." >&2
    exit 1
  fi
}

trust_omarchy_key() {
  log "Trusting Omarchy signing key (${OMARCHY_KEY_FPR})"
  if pacman-key --list-keys "$OMARCHY_KEY_FPR" >/dev/null 2>&1; then
    echo "Omarchy key already present in pacman keyring."
    return 0
  fi
  if (( DRY_RUN )); then
    echo "[dry-run] curl -fsSL $OMARCHY_KEY_URL -> verify fingerprint $OMARCHY_KEY_FPR -> sudo pacman-key --add && sudo pacman-key --lsign-key $OMARCHY_KEY_FPR"
    return 0
  fi
  local tmpkey got_fpr
  tmpkey="$(mktemp)"
  trap 'rm -f "${tmpkey:-}"' RETURN
  curl -fsSL "$OMARCHY_KEY_URL" -o "$tmpkey"
  got_fpr="$(gpg --show-keys --with-colons "$tmpkey" | awk -F: '/^fpr:/ { print $10; exit }')"
  if [[ "$got_fpr" != "$OMARCHY_KEY_FPR" ]]; then
    echo "ERROR: Omarchy key fingerprint mismatch: got '$got_fpr', expected '$OMARCHY_KEY_FPR'." >&2
    exit 1
  fi
  sudo pacman-key --add "$tmpkey"
  sudo pacman-key --lsign-key "$OMARCHY_KEY_FPR"
}

configure_pacman_repos() {
  log "Configuring [omarchy-aurora] and [omarchy] repositories in /etc/pacman.conf"
  if grep -q '^\[omarchy-aurora\]' /etc/pacman.conf && grep -q '^\[omarchy\]' /etc/pacman.conf; then
    echo "Repositories already configured in /etc/pacman.conf."
    return 0
  fi
  if (( DRY_RUN )); then
    echo "[dry-run] insert [omarchy-aurora] ($OMARCHY_AURORA_SERVER) and [omarchy] ($OMARCHY_EDGE_SERVER) before [asahi-alarm] in /etc/pacman.conf"
    return 0
  fi
  sudo python3 - "$OMARCHY_AURORA_SERVER" "$OMARCHY_EDGE_SERVER" <<'PY'
from pathlib import Path
import sys

omarchy_aurora_url, omarchy_edge_url = sys.argv[1], sys.argv[2]
conf = Path("/etc/pacman.conf")
text = conf.read_text(encoding="utf-8")

blocks = []
if "[omarchy-aurora]" not in text:
    blocks.append(
        "[omarchy-aurora]\n"
        "SigLevel = Required DatabaseRequired\n"
        f"Server = {omarchy_aurora_url}\n"
    )
if "[omarchy]" not in text:
    blocks.append(
        "[omarchy]\n"
        "SigLevel = Required DatabaseOptional\n"
        f"Server = {omarchy_edge_url}\n"
    )
if not blocks:
    sys.exit(0)

insertion = "\n".join(blocks) + "\n"
anchor = "[asahi-alarm]"
if anchor in text:
    idx = text.index(anchor)
    text = text[:idx] + insertion + text[idx:]
else:
    text = text.rstrip() + "\n\n" + insertion
conf.write_text(text, encoding="utf-8")
PY
}

configure_plymouth_and_pacman_hook() {
  log "Installing persistent pre-refresh-pacman hook (Plymouth NoExtract + retired [aur] cleanup)"
  local hook_src="${SCRIPT_DIR}/aurora-pacman-conf.sh"
  local hook_dst="${HOME}/.config/omarchy/hooks/pre-refresh-pacman.d/aurora-pacman-conf.sh"
  if [[ ! -f "$hook_src" ]]; then
    echo "ERROR: missing helper script $hook_src" >&2
    exit 1
  fi
  run install -Dm755 "$hook_src" "$hook_dst"
  run "$hook_dst"
  if [[ -e "$PLYMOUTH_WATERMARK" ]]; then
    run sudo rm -f "$PLYMOUTH_WATERMARK"
    run sudo mkinitcpio -P
  else
    echo "Plymouth watermark already absent."
  fi
}

install_omarchy_aurora() {
  log "Installing core Omarchy Aurora packages"
  run sudo pacman -Syu --needed omarchy-aurora/omarchy-settings
  # Pin aurora/iwd-aurora (so omarchy-mac does not pull stock extra/iwd) and
  # maplemono-nf-cn-basic (avoids conflicting maplemono-nf-cn font providers).
  run sudo pacman -S --needed \
    aurora/iwd-aurora \
    omarchy-aurora/omarchy \
    omarchy-aurora/omarchy-mac \
    omarchy-aurora/omarchy-aurora \
    omarchy/maplemono-nf-cn-basic

  log "Resolving and installing Omarchy aarch64-apple desktop packages (preserving Aurora hardware stack)"
  local selector="${SCRIPT_DIR}/select-omarchy-packages.py"
  if [[ ! -f "$selector" ]]; then
    echo "ERROR: missing helper script $selector" >&2
    exit 1
  fi

  if (( DRY_RUN )); then
    echo "[dry-run] OMARCHY_PATH=/usr/share/omarchy omarchy-pkg-defaults aarch64-apple | python3 $selector --verify-available"
    echo "[dry-run] replace ex-vi-compat with vi if installed, then sudo pacman -S --needed <resolved desktop packages> snapper foot"
  else
    local -a desktop_pkgs=()
    mapfile -t desktop_pkgs < <(
      OMARCHY_PATH=/usr/share/omarchy omarchy-pkg-defaults aarch64-apple \
        | python3 "$selector" --verify-available
    )
    if printf '%s\n' "${desktop_pkgs[@]}" | grep -Fxq 'vi'; then
      if pacman -Qq ex-vi-compat >/dev/null 2>&1; then
        sudo pacman -R --noconfirm ex-vi-compat
      fi
    fi
    sudo pacman -S --needed "${desktop_pkgs[@]}" snapper foot
  fi

  log "Applying Omarchy system configuration and enabling desktop services (bootloader untouched)"
  run sudo env OMARCHY_PATH=/usr/share/omarchy omarchy-apply-system --defer-provisioning --first-install
  run sudo systemctl disable omarchy-provision-hardware.service || true
  # On an encrypted Aurora install (GRUB or Limine), LUKS is the boot unlock prompt;
  # configure greetd autologin for the active user so boot asks for the password once.
  run sudo omarchy-system-login "$USER" --autologin
  run sudo systemctl enable \
    greetd.service \
    omarchy-aurora-keyring.service \
    omarchy-aurora-hardware.service \
    omarchy-aurora-owners.service
  run sudo systemctl set-default graphical.target
  if [[ -x /usr/lib/omarchy-aurora/finalize-owners ]] || (( DRY_RUN )); then
    run sudo /usr/lib/omarchy-aurora/finalize-owners
  fi

  unpin_legacy_wifi_interfaces
}

unpin_legacy_wifi_interfaces() {
  # omarchy-mac switches NetworkManager to iwd, which keeps the kernel interface
  # name wlan0 instead of wld0. Clear stale wld0 interface pins on existing
  # Wi-Fi profiles so iwd does not wedge brcmfmac on first boot (omarchy-aurora#18).
  if ! command -v nmcli >/dev/null 2>&1; then
    return 0
  fi
  local name iface
  while IFS=: read -r name _; do
    [[ -n "$name" ]] || continue
    iface="$(nmcli -g connection.interface-name connection show "$name" 2>/dev/null || true)"
    if [[ "$iface" == "wld0" ]]; then
      log "Clearing legacy wld0 interface pin on Wi-Fi profile: $name"
      run sudo nmcli connection modify "$name" connection.interface-name ""
    fi
  done < <(nmcli -t -f NAME,TYPE connection show 2>/dev/null | grep ':802-11-wireless$' || true)
}

configure_touchid_timeout() {
  if (( TOUCHID_TIMEOUT == 0 )); then
    log "Skipping Touch ID PAM timeout update (--touchid-timeout 0)"
    return 0
  fi
  log "Setting pam_fprintd.so timeout=${TOUCHID_TIMEOUT} in /etc/pam.d/sudo and /etc/pam.d/polkit-1"
  local pam_file
  for pam_file in /etc/pam.d/sudo /etc/pam.d/polkit-1; do
    if [[ ! -f "$pam_file" ]]; then
      echo "Skipping missing $pam_file"
      continue
    fi
    if ! grep -Eq '^[[:space:]]*-?auth[[:space:]].*pam_fprintd\.so' "$pam_file"; then
      echo "No pam_fprintd.so line in $pam_file; leaving untouched."
      continue
    fi
    if (( DRY_RUN )); then
      echo "[dry-run] update pam_fprintd.so line in $pam_file to include timeout=${TOUCHID_TIMEOUT}"
      continue
    fi
    sudo python3 - "$pam_file" "$TOUCHID_TIMEOUT" <<'PY'
from pathlib import Path
import re
import sys

path = Path(sys.argv[1])
timeout = sys.argv[2]
lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
changed = False
out = []
for line in lines:
    if re.match(r"^\s*-?auth\s+.*pam_fprintd\.so\b", line):
        if re.search(r"\btimeout=\d+", line):
            new_line = re.sub(r"\btimeout=\d+", f"timeout={timeout}", line)
        else:
            new_line = line.rstrip("\n") + f" timeout={timeout}\n"
        if new_line != line:
            changed = True
        out.append(new_line)
    else:
        out.append(line)
if changed:
    path.write_text("".join(out), encoding="utf-8")
PY
  done
}

takeover_bootloader() {
  if (( ! DO_BOOTLOADER_TAKEOVER )); then
    log "Keeping existing bootloader (--keep-bootloader / --only-omarchy)"
    return 0
  fi
  log "Switching bootloader to Limine UKIs (/usr/lib/omarchy-aurora/boot takeover)"
  run sudo /usr/lib/omarchy-aurora/boot takeover
  if (( ENABLE_SNAPPER_SYNC )); then
    run sudo systemctl enable --now limine-snapper-sync.service
  fi
}

install_cli_and_dotfiles() {
  if (( ONLY_OMARCHY )); then
    log "Skipping CLI extras, Tailscale, and dotfiles (--only-omarchy)"
    return 0
  fi
  log "Installing core CLI tools (git, github-cli, chezmoi, tailscale, shell tools)"
  run sudo pacman -S --needed \
    git github-cli chezmoi tailscale \
    uv keychain fzf eza starship zoxide wl-clipboard jq foot

  run sudo systemctl enable --now tailscaled.service

  if [[ -n "$DOTFILES_REPO" ]]; then
    log "Applying dotfiles from ${DOTFILES_REPO}"
    if (( ! DRY_RUN )) && ! gh auth status >/dev/null 2>&1; then
      echo "GitHub CLI is not authenticated; starting gh auth login..."
      gh auth login
    fi
    run chezmoi init --apply "https://github.com/${DOTFILES_REPO}.git"
    if command -v shell-doctor >/dev/null 2>&1; then
      run shell-doctor
    fi
  else
    echo "No --dotfiles-repo specified; skipping chezmoi init."
  fi
}

main() {
  require_aurora_alarm
  trust_omarchy_key
  configure_pacman_repos
  install_omarchy_aurora
  configure_plymouth_and_pacman_hook
  configure_touchid_timeout
  takeover_bootloader
  install_cli_and_dotfiles

  log "Bootstrap complete"
  if [[ -x "${SCRIPT_DIR}/verify-parity.sh" ]]; then
    echo "Run ${SCRIPT_DIR}/verify-parity.sh after reboot to verify hardware parity."
  fi
}

main
