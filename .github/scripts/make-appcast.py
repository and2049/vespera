"""Writes the single-item Sparkle appcast published beside a release's archive."""

import argparse
import email.utils
import os
import re
from xml.sax.saxutils import escape, quoteattr

parser = argparse.ArgumentParser()
parser.add_argument("--version", required=True)
parser.add_argument("--archive", required=True)
parser.add_argument("--signature", required=True)
parser.add_argument("--download-url", required=True)
parser.add_argument("--release-url", required=True)
parser.add_argument("--notes", required=True, help="markdown release notes file")
parser.add_argument("--output", required=True)
arguments = parser.parse_args()

if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", arguments.version):
    raise SystemExit(f"not a release version: {arguments.version}")
if not re.fullmatch(r"[A-Za-z0-9+/]{86}==", arguments.signature):
    raise SystemExit("not an EdDSA signature")
with open(arguments.notes, encoding="utf-8") as notes_file:
    notes = notes_file.read().strip().replace("]]>", "]]]]><![CDATA[>")

version = escape(arguments.version)
release_url = escape(arguments.release_url)
appcast = f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>vespera</title>
    <link>{release_url}</link>
    <item>
      <title>vespera {version}</title>
      <pubDate>{email.utils.formatdate(usegmt=True)}</pubDate>
      <link>{release_url}</link>
      <sparkle:version>{version}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>14.0.0</sparkle:minimumSystemVersion>
      <sparkle:hardwareRequirements>arm64</sparkle:hardwareRequirements>
      <sparkle:fullReleaseNotesLink>{release_url}</sparkle:fullReleaseNotesLink>
      <description sparkle:format="markdown"><![CDATA[{notes}]]></description>
      <enclosure url={quoteattr(arguments.download_url)} length="{os.path.getsize(arguments.archive)}" type="application/octet-stream" sparkle:edSignature={quoteattr(arguments.signature)}/>
    </item>
  </channel>
</rss>
"""
with open(arguments.output, "w", encoding="utf-8") as output:
    output.write(appcast)
