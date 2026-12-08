#!/usr/bin/env python3
"""Resolve Omarchy aarch64-apple desktop packages while keeping Aurora hardware providers."""
import argparse
import subprocess
import sys

ALIASES = {
    "nvim": "neovim",
    "dotnet-runtime": "dotnet-runtime-bin",
    "omarchy-power-profiles-daemon": "power-profiles-daemon",
    "linux": "linux-aurora",
    "linux-aarch64": "linux-aurora",
    "linux-asahi": "linux-aurora",
    "linux-headers": "linux-aurora-headers",
    "linux-asahi-headers": "linux-aurora-headers",
    "m1n1": "aura",
    "m1n1-aurora": "aura",
    "uboot-asahi": "uboot-aurora",
    "mesa": "mesa-aurora",
    "vulkan-asahi": "vulkan-aurora",
    "asahi-audio": "aurora-audio",
    "alsa-ucm-conf-asahi": "alsa-ucm-conf-aurora",
    "asahi-bless": "aurora-bless",
    "libva-v4l2_request-avd": "libva-v4l2-request-avd",
    "upower": "upower-aurora",
    "networkmanager": "networkmanager-aurora",
    "omarchy-mac-boot": "omarchy-aurora",
}

# Aurora owns first-boot encryption and Apple boot setup; keep competing boot stacks out.
EXCLUDED_BOOT = {"omarchy-first-boot", "omarchy-apple-boot"}
ALARM_DESKTOP = {"ffmpeg"}
OVERLAY = {"omarchy", "omarchy-settings", "omarchy-mac", "omarchy-aurora"}


def pacman_repo_packages(repo: str) -> set[str]:
    proc = subprocess.run(
        ["pacman", "-Slq", repo],
        check=False,
        capture_output=True,
        text=True,
    )
    if proc.returncode != 0:
        return set()
    return {line.strip() for line in proc.stdout.splitlines() if line.strip()}


def resolve_targets(names: list[str], aurora_pkgs: set[str]) -> list[str]:
    result: list[str] = []
    for raw in names:
        original = raw.strip()
        if not original or original.startswith("#") or original in EXCLUDED_BOOT:
            continue
        name = ALIASES.get(original, original)
        if name in aurora_pkgs:
            target = f"aurora/{name}"
        elif name in ALARM_DESKTOP:
            target = f"extra/{name}"
        elif name in OVERLAY:
            target = f"omarchy-aurora/{name}"
        else:
            target = name
        if target not in result:
            result.append(target)
    return result


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--defaults-file",
        help="Read package names from file instead of stdin",
    )
    parser.add_argument(
        "--verify-available",
        action="store_true",
        help="Fail if any resolved target is missing from configured pacman repos",
    )
    args = parser.parse_args()

    if args.defaults_file:
        with open(args.defaults_file, encoding="utf-8") as fh:
            raw_names = fh.read().splitlines()
    else:
        raw_names = sys.stdin.read().splitlines()

    raw_names.extend(sorted(ALARM_DESKTOP))
    aurora_pkgs = pacman_repo_packages("aurora")
    targets = resolve_targets(raw_names, aurora_pkgs)

    if args.verify_available:
        missing = [
            pkg
            for pkg in targets
            if subprocess.run(
                ["pacman", "-Si", pkg],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
            ).returncode
            != 0
        ]
        if missing:
            print(
                "ERROR: Omarchy packages unavailable in pacman repos: "
                + ", ".join(missing),
                file=sys.stderr,
            )
            return 1

    for pkg in targets:
        print(pkg)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
