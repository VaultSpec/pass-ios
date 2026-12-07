#!/usr/bin/env python3
"""Builds AppResources/service_directory/service-directory.tsv: service name → website domain, one per line.

The list behind name suggestions in the item editor (ServiceDirectory.swift). It ships inside the app, so typing a
name never leaves the device.

    curl -fsSL -o /tmp/2fa.json https://api.2fa.directory/v3/all.json
    python3 scripts/build-service-directory.py /tmp/2fa.json

Source: 2FA Directory (github.com/2factorauth/twofactorauth), MIT licence, see service-directory-LICENSE.txt.
EXTRA adds big services the directory files under other names.
"""
import json
import sys
from pathlib import Path

EXTRA = {
    "Google": "google.com",
    "Gmail": "mail.google.com",
    "YouTube": "youtube.com",
    "Microsoft": "microsoft.com",
    "Outlook": "outlook.com",
    "Proton Mail": "proton.me",
    "iCloud": "icloud.com",
    "Netflix": "netflix.com",
    "X": "x.com",
    "Twitter": "x.com",
}

def main(source: str) -> None:
    entries = json.loads(Path(source).read_text())
    services: dict[str, tuple[str, str]] = {}
    for name, data in entries:
        domain = (data.get("domain") or "").strip().lower()
        name = " ".join(name.split())
        if not domain or not name or "\t" in name:
            continue
        services.setdefault(name.lower(), (name, domain))
    for name, domain in EXTRA.items():
        services.setdefault(name.lower(), (name, domain))
    out = Path(__file__).resolve().parent.parent / "AppResources/service_directory/service-directory.tsv"
    lines = [f"{name}\t{domain}" for name, domain in sorted(services.values(), key=lambda s: s[0].lower())]
    out.write_text("\n".join(lines) + "\n")
    print(f"{len(lines)} services → {out}")

if __name__ == "__main__":
    main(sys.argv[1])
