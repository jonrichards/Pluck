#!/usr/bin/env python3
"""Insert or update a Sparkle 2 release item in appcast.xml."""

import argparse
from datetime import datetime, timezone
from email.utils import format_datetime
import os
import xml.etree.ElementTree as ET

SPARKLE_NS = "http://www.andymatuschak.org/xml-namespaces/sparkle"
DC_NS = "http://purl.org/dc/elements/1.1/"

ET.register_namespace("sparkle", SPARKLE_NS)
ET.register_namespace("dc", DC_NS)


def qname(ns: str, tag: str) -> str:
    return f"{{{ns}}}{tag}"


def load_or_create_appcast(path: str) -> ET.Element:
    if os.path.exists(path):
        tree = ET.parse(path)
        root = tree.getroot()
        if root.find("channel") is not None:
            return root

    rss = ET.Element("rss", {"version": "2.0"})
    channel = ET.SubElement(rss, "channel")
    ET.SubElement(channel, "title").text = "Pluck Updates"
    ET.SubElement(channel, "link").text = "https://github.com/filiptepper/Pluck"
    ET.SubElement(channel, "description").text = "Most recent updates for Pluck."
    ET.SubElement(channel, "language").text = "en"
    return rss


def build_item(
    tag: str,
    short_version: str,
    build_version: str,
    min_system_version: str,
    download_url: str,
    release_notes_url: str,
    ed_signature: str,
    length: str,
) -> ET.Element:
    item = ET.Element("item")
    ET.SubElement(item, "title").text = f"Pluck {short_version}"
    ET.SubElement(item, "pubDate").text = format_datetime(datetime.now(timezone.utc))
    ET.SubElement(item, qname(SPARKLE_NS, "version")).text = build_version
    ET.SubElement(item, qname(SPARKLE_NS, "shortVersionString")).text = short_version
    ET.SubElement(item, qname(SPARKLE_NS, "minimumSystemVersion")).text = min_system_version
    ET.SubElement(item, qname(SPARKLE_NS, "releaseNotesLink")).text = release_notes_url
    ET.SubElement(
        item,
        "enclosure",
        {
            "url": download_url,
            qname(SPARKLE_NS, "edSignature"): ed_signature,
            "length": length,
            "type": "application/octet-stream",
        },
    )
    return item


def main() -> None:
    parser = argparse.ArgumentParser(description="Update Sparkle appcast.xml")
    parser.add_argument("--appcast", required=True, help="Path to appcast.xml")
    parser.add_argument("--tag", required=True, help="Git release tag (e.g. v1.2)")
    parser.add_argument("--short-version", required=True, help="CFBundleShortVersionString")
    parser.add_argument("--build-version", required=True, help="CFBundleVersion")
    parser.add_argument("--min-system-version", default="12.0")
    parser.add_argument("--download-url", required=True)
    parser.add_argument("--release-notes-url", required=True)
    parser.add_argument("--ed-signature", required=True)
    parser.add_argument("--length", required=True)
    parser.add_argument("--max-items", type=int, default=10)
    args = parser.parse_args()

    root = load_or_create_appcast(args.appcast)
    channel = root.find("channel")
    assert channel is not None

    # Remove any existing item with the same build version
    for existing in list(channel.findall("item")):
        ver_el = existing.find(qname(SPARKLE_NS, "version"))
        if ver_el is not None and ver_el.text == args.build_version:
            channel.remove(existing)

    new_item = build_item(
        tag=args.tag,
        short_version=args.short_version,
        build_version=args.build_version,
        min_system_version=args.min_system_version,
        download_url=args.download_url,
        release_notes_url=args.release_notes_url,
        ed_signature=args.ed_signature,
        length=args.length,
    )

    # Insert new item before the first existing <item> (or at end of channel)
    first_item_idx = next(
        (i for i, child in enumerate(list(channel)) if child.tag == "item"),
        len(channel),
    )
    channel.insert(first_item_idx, new_item)

    # Trim old items beyond max_items
    items = channel.findall("item")
    for old_item in items[args.max_items :]:
        channel.remove(old_item)

    ET.indent(root, space="  ")
    tree = ET.ElementTree(root)
    os.makedirs(os.path.dirname(os.path.abspath(args.appcast)), exist_ok=True)
    tree.write(args.appcast, encoding="utf-8", xml_declaration=True)
    print(f"Updated {args.appcast} with Pluck {args.short_version} (build {args.build_version}).")


if __name__ == "__main__":
    main()
