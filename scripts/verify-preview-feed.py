#!/usr/bin/env python3
"""Authenticate an appcast change and smoke-test its exact, signed preview ZIP."""
import argparse
import base64
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import xml.etree.ElementTree as ET
import zipfile

REPOSITORY = "https://github.com/pachi-33/Mindscape"
FEED_PATH = "updates/appcast.xml"
FEED_URL = f"https://raw.githubusercontent.com/pachi-33/Mindscape/main/{FEED_PATH}"
# SUPublicEDKey in the released beta.7 and beta.8 hosts. The candidate cannot supply its trust anchor.
PUBLIC_KEY = "toHRpDMVjG0k4S4HUhX5+/X6bPbaT9gHT40yG9otRP4="
SPARKLE = "{http://www.andymatuschak.org/xml-namespaces/sparkle}"
TRAILER = re.compile(rb"edSignature: ([A-Za-z0-9+/]{86}==)\nlength: ([0-9]+)\n-->\s*")
VERSION = re.compile(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}(?:-[0-9A-Za-z]+(?:[.-][0-9A-Za-z]+)*)?")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def verify_signature(file, encoded, work, openssl):
    signature = base64.b64decode(encoded, validate=True)
    require(len(signature) == 64, "Invalid Ed25519 signature length")
    signature_file = work / "signature"
    signature_file.write_bytes(signature)
    subprocess.run([openssl, "pkeyutl", "-verify", "-pubin", "-keyform", "DER", "-inkey", str(work / "key.der"),
                    "-rawin", "-in", str(file), "-sigfile", str(signature_file)], check=True, stdout=subprocess.DEVNULL)


def signed_catalog(data, work, openssl):
    xml, marker, tail = data.rpartition(b"<!-- sparkle-signatures:\n")
    trailer = TRAILER.fullmatch(tail)
    require(marker and trailer and int(trailer[2]) == len(xml), "Invalid signed Sparkle appcast trailer")
    payload = work / "payload.xml"
    payload.write_bytes(xml)
    verify_signature(payload, trailer[1], work, openssl)
    root = ET.fromstring(xml)
    require(root.tag == "rss" and len(root.findall("channel")) == 1, "Expected one RSS channel")
    return root


def git(*arguments):
    return subprocess.check_output(["git", *arguments])


def catalog_tree(element):
    # Ignore formatting whitespace and attribute order when comparing signed catalogs.
    return (element.tag, sorted(element.attrib.items()), (element.text or "").strip(),
            [catalog_tree(child) for child in element])


def historical_catalogs(base_ref):
    require(git("rev-parse", "--is-shallow-repository").strip() == b"false", "Fetch full main history to verify release identities")
    commits = git("log", "--first-parent", "--diff-filter=AM", "--format=%H", base_ref, "--", FEED_PATH)
    for commit in commits.decode().splitlines():
        yield git("show", f"{commit}:{FEED_PATH}")


def historical_rollback(base_ref, candidate, old_items, new_items):
    if not 0 < len(new_items) < len(old_items):
        return False
    if [catalog_tree(x) for x in old_items[-len(new_items):]] != [catalog_tree(x) for x in new_items]:
        return False
    return candidate in historical_catalogs(base_ref)


def download(url, size, target):
    subprocess.run(["curl", "--fail", "--silent", "--show-error", "--location",
                    "--proto", "=https", "--proto-redir", "=https", "--retry", "3",
                    "--connect-timeout", "10", "--max-time", "180", "--max-filesize", str(size),
                    "--output", str(target), url], check=True)


def verify_zip(archive, version, build, minimum_system, work):
    with zipfile.ZipFile(archive) as package:
        names = package.namelist()
        require(len(names) == len(set(names)), "Duplicate ZIP member")
        bundle = "Mindscape.app/Contents/"
        plist = plistlib.loads(package.read(bundle + "Info.plist"))
        for key, expected in {
            "CFBundleIdentifier": "com.youyanping.mindscape", "CFBundleExecutable": "Mindscape",
            "CFBundleShortVersionString": version, "CFBundleVersion": str(build),
            "LSMinimumSystemVersion": minimum_system, "MindscapePackagedStartupCheckVersion": 1,
            "SUPublicEDKey": PUBLIC_KEY, "SUFeedURL": FEED_URL, "SURequireSignedFeed": True,
            "SUVerifyUpdateBeforeExtraction": True,
        }.items():
            require(plist.get(key) == expected, f"Shipped Info.plist disagrees with release contract for {key}")
        for binary in ["MacOS/Mindscape", "Frameworks/Sparkle.framework/Versions/B/Sparkle"]:
            extracted = work / "mach-o"
            extracted.write_bytes(package.read(bundle + binary))
            architectures = subprocess.check_output(["lipo", "-archs", str(extracted)], text=True).split()
            require(set(architectures) == {"arm64", "x86_64"}, f"Expected universal {binary}")


