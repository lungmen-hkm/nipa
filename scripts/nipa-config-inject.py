#!/usr/bin/env python3
"""Nipa zero-touch declarative config injector.

Injects a small nipa.conf / nipa.yaml file into a staged rootfs directory:
  - hostname_prefix -> /etc/nipa/hostname_prefix (+ /etc/hostname fallback)
  - network.usb_gadget -> /etc/nipa/usb.conf
  - network.wifi_ssid/wifi_psk -> NetworkManager keyfile + wpa_supplicant.conf
  - security.ssh_authorized_keys -> /home/nipa/.ssh/authorized_keys (+ root)
  - security.disable_password_auth -> sshd drop-in
  - power.battery_max_percent/battery_min_percent -> /etc/nipa/power.conf
"""
from __future__ import annotations

import argparse
import os
import re
import sys
from pathlib import Path


def strip_comment(line: str) -> str:
    out = []
    quote = None
    escaped = False
    for ch in line:
        if quote == '"':
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                quote = None
            out.append(ch)
            continue
        if quote == "'":
            if ch == "'":
                quote = None
            out.append(ch)
            continue
        if ch in ("'", '"'):
            quote = ch
        elif ch == "#":
            break
        out.append(ch)
    return "".join(out).rstrip()


def parse_scalar(value: str) -> str:
    value = value.strip()
    if len(value) >= 2 and value[0] == value[-1] == '"':
        inner = value[1:-1]
        out = []
        i = 0
        while i < len(inner):
            if inner[i] == "\\" and i + 1 < len(inner):
                nxt = inner[i + 1]
                mapping = {"n": "\n", "r": "\r", "t": "\t", '"': '"', "\\": "\\"}
                out.append(mapping.get(nxt, "\\" + nxt))
                i += 2
            else:
                out.append(inner[i])
                i += 1
        return "".join(out)
    if len(value) >= 2 and value[0] == value[-1] == "'":
        return value[1:-1].replace("''", "'")
    return value


def truthy(value) -> bool:
    if isinstance(value, bool):
        return value
    return str(value).strip().lower() in ("true", "yes", "1", "on")


def parse_simple_yaml(text: str) -> dict:
    """Parse the documented Nipa config subset (scalars, nested maps, lists)."""
    result: dict = {}
    section: str | None = None
    list_key: str | None = None
    for raw in text.splitlines():
        line = strip_comment(raw)
        if not line.strip():
            continue
        indent = len(line) - len(line.lstrip(" "))
        content = line.strip()
        if indent == 0:
            list_key = None
            if ":" not in content:
                raise ValueError(f"invalid config line: {raw!r}")
            key, _, value = content.partition(":")
            key = key.strip()
            value = value.strip()
            if value == "":
                result.setdefault(key, {})
                section = key
            else:
                result[key] = parse_scalar(value)
                section = None
            continue
        if section is None:
            raise ValueError(f"indented line outside section: {raw!r}")
        target = result.setdefault(section, {})
        if content.startswith("- "):
            if list_key is None:
                raise ValueError(f"list item without key: {raw!r}")
            target.setdefault(list_key, []).append(parse_scalar(content[2:].strip()))
            continue
        if ":" not in content:
            raise ValueError(f"invalid config line: {raw!r}")
        key, _, value = content.partition(":")
        key = key.strip()
        value = value.strip()
        if value == "":
            list_key = key
            target[key] = []
        else:
            list_key = None
            target[key] = parse_scalar(value)
    return result


def write_file(stage: Path, rel: str, content: str, mode: int = 0o644) -> Path:
    path = stage / rel.lstrip("/")
    path.parent.mkdir(parents=True, exist_ok=True)
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, "w") as fh:
        fh.write(content)
    os.chmod(path, mode)
    return path


