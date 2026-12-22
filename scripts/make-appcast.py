#!/usr/bin/env python3
"""Write the Sparkle appcast (update feed) for one release to stdout.

Used by .github/workflows/release.yml. The feed holds only the newest stable
release: it is served as releases/latest/download/appcast.xml, so every
release replaces it, and Sparkle only needs the newest item.

Versions come from the built app, never from the tag, so the feed always
describes exactly what was signed:
  sparkle:version             CFBundleVersion (the release workflow's run number;
                              Sparkle compares this and it only ever grows)
  sparkle:shortVersionString  CFBundleShortVersionString (shown to the user)
  sparkle:minimumSystemVersion  LSMinimumSystemVersion
"""

import argparse
import email.utils
import os
import plistlib
import sys
from xml.sax.saxutils import escape, quoteattr

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"


def cdata(text: str) -> str:
    # "]]>" cannot appear inside CDATA; split it across two sections.
    return "<![CDATA[" + text.replace("]]>", "]]]]><![CDATA[>") + "]]>"


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--app", required=True, help="built TetherKitNext.app")
    parser.add_argument("--dmg", required=True, help="the signed, notarized DMG")
    parser.add_argument("--signature", required=True, help="sign_update -p output")
    parser.add_argument("--notes", required=True, help="release notes (Markdown)")
    parser.add_argument("--download-url", required=True)
    parser.add_argument("--release-url", required=True)
    args = parser.parse_args()

    with open(os.path.join(args.app, "Contents", "Info.plist"), "rb") as handle:
        info = plistlib.load(handle)
    build = str(info["CFBundleVersion"])
    version = str(info["CFBundleShortVersionString"])
    minimum = str(info.get("LSMinimumSystemVersion", "14.0"))
    if not build.isdigit():
        print(f"error: CFBundleVersion {build!r} is not a build number", file=sys.stderr)
        return 1
    for url in (args.download_url, args.release_url):
        if not url.startswith("https://"):
            print(f"error: {url} is not https", file=sys.stderr)
            return 1

    with open(args.notes, encoding="utf-8") as handle:
        notes = handle.read().strip()
    length = os.path.getsize(args.dmg)
    published = email.utils.formatdate(usegmt=True)
    title = escape(f"TetherKitNext {version}")

    sys.stdout.write(f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="{SPARKLE_NS}">
  <channel>
    <title>TetherKitNext</title>
    <link>{escape(args.release_url)}</link>
    <language>en</language>
    <item>
      <title>{title}</title>
      <pubDate>{published}</pubDate>
      <sparkle:version>{escape(build)}</sparkle:version>
      <sparkle:shortVersionString>{escape(version)}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{escape(minimum)}</sparkle:minimumSystemVersion>
      <sparkle:fullReleaseNotesLink>{escape(args.release_url)}</sparkle:fullReleaseNotesLink>
      <description sparkle:format="markdown">{cdata(notes)}</description>
      <enclosure url={quoteattr(args.download_url)}
                 length="{length}"
                 type="application/octet-stream"
                 sparkle:edSignature={quoteattr(args.signature)} />
    </item>
  </channel>
</rss>
""")
    return 0


if __name__ == "__main__":
    sys.exit(main())
