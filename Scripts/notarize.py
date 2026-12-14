"""Create a SwiftPM app archive and use the signed-in Xcode team for Developer ID."""

import datetime
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import time


def team_id():
    team = os.environ.get("DEVELOPMENT_TEAM")
    if not team:
        identities = subprocess.check_output(
            ["security", "find-identity", "-v", "-p", "codesigning"], text=True
        )
        teams = set(re.findall(
            r'"(?:Apple Distribution|Developer ID Application): .*? \(([A-Z0-9]{10})\)"',
            identities,
        ))
        if len(teams) == 1:
            team = teams.pop()
    if not team or not re.fullmatch(r"[A-Z0-9]{10}", team):
        sys.exit("Set DEVELOPMENT_TEAM to the ten-character team ID from Apple Developer.")
    return team


def submit(app, team, archive):
    # Xcode signs the app with Developer ID during export. The archive itself
    # has a local signature so that Xcode can read the hardened runtime options.
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    properties = {key: info[key] for key in (
        "CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"
    )}
    properties.update(ApplicationPath="Applications/OpenSkyDive.app",
                      Architectures=["arm64", "x86_64"], SigningIdentity="-", Team=team)
    archive.mkdir(parents=True)
    shutil.copytree(app, archive / "Products" / properties["ApplicationPath"])
    (archive / "Info.plist").write_bytes(plistlib.dumps(dict(
        ArchiveVersion=2, Name="OpenSkyDive", SchemeName="OpenSkyDive",
        CreationDate=datetime.datetime.now(datetime.timezone.utc).replace(tzinfo=None),
        ApplicationProperties=properties,
    )))
    options = archive.parent / "ExportOptions.plist"
    options.write_bytes(plistlib.dumps(dict(
        method="developer-id", teamID=team, signingStyle="automatic", destination="upload"
    )))
    subprocess.run([
        "xcodebuild", "-exportArchive", "-archivePath", archive,
        "-exportPath", archive.parent / "upload", "-exportOptionsPlist", options,
        "-allowProvisioningUpdates",
    ], check=True)


def export(archive, destination):
    # Preserve the archive and submission if interrupted or Apple takes longer
    # than usual. Never automatically retry the upload.
    interval = 30
    while True:
        result = subprocess.run([
            "xcodebuild", "-exportNotarizedApp", "-archivePath", archive,
            "-exportPath", destination,
        ], stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        if result.returncode == 0:
            return
        if "is processing and not ready for distribution" not in result.stdout:
            sys.exit(result.stdout)
        print(f"Apple is processing the app. Rechecking in {interval} seconds.", flush=True)
        time.sleep(interval)
        interval = min(interval * 2, 300)


def main(app, destination):
    team = team_id()
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    version = info["CFBundleShortVersionString"] + "-" + info["CFBundleVersion"]
    if not re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+-[0-9]+", version):
        sys.exit("Invalid application version or build number.")
    archive = Path.cwd() / ".build/notary" / version / "OpenSkyDive.xcarchive"
    if archive.exists():
        if not (archive / "Info.plist").is_file():
            sys.exit(f"Archive creation was interrupted. Inspect {archive} before retrying.")
        metadata = plistlib.loads((archive / "Info.plist").read_bytes())
        if metadata["ApplicationProperties"]["Team"] != team:
            sys.exit("Existing archive belongs to another team.")
        previous = archive / "Products/Applications/OpenSkyDive.app"
        if subprocess.run(["diff", "-qr", previous, app]).returncode != 0:
            sys.exit("This build number already has a different archive. Check the build number.")
        uploads = metadata.get("Distributions", [])
        if not uploads or uploads[-1].get("uploadEvent", {}).get("state") != "success":
            sys.exit(f"Check the incomplete upload in {archive} before trying again.")
        print(f"Resuming {archive}", flush=True)
    else:
        submit(app, team, archive)
    export(archive, destination)
    signed = destination / "OpenSkyDive.app"
    requirement = (
        f'anchor apple generic and certificate leaf[subject.OU] = "{team}" '
        'and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
    )
    subprocess.run(["codesign", "--verify", "--strict", "--all-architectures",
                    "-R=" + requirement, signed], check=True)
    subprocess.run(["xcrun", "stapler", "validate", signed], check=True)


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