def update_env_file(path: Path, updates: dict[str, str]) -> None:
    lines = path.read_text().splitlines() if path.exists() else []
    seen = set()
    out = []
    for line in lines:
        stripped = line.strip()
        if stripped and not stripped.startswith("#") and "=" in stripped:
            key = stripped.split("=", 1)[0].strip()
            if key in updates:
                out.append(f"{key}={updates[key]}")
                seen.add(key)
                continue
        out.append(line)
    for key, value in updates.items():
        if key not in seen:
            out.append(f"{key}={value}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("\n".join(out) + "\n")


def find_user(stage: Path, name: str) -> tuple[int, int] | None:
    passwd = stage / "etc/passwd"
    if not passwd.exists():
        return None
    for line in passwd.read_text().splitlines():
        parts = line.split(":")
        if len(parts) >= 4 and parts[0] == name:
            try:
                return int(parts[2]), int(parts[3])
            except ValueError:
                return None
    return None


def chown_checked(path: Path, uid: int, gid: int) -> None:
    try:
        os.chown(path, uid, gid)
    except (PermissionError, OSError) as exc:
        print(f"nipa-config: warning: chown {uid}:{gid} failed for {path}: {exc}",
              file=sys.stderr)


def wpa_escape(value: str) -> str:
    return value.replace("\\", "\\\\").replace('"', '\\"')


def gkey_escape(value: str) -> str:
    return value.replace("\\", "\\\\")


def parse_percent(value, field: str) -> int:
    try:
        num = int(str(value).strip())
    except (TypeError, ValueError):
        raise ValueError(f"{field} must be an integer percentage")
    if num < 1 or num > 100:
        raise ValueError(f"{field} must be between 1 and 100")
    return num


def main() -> int:
    ap = argparse.ArgumentParser(description="Inject nipa.conf into staged Nipa rootfs")
    ap.add_argument("stage_dir", help="staged rootfs directory")
    ap.add_argument("config", help="nipa.conf / nipa.yaml file")
    ap.add_argument("--device", default="", help="expected vendor/codename (optional)")
    args = ap.parse_args()

    try:
        return run(args)
    except ValueError as exc:
        print(f"nipa-config: {exc}", file=sys.stderr)
        return 1


def run(args) -> int:
    stage = Path(args.stage_dir)
    cfg_path = Path(args.config)
    if not stage.is_dir():
        raise ValueError(f"stage dir not found: {stage}")
    if not cfg_path.is_file():
        raise ValueError(f"config not found: {cfg_path}")

    cfg = parse_simple_yaml(cfg_path.read_text())
    applied: list[str] = []

    dev = cfg.get("device")
    if dev:
        dev_s = str(dev).strip()
        if not dev_s or "\n" in dev_s or "\r" in dev_s:
            raise ValueError("device must be a single-line value")
        dev_norm = dev_s.replace("/", "-").replace("_", "-")
        if args.device:
            exp = args.device.replace("/", "-").replace("_", "-")
            if dev_norm != exp:
                print(f"nipa-config: warning: config device '{dev_s}' != target '{args.device}'",
                      file=sys.stderr)
        write_file(stage, "etc/nipa/device", f"{dev_s}\n")
        applied.append(f"device={dev_s}")

    hostname_prefix = cfg.get("hostname_prefix")
    if hostname_prefix:
        hostname = str(hostname_prefix).strip()
        if not re.fullmatch(r"[A-Za-z0-9](?:[A-Za-z0-9-]{0,46}[A-Za-z0-9])?", hostname):
            raise ValueError(f"invalid hostname_prefix '{hostname}'")
        write_file(stage, "etc/nipa/hostname_prefix", f"{hostname}\n")
        # Fallback until the gadget service appends the stable short device id.
        write_file(stage, "etc/hostname", f"{hostname}\n")
        applied.append(f"hostname_prefix={hostname}")

    network = cfg.get("network") or {}
    if isinstance(network, dict):
        usb_gadget = network.get("usb_gadget")
        if usb_gadget:
            val = str(usb_gadget).strip().lower()
            if val not in ("ecm", "ncm", "rndis"):
                raise ValueError(f"invalid usb_gadget '{val}'")
            update_env_file(stage / "etc/nipa/usb.conf", {"USB_FUNCTION": val})
            applied.append(f"usb_gadget={val}")
        ssid = network.get("wifi_ssid")
        psk = network.get("wifi_psk")
        if ssid is not None:
            ssid_s = str(ssid)
            psk_s = str(psk) if psk is not None else ""
            if any(c in ssid_s for c in "\r\n\0") or not ssid_s:
                raise ValueError("wifi_ssid must be a non-empty single-line string")
            if len(ssid_s.encode("utf-8")) > 32:
                raise ValueError("wifi_ssid must be at most 32 bytes")
            if psk_s:
                if any(c in psk_s for c in "\r\n\0"):
                    raise ValueError("wifi_psk must be a single-line string")
                if not ((len(psk_s) == 64 and re.fullmatch(r"[0-9A-Fa-f]{64}", psk_s)) or
                        (8 <= len(psk_s) <= 63)):
                    raise ValueError("wifi_psk must be 8-63 characters or 64 hex digits")
            nm = [
                "[connection]",
                f"id={gkey_escape(ssid_s)}",
                "type=wifi",
                "autoconnect=true",
                "",
                "[wifi]",
                "mode=infrastructure",
                f"ssid={gkey_escape(ssid_s)}",
                "hidden=false",
                "",
            ]
            if psk_s:
                nm += [
                    "[wifi-security]",
                    "key-mgmt=wpa-psk",
                    f"psk={gkey_escape(psk_s)}",
                    "",
                ]
            nm += ["[ipv4]", "method=auto", "", "[ipv6]", "method=auto", ""]
            write_file(stage, "etc/NetworkManager/system-connections/nipa-wifi.nmconnection",
                       "\n".join(nm), 0o600)
            if psk_s:
                wpas = [
                    "ctrl_interface=DIR=/run/wpa_supplicant GROUP=wheel",
                    "update_config=1",
                    "country=00",
                    "",
                    "network={",
                    f'\tssid="{wpa_escape(ssid_s)}"',
                    f'\tpsk="{wpa_escape(psk_s)}"',
                    "\tkey_mgmt=WPA-PSK",
                    "}",
                    "",
                ]
                write_file(stage, "etc/wpa_supplicant/wpa_supplicant.conf",
                           "\n".join(wpas), 0o600)
            applied.append(f"wifi_ssid={ssid_s}")

    security = cfg.get("security") or {}
    if isinstance(security, dict):
        keys = security.get("ssh_authorized_keys") or []
        if isinstance(keys, str):
            keys = [keys]
        keys = [str(k).strip() for k in keys if str(k).strip()]
        if keys:
            key_data = "\n".join(keys) + "\n"
            nipa_ids = find_user(stage, "nipa") or (1000, 1000)
            for rel, owner in (("home/nipa/.ssh/authorized_keys", nipa_ids),
                               ("root/.ssh/authorized_keys", (0, 0))):
                p = write_file(stage, rel, key_data, 0o600)
                os.chmod(p.parent, 0o700)
                chown_checked(p.parent, *owner)
                chown_checked(p, *owner)
            applied.append(f"ssh_authorized_keys={len(keys)}")

        if truthy(security.get("disable_password_auth")):
            conf = stage / "etc/ssh/sshd_config.d/10-nipa.conf"
            text = conf.read_text() if conf.exists() else ""
            for key in ("PasswordAuthentication", "KbdInteractiveAuthentication"):
                if re.search(rf"^{key}\s+", text, flags=re.M):
                    text = re.sub(rf"^{key}\s+.*$", f"{key} no", text, flags=re.M)
                else:
                    if text and not text.endswith("\n"):
                        text += "\n"
                    text += f"{key} no\n"
            write_file(stage, "etc/ssh/sshd_config.d/10-nipa.conf", text, 0o644)
            applied.append("disable_password_auth=true")

    power = cfg.get("power") or {}
    if isinstance(power, dict):
        updates = {}
        if power.get("battery_max_percent") is not None:
            updates["BATTERY_MAX_PERCENT"] = str(parse_percent(
                power["battery_max_percent"], "battery_max_percent"))
        if power.get("battery_min_percent") is not None:
            updates["BATTERY_MIN_PERCENT"] = str(parse_percent(
                power["battery_min_percent"], "battery_min_percent"))
        if updates:
            if ("BATTERY_MAX_PERCENT" in updates and "BATTERY_MIN_PERCENT" in updates and
                    int(updates["BATTERY_MIN_PERCENT"]) >= int(updates["BATTERY_MAX_PERCENT"])):
                raise ValueError("battery_min_percent must be lower than battery_max_percent")
            update_env_file(stage / "etc/nipa/power.conf", updates)
            applied.append("power=" + ",".join(f"{k}={v}" for k, v in updates.items()))

    print("nipa-config: applied " + (", ".join(applied) if applied else "no settings"))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
