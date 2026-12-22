"""Inspect an existing folio build offline. This does not sign, run or upload it."""

import argparse
import hashlib
import ipaddress
import json
import plistlib
import re
import sys
from pathlib import Path
from urllib.parse import urlsplit

ROOT = Path(__file__).resolve().parents[1]
REQUIRED_INTENTS = {"AvailableFundsIntent", "OpenInboxIntent", "QuickEntryIntent", "ReceiveBillsIntent",
                    "ReceivePaymentNoticeIntent", "SpokenExpenseIntent"}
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


def check_executable(target, info, kind):
    name = info.get("CFBundleExecutable")
    check(info.get("CFBundlePackageType") == kind and name and Path(name).name == name,
          f"Invalid executable metadata in {kind}")
    path = target / name
    check(path.is_file() and path.stat().st_size >= 32 and path.stat().st_mode & 0o111,
          f"Missing or empty executable in {kind}")
    with path.open("rb") as stream:
        check(stream.read(4) in (b"\xcf\xfa\xed\xfe", b"\xca\xfe\xba\xbe", b"\xca\xfe\xba\xbf"),
              f"Expected a Mach-O executable in {kind}")


def policy_url_valid(value):
    """Reject obvious local and placeholder URLs. Reachability still needs a manual check."""
    if not isinstance(value, str) or re.search(r"[\s\\$\x00-\x1f]", value):
        return False
    try:
        url = urlsplit(value)
        if url.scheme != "https" or not url.hostname or url.username is not None or url.port == 0:
            return False
        host = url.hostname.rstrip(".").encode("idna").decode("ascii")
    except ValueError:
        return False
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        reserved = ("localhost", "local", "test", "invalid", "example", "example.com", "example.net", "example.org")
        return ("." in host and not host.rsplit(".", 1)[-1].isdigit()
                and not any(host == item or host.endswith("." + item) for item in reserved)
                and all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label) for label in host.split(".")))
    return address.is_global and not address.is_multicast


def inspect(app, debug=False):
    check(not any(p.is_symlink() for p in app.rglob("*")), "Unexpected link inside app bundle")
    share = app / "PlugIns/FolioShare.appex"
    info, extension = (plist(p / "Info.plist") for p in (app, share))
    check_executable(app, info, "APPL")
    check_executable(share, extension, "XPC!")
    group = info.get("FolioAppGroup", "")
    check(group.startswith("group.") and "$" not in group and group == extension.get("FolioAppGroup"),
          "Missing or inconsistent App Group configuration")
    check(extension["CFBundleIdentifier"] == info["CFBundleIdentifier"] + ".share", "Unexpected extension ID")
    check(extension["NSExtension"]["NSExtensionPointIdentifier"] == "com.apple.share-services", "Wrong extension")
    for key in ("CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion", "DTPlatformName", "DTSDKName"):
        check(info[key] == extension[key], f"Targets differ on {key}")
    for key in ("CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion"):
        check(re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", info[key]), f"Invalid {key}")
    check(re.fullmatch(r"iphone(?:os|simulator)[0-9]+(?:\.[0-9]+){0,2}", info["DTSDKName"]), "Invalid SDK name")
    check("fetch" in info.get("UIBackgroundModes", [])
          and "com.thornboo.folio.mail.refresh" in info.get("BGTaskSchedulerPermittedIdentifiers", []),
          "Missing mail refresh configuration")
    check(info.get("NSFaceIDUsageDescription"), "Missing Face ID explanation")
    check((app / "Assets.car").is_file() and info.get("CFBundleIcons"), "Missing icon metadata")
    intents = app / "Metadata.appintents/extract.actionsdata"
    check(intents.is_file() and intents.stat().st_size > 0, "Missing App Intents metadata")
    # The current SDK emits an action dictionary. Revisit this check if its export format changes.
    actions = json.loads(intents.read_bytes()).get("actions")
    check(isinstance(actions, dict) and REQUIRED_INTENTS.issubset(actions), "Check the six folio shortcut actions")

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

    fingerprint = hashlib.sha256()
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
        for path in sorted(app.rglob("*")):
            name = path.name.lower()
            check(path.suffix.lower() not in PRIVATE_FILE and not name.startswith(".env")
                  and not name.endswith((".debug.dylib", "-wal", "-shm")), "Unexpected file type in Release")
            if not path.is_file():
                continue
            data = path.read_bytes()
            fingerprint.update(path.relative_to(app).as_posix().encode("utf-8") + b"\0")
            fingerprint.update(hashlib.sha256(data).digest())
            check(not any(marker in data for marker in TEST_MARKERS), "Test marker found in Release")
            check(not re.search(rb"(?:\bsk-[A-Za-z0-9_-]{24,}|-----BEGIN [A-Z ]*PRIVATE KEY-----)", data),
                  "Possible embedded credential. Inspect the package privately.")

    print(f"{'Debug' if debug else 'Release'} OK: {info['CFBundleShortVersionString']} "
          f"({info['CFBundleVersion']}), {info['DTSDKName']}, iOS {info['MinimumOSVersion']}+, "
          f"{len(files)} migrations, 3 privacy manifests, {len(REQUIRED_INTENTS)} required shortcuts")
    return info, policy, fingerprint.hexdigest() if not debug else None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("release", type=Path, help="Path to the Release folio.app")
    parser.add_argument("--debug", type=Path, help="Optional Debug folio.app to compare")
    parser.add_argument("--report", type=Path, help="Save a local JSON summary to a new file")
    parser.add_argument("--submission", action="store_true", help="Fail on a missing URL or draft policy")
    args = parser.parse_args()
    if args.report:
        for bundle in (args.release, args.debug):
            if bundle:
                check(bundle.resolve() not in args.report.resolve().parents, "Keep the report outside the app")
    info, policy, digest = inspect(args.release)
    if args.debug:
        other, _, _ = inspect(args.debug, debug=True)
        for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion", "MinimumOSVersion",
                    "FolioAppGroup"):
            check(info[key] == other[key], f"Debug and Release differ on {key}")

    blockers = []
    if not policy_url_valid(info.get("FolioPrivacyPolicyURL", "")):
        blockers.append("missing public HTTPS policy URL")
    if "内测稿" in policy:
        blockers.append("policy is a draft")
    if blockers:
        print("Submission pending: " + ", ".join(blockers))
    if args.report:
        report = {
            "version": info["CFBundleShortVersionString"], "build": info["CFBundleVersion"],
            "minimum_ios": info["MinimumOSVersion"], "sdk": info["DTSDKName"],
            "bundle_content_sha256": digest, "packaging": "passed",
            "debug_compared": args.debug is not None, "migrations": len(list(args.release.glob("*.sql"))),
            "privacy_manifests_checked": 3, "submission_blockers": blockers,
            "not_checked": ["public website", "store disclosures", "signatures and entitlements",
                            "physical device", "real statements", "external services"],
        }
        with args.report.open("x", encoding="utf-8") as output:
            json.dump(report, output, indent=2)
            output.write("\n")
    print("Manually verify the website, disclosures, distribution signatures, entitlements and device behavior.")
    return 1 if blockers and args.submission else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError, AttributeError, plistlib.InvalidFileException) as error:
        sys.exit(f"Package check failed: {error}")
