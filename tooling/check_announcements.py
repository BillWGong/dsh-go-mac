#!/usr/bin/env python3
"""Validate docs/announcements/announcements.json before pushing it to main.

Mirrors the client rules in app/lib/announcements/announcements.dart so a bad
edit is caught here instead of being dropped silently on users' Macs.

    python3 tooling/check_announcements.py docs/announcements/announcements.json
"""

import json
import re
import sys
from datetime import datetime

ID = re.compile(r"^[a-z0-9][a-z0-9._-]{0,63}$")
VERSION = re.compile(r"^[vV]?(\d+)\.(\d+)(?:\.(\d+))?(?:-([0-9A-Za-z.-]+))?$")
PLATFORMS = {"macos", "windows", "linux", "android", "ios", "all"}
TYPES = {"general", "important", "update", "maintenance", "festival"}
LEVELS = {"low", "normal", "high"}


def parse_time(value):
    if not isinstance(value, str) or not value.strip():
        return None
    text = value.strip()
    if text.endswith("Z"):
        text = text[:-1] + "+00:00"
    try:
        return datetime.fromisoformat(text)
    except ValueError:
        return None


def check_localized(raw, limit):
    if not isinstance(raw, dict):
        return None
    zh = raw.get("zh") if isinstance(raw.get("zh"), str) else ""
    en = raw.get("en") if isinstance(raw.get("en"), str) else ""
    zh, en = zh.strip(), en.strip()
    if not zh and not en:
        return None
    if len(zh or en) > limit or len(en or zh) > limit:
        return None
    return (zh or en, en or zh)


def check_item(item, errors, index):
    where = f"announcements[{index}]"
    if not isinstance(item, dict):
        errors.append(f"{where}: not an object")
        return
    if not isinstance(item.get("id"), str) or not ID.match(item["id"]):
        errors.append(f"{where}: invalid id {item.get('id')!r}")
    rev = item.get("revision")
    if not isinstance(rev, int) or isinstance(rev, bool) or not (1 <= rev <= 100000):
        errors.append(f"{where}: revision must be an integer in 1..100000")
    if check_localized(item.get("title"), 80) is None:
        errors.append(f"{where}: title needs zh and/or en, each <= 80 chars")
    if check_localized(item.get("body"), 2400) is None:
        errors.append(f"{where}: body needs zh and/or en, each <= 2400 chars")
    if parse_time(item.get("publishedAt")) is None:
        errors.append(f"{where}: publishedAt must be an ISO 8601 time")
    starts = parse_time(item["startsAt"]) if item.get("startsAt") is not None else None
    expires = parse_time(item["expiresAt"]) if item.get("expiresAt") is not None else None
    if item.get("startsAt") is not None and starts is None:
        errors.append(f"{where}: startsAt is not ISO 8601")
    if item.get("expiresAt") is not None and expires is None:
        errors.append(f"{where}: expiresAt is not ISO 8601")
    if starts and expires and expires <= starts:
        errors.append(f"{where}: expiresAt must be after startsAt")
    for key in ("minVersion", "maxVersion"):
        value = item.get(key)
        if value is not None and (not isinstance(value, str) or not VERSION.match(value)):
            errors.append(f"{where}: {key} is not a version")
    platforms = item.get("platforms", ["macos"])
    if not isinstance(platforms, list) or not platforms or any(p not in PLATFORMS for p in platforms):
        errors.append(f"{where}: platforms must be a non-empty subset of {sorted(PLATFORMS)}")
    if "type" in item and item["type"] not in TYPES:
        errors.append(f"{where}: unknown type {item['type']!r} (will be shown as general)")
    if "level" in item and item["level"] not in LEVELS:
        errors.append(f"{where}: unknown level {item['level']!r} (will be shown as normal)")
    if "dismissible" in item and not isinstance(item["dismissible"], bool):
        errors.append(f"{where}: dismissible must be a boolean")
    action = item.get("action")
    if action is not None:
        if not isinstance(action, dict):
            errors.append(f"{where}: action must be an object")
        else:
            if check_localized({"zh": action.get("zh"), "en": action.get("en")}, 32) is None:
                errors.append(f"{where}: action label needs zh and/or en, each <= 32 chars")
            url = action.get("url")
            if not isinstance(url, str) or not url.startswith("https://") or len(url) <= len("https://"):
                errors.append(f"{where}: action.url must be an https link")


def main(paths):
    failed = False
    for path in paths:
        with open(path, encoding="utf-8") as f:
            doc = json.load(f)
        errors = []
        if not isinstance(doc, dict) or doc.get("schema") != 1:
            errors.append("schema must be 1")
        items = doc.get("announcements") if isinstance(doc, dict) else None
        if not isinstance(items, list):
            errors.append("announcements must be a list")
        else:
            if len(items) > 50:
                errors.append("at most 50 announcements")
            seen = {}
            for i, item in enumerate(items):
                check_item(item, errors, i)
                if isinstance(item, dict) and isinstance(item.get("id"), str):
                    key, rev = item["id"], item.get("revision", 0)
                    if key in seen and seen[key] == rev:
                        errors.append(f"duplicate id {key!r} with the same revision")
                    seen[key] = max(seen.get(key, 0), rev if isinstance(rev, int) else 0)
        if errors:
            failed = True
            print(f"{path}: {len(errors)} problem(s)")
            for e in errors:
                print("  -", e)
        else:
            print(f"{path}: ok ({len(items)} announcement(s))")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:] or ["docs/announcements/announcements.json"]))