def verify_change(base_ref, feed, output, openssl):
    require(re.fullmatch(r"[0-9a-f]{40}", base_ref), "Use the full trusted base commit SHA")
    require(output.is_dir() and not any(output.iterdir()), "Use an existing empty output directory")
    baseline = git("show", f"{base_ref}:{FEED_PATH}")
    candidate = feed.read_bytes()
    with tempfile.TemporaryDirectory(dir=output) as directory:
        work = Path(directory)
        # DER SubjectPublicKeyInfo prefix for a raw 32-byte Ed25519 public key (RFC 8410).
        (work / "key.der").write_bytes(bytes.fromhex("302a300506032b6570032100") + base64.b64decode(PUBLIC_KEY))
        old = signed_catalog(baseline, work, openssl)
        if baseline == candidate:
            return "Signed appcast unchanged"
        new = signed_catalog(candidate, work, openssl)
        old_items = old.findall("./channel/item")
        new_items = new.findall("./channel/item")
        if historical_rollback(base_ref, candidate, old_items, new_items):
            return "Verified byte-identical historical appcast rollback"

        require(len(new_items) == len(old_items) + 1, "Expected one new release atop the signed base feed")
        item = new_items[0]
        new.find("channel").remove(item)
        require(catalog_tree(new) == catalog_tree(old), "Existing catalog metadata or releases were modified")
        version = item.findtext(SPARKLE + "shortVersionString", "")
        build = int(item.findtext(SPARKLE + "version", "0"))
        require(VERSION.fullmatch(version), "Invalid release version")
        for past in historical_catalogs(base_ref):
            released = signed_catalog(past, work, openssl).findall("./channel/item")
            require(all(build > int(x.findtext(SPARKLE + "version")) for x in released),
                    "Build must exceed every previously published build, including withdrawn builds")
            require(all(version != x.findtext(SPARKLE + "shortVersionString") for x in released),
                    "Release version was previously published")
        preview = "-" in version
        require(item.findtext(SPARKLE + "channel", "") == ("beta" if preview else ""), "Unexpected release channel")
        tag_url = f"{REPOSITORY}/releases/tag/v{version}"
        require(item.findtext("link") == tag_url, "Incorrect release tag link")
        require(len(item.findall("enclosure")) == 1, "Expected one enclosure")
        enclosure = item.find("enclosure")
        url = f"{REPOSITORY}/releases/download/v{version}/Mindscape-{version}.zip"
        require(enclosure.get("url") == url and enclosure.get("type") == "application/octet-stream",
                "Unexpected release archive URL or type")
        size = int(enclosure.get("length", "0"))
        require(size > 0, "Expected a positive ZIP length")
        if not preview:
            return "Signed stable release feed verified; preview smoke does not apply"
        require(build >= 21, "Preview build predates the packaged startup check")
        minimum_system = item.findtext(SPARKLE + "minimumSystemVersion", "")
        require(re.fullmatch(r"[0-9]+(?:\.[0-9]+){1,2}", minimum_system), "Invalid minimum macOS version")
        archive = work / "artifact.zip"
        download(url, size, archive)
        require(archive.stat().st_size == size, "Downloaded ZIP length differs from signed enclosure")
        verify_signature(archive, enclosure.get(SPARKLE + "edSignature", ""), work, openssl)
        verify_zip(archive, version, build, minimum_system, work)
        subprocess.run(["bash", str(Path(__file__).with_name("smoke-test-preview.sh")), str(archive)], check=True)
        archive.replace(output / "Mindscape-preview.zip")
        return f"Verified and smoke-tested published {version} (build {build}), {size} bytes, arm64 and x86_64"


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-ref", required=True, help="Full trusted main commit SHA; fetch main history for rollback verification")
    parser.add_argument("--feed", type=Path, default=Path(FEED_PATH))
    parser.add_argument("--output-dir", required=True, type=Path)
    parser.add_argument("--openssl", default="openssl", help="OpenSSL 3+ executable")
    args = parser.parse_args()
    try:
        print(verify_change(args.base_ref, args.feed, args.output_dir, args.openssl))
    except (KeyError, ValueError, OSError, ET.ParseError, subprocess.SubprocessError, zipfile.BadZipFile) as error:
        raise SystemExit(f"Appcast verification failed: {error}")
