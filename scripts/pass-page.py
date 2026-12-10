#!/usr/bin/env python3
"""Points the Pass page (pass-FE web/pass/index.html) at a new Mac release.

    python3 scripts/pass-page.py PAGE --version 1.6 --headline "Import from 1Password and others"

Changes the announcement at the top ("Pass 1.6 for Mac: <headline>", linking to the release notes), and the
"Download 1.6" and "What's new" links in the Mac row. Fails if any of them isn't found, so a redesigned page is
noticed instead of silently left behind. --check only makes sure it would work, and changes nothing.
"""
import argparse
import html
import re
import sys

REPO = "https://github.com/VaultSpec/pass-ios"


def update(text: str, version: str, headline: str) -> str:
    notes = f"{REPO}/releases/tag/v{version}"
    changes = [
        # The announcement link and its text.
        (r'(<a class="release-note" href=")[^"]*(")', rf"\g<1>{notes}\g<2>"),
        # Whatever it announces now (a Mac release, or the Windows and Linux apps).
        (r"(<span>)Pass [^<:]*: [^<]*(</span>)",
         lambda m: f"{m.group(1)}Pass {version} for Mac: {html.escape(headline, quote=False)}{m.group(2)}"),
        # The Mac row.
        (r'(<a class="inline" href="/download/mac">)Download [0-9][0-9.]*(</a>)', rf"\g<1>Download {version}\g<2>"),
        (rf'(<a class="inline" href="){re.escape(REPO)}/releases/tag/v[0-9][0-9.]*(">What’s new</a>)', rf"\g<1>{notes}\g<2>"),
    ]
    for pattern, replacement in changes:
        text, count = re.subn(pattern, replacement, text, count=1)
        if count != 1:
            sys.exit(f"error: the Pass page has nothing matching {pattern}")
    return text


def main() -> None:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("page")
    p.add_argument("--version", required=True)
    p.add_argument("--headline", required=True, help="what's new, in a few words")
    p.add_argument("--check", action="store_true", help="change nothing; fail if the page can't be updated")
    a = p.parse_args()
    if not re.fullmatch(r"[0-9]+(\.[0-9]+){0,2}", a.version):
        sys.exit(f"error: {a.version!r} isn't a version")
    headline = " ".join(a.headline.split())
    if not headline or len(headline) > 90:
        sys.exit("error: the headline should be a few words, at most 90 characters")
    with open(a.page, encoding="utf-8") as f:
        text = f.read()
    new = update(text, a.version, headline)
    if a.check:
        return
    with open(a.page, "w", encoding="utf-8") as f:
        f.write(new)


if __name__ == "__main__":
    main()
