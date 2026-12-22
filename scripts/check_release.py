"""Inspect an existing folio build offline. This does not sign, run or upload it."""

import argparse
import plistlib
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
FIXTURES = ("01-alipay.csv", "02-bank.csv", "03-wechat.xlsx", "04-unionpay.csv", "05-bill.eml")
TEST_MARKERS = (b"FOLIO_TEST_", b"ModelUITestTransport", b"ExampleIMAPStream", b"offline-demo",
                b"demo.sqlite", b"05-bill", b"mailbox.example", b"AgentDemoView", b"agent.demo")
PRIVATE_FILE = {".sqlite", ".sqlite3", ".db", ".foliobackup", ".p12", ".pem", ".xcconfig",
                ".xctest", ".csv", ".tsv", ".xls", ".xlsx", ".zip", ".eml"}


def check(ok, message):
    if not ok:
        raise ValueError(message)


def plist(path):
    with path.open("rb") as stream:
        return plistlib.load(stream)


def inspect(app, debug=False):
    share = app / "PlugIns/FolioShare.appex"
    info, extension = (plist(p / "Info.plist") for p in (app, share))
    group = info.get("FolioAppGroup", "")
    check(group.startswith("group.") and "$" not in group and group == extension.get("FolioAppGroup"),
          "Missing or inconsistent App Group configuration")
    check(extension["CFBundleIdentifier"] == info["CFBundleIdentifier"] + ".share", "Unexpected extension ID")
    check(extension["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.share-services", "Wrong extension")
    for key in ("CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion"):
        check(info[key] == extension[key], f"Targets differ on {key}")
    check(info.get("NSFaceIDUsageDescription"), "Missing Face ID explanation")
    check((app / "Assets.car").is_file() and info.get("CFBundleIcons"), "Missing icon metadata")
    check((app / "Metadata.appintents").is_dir(), "Missing App Intents metadata")

    for target, source in ((app, "folio/Resources"), (share, "ShareExtension")):
        manifest = plist(target / "PrivacyInfo.xcprivacy")
        check(manifest == plist(ROOT / source / "PrivacyInfo.xcprivacy"), f"Stale manifest in {target.name}")
        check(manifest.get("NSPrivacyTracking") is False, f"Check tracking in {target.name}")
        reasons = {r["NSPrivacyAccessedAPIType"]: r["NSPrivacyAccessedAPITypeReasons"]
                   for r in manifest["NSPrivacyAccessedAPITypes"]}
        expected = {"NSPrivacyAccessedAPICategoryFileTimestamp": ["C617.1"]}
        if target == app:
            expected["NSPrivacyAccessedAPICategoryUserDefaults"] = ["CA92.1"]
        check(reasons == expected, f"Review required reasons in {target.name}")
    check(plist(app / "GRDB_GRDB.bundle/PrivacyInfo.xcprivacy").get("NSPrivacyTracking") is False,
          "Review GRDB manifest")

    policy = (app / "PrivacyPolicy.txt").read_text(encoding="utf-8")
    check(policy == (ROOT / "folio/Resources/PrivacyPolicy.txt").read_text(encoding="utf-8"), "Stale policy")
    check(policy.strip() and all("\n" in part for part in policy.strip().split("\n\n")), "Invalid policy sections")
    migrations = ROOT / "folio/Infrastructure/Persistence/Migrations"
    files = sorted(migrations.glob("*.sql"))
    check(files and {p.name for p in files} == {p.name for p in app.glob("*.sql")}, "Check SQL resources")
    for file in files:
        check(file.read_bytes() == (app / file.name).read_bytes(), f"Stale migration {file.name}")

    if debug:
        for name in FIXTURES:
            check((app / name).read_bytes() == (ROOT / "folioTests/Import/Samples" / name).read_bytes(),
                  f"Wrong Debug sample {name}")
        image = app / "folio.debug.dylib"
        if not image.is_file():
            image = app / info["CFBundleExecutable"]
        check(b"FOLIO_TEST_LEDGER" in image.read_bytes(), "Missing Debug isolation switch")
    else:
        check(info["DTPlatformName"] == "iphoneos", "Use an iOS device build for the Release check")
        for path in app.rglob("*"):
            name = path.name.lower()
            check(path.suffix.lower() not in PRIVATE_FILE and not name.startswith(".env")
                  and not name.endswith((".debug.dylib", "-wal", "-shm")), "Unexpected file type in Release")
            if not path.is_file():
                continue
            data = path.read_bytes()
            check(not any(marker in data for marker in TEST_MARKERS), "Test marker found in Release")
            check(not re.search(rb"(?:\bsk-[A-Za-z0-9_-]{24,}|-----BEGIN [A-Z ]*PRIVATE KEY-----)", data),
                  "Possible embedded credential. Inspect the package privately.")

    print(f"{'Debug' if debug else 'Release'} OK: {info['CFBundleShortVersionString']} "
          f"({info['CFBundleVersion']}), {info['DTSDKName']}, iOS {info['MinimumOSVersion']}+, "
          f"{len(files)} migrations, 3 privacy manifests")
    return info, policy


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("release", type=Path, help="Path to the Release folio.app")
    parser.add_argument("--debug", type=Path, help="Optional Debug folio.app to compare")
    parser.add_argument("--submission", action="store_true", help="Fail on a missing URL or draft policy")
    args = parser.parse_args()
    info, policy = inspect(args.release)
    if args.debug:
        other, _ = inspect(args.debug, debug=True)
        for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion"):
            check(info[key] == other[key], f"Debug and Release differ on {key}")

    url = urlsplit(info.get("FolioPrivacyPolicyURL", ""))
    blockers = []
    if not (url.scheme == "https" and url.hostname and url.username is None and url.password is None):
        blockers.append("missing public HTTPS policy URL")
    if "内测稿" in policy:
        blockers.append("policy is a draft")
    if blockers:
        print("Submission pending: " + ", ".join(blockers))
    print("Manually verify the website, disclosures, distribution signatures, entitlements and device behavior.")
    return 1 if blockers and args.submission else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, plistlib.InvalidFileException) as error:
        sys.exit(f"Package check failed: {error}")
