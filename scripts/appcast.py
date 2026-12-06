#!/usr/bin/env python3
"""Adds a release to the Sparkle update feed (pass-FE web/public/pass/appcast.xml, served as vaultspec.me/pass/appcast.xml), newest first.

    python3 scripts/appcast.py FEED --version 1.6 --build 8 --length 19364749 --signature BASE64 [--min-system 26.0]

The DMG is the one on the GitHub release (VaultSpec-Pass-mac.dmg under tag v<version>). An item for the same build
is replaced. The feed is signed afterwards with sign_update (release-mac.sh does that), which embeds the signature
in a comment at the end; this script drops that comment, since any change makes it wrong.
"""
import argparse
import re
import sys
from email.utils import formatdate
from xml.sax.saxutils import escape

EMPTY = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>VaultSpec Pass for Mac</title>
    <link>https://vaultspec.me/pass/appcast.xml</link>
    <description>Updates to VaultSpec Pass for Mac.</description>
    <language>en</language>
  </channel>
</rss>
"""

REPO = "https://github.com/VaultSpec/pass-ios"


def item(a: argparse.Namespace) -> str:
    tag = f"v{a.version}"
    url = a.url or f"{REPO}/releases/download/{tag}/VaultSpec-Pass-mac.dmg"
    notes = f"{REPO}/releases/tag/{tag}"
    return f"""    <item>
      <title>VaultSpec Pass {escape(a.version)}</title>
      <pubDate>{formatdate(usegmt=True)}</pubDate>
      <sparkle:version>{escape(a.build)}</sparkle:version>
      <sparkle:shortVersionString>{escape(a.version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(a.min_system)}</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>{escape(notes)}</sparkle:fullReleaseNotesLink>
      <description><![CDATA[<p>VaultSpec Pass {escape(a.version)} for Mac. <a href="{notes}">What's new</a></p>]]></description>
      <enclosure url="{escape(url)}" length="{int(a.length)}" type="application/octet-stream"
                 sparkle:edSignature="{escape(a.signature)}"/>
    </item>
"""


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    p.add_argument("feed")
    p.add_argument("--version", required=True)
    p.add_argument("--build", required=True)
    p.add_argument("--length", required=True)
    p.add_argument("--signature", required=True)
    p.add_argument("--min-system", default="26.0")
    p.add_argument("--url", help="where the DMG is, if not the GitHub release (scripts/test-update.sh)")
    a = p.parse_args()
    if not re.fullmatch(r"\d+(\.\d+){1,2}", a.version) or not a.build.isdigit():
        print(f"error: version {a.version!r} or build {a.build!r} doesn't look right", file=sys.stderr)
        return 1

    try:
        text = open(a.feed, encoding="utf-8").read()
    except FileNotFoundError:
        text = EMPTY
    # The old feed signature, which this change makes wrong.
    text = re.sub(r"\n?<!-- sparkle-signatures:.*?-->\n?", "\n", text, flags=re.S).rstrip() + "\n"
    # The same build again replaces its item.
    text = re.sub(r"[ \t]*<item>(?:(?!</item>).)*<sparkle:version>" + re.escape(a.build) + r"</sparkle:version>.*?</item>\n",
                  "", text, flags=re.S)
    anchor = "<language>en</language>\n"
    if anchor not in text:
        print("error: the feed has no <language> line to add after", file=sys.stderr)
        return 1
    text = text.replace(anchor, anchor + item(a), 1)
    open(a.feed, "w", encoding="utf-8").write(text)
    return 0


if __name__ == "__main__":
    sys.exit(main())
