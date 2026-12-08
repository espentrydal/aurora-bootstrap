# aurora-bootstrap

Bootstrap scripts for installing **Omarchy Aurora** (`aurora-silicon/omarchy-aurora`) on top of an **Aurora ALARM** Apple Silicon Mac installation, plus a read-only hardware parity checker.

## What it does

1. Verifies and trusts Omarchy's package signing key (`40DFB630FF42BCFFB047046CF0134EE680CAC571`).
2. Adds `[omarchy-aurora]` and `[omarchy]` repositories to `/etc/pacman.conf` below `[aurora]` so Aurora's kernel, Mesa, and hardware providers always take precedence.
3. Removes the Plymouth Arch watermark and pins `NoExtract` in `/etc/pacman.conf`.
4. Installs `omarchy-aurora`, `omarchy`, `omarchy-mac`, `omarchy-settings`, and the `aarch64-apple` Omarchy desktop package set via `select-omarchy-packages.py` (excluding `omarchy-first-boot` and `omarchy-apple-boot`, and preserving Aurora hardware packages).
5. Configures `pam_fprintd.so timeout=10` in `/etc/pam.d/sudo` and `/etc/pam.d/polkit-1` (keeping Aurora's default automatic password fallback over SSH and when the laptop lid is closed).
6. In full fresh-install mode: switches to Limine UKIs with Btrfs Snapper boot entries (`/usr/lib/omarchy-aurora/boot takeover` + `limine-snapper-sync.service`), installs core CLI tools, enables `tailscaled`, and applies your `--dotfiles-repo` via `chezmoi`.

## Usage

### 1. Test only the Omarchy desktop layer on an existing Aurora ALARM install (keep stock GRUB)

```bash
git clone https://github.com/espentrydal/aurora-bootstrap.git && cd aurora-bootstrap && ./bootstrap.sh --only-omarchy --keep-bootloader
```

Preview without making any changes first:

```bash
./bootstrap.sh --only-omarchy --keep-bootloader --dry-run
```

### 2. Full fresh install on Aurora ALARM (Limine + Snapper + dotfiles)

After installing fresh Aurora ALARM from macOS via **Aurora Installer** and finishing first-boot:

```bash
git clone https://github.com/espentrydal/aurora-bootstrap.git && cd aurora-bootstrap && ./bootstrap.sh --dotfiles-repo OWNER/dotfiles
```

### 3. Verify hardware and Omarchy parity

```bash
./verify-parity.sh
```
