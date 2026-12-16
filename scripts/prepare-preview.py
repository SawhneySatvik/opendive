#!/usr/bin/env python3
"""Build an ad hoc Apple silicon preview, verify it and stage the download site locally."""
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build"


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def inputs():
    paths = [Path("Package.swift"), Path("LICENSE"), Path("scripts/build-app.sh"), Path("scripts/make-icon.swift")]
    for directory in ("OpenDiveCore", "OpenDiveMac", "OpenDiveApp"):
        paths.extend((Path("Sources") / directory).rglob("*.swift"))
    paths.extend([Path("Resources/Info.plist"), Path("Resources/OpenDive.entitlements")])
    hashes = {str(path): digest(path) for path in paths}
    return hashlib.sha256(json.dumps(hashes, sort_keys=True).encode()).hexdigest()


def require(condition, reason):
    if not condition:
        raise SystemExit(reason)


def verify(archive, temp):
    expected = {"Info.plist", "MacOS/OpenDive", "Resources/LICENSE", "Resources/OpenDive.icns",
                "_CodeSignature/CodeResources"}
    prefix = "OpenDive.app/Contents/"
    allowed = {prefix + path for path in expected}
    allowed.update(["OpenDive.app/", prefix, prefix + "MacOS/", prefix + "Resources/", prefix + "_CodeSignature/"])
    with zipfile.ZipFile(archive) as bundle:
        require(len(bundle.namelist()) == len(allowed) and set(bundle.namelist()) == allowed,
                "Unexpected archive contents")
        for entry in bundle.infolist():
            require(not stat.S_ISLNK(entry.external_attr >> 16), "Unexpected symlink")
        require(bundle.testzip() is None, "Corrupt archive")
    subprocess.run(["ditto", "-x", "-k", archive, temp], check=True)
    app = temp / "OpenDive.app"
    contents = app / "Contents"
    binary = contents / "MacOS/OpenDive"
    subprocess.run(["codesign", "--verify", "--strict", app], check=True)
    signature = subprocess.run(["codesign", "-dv", app], check=True, capture_output=True).stderr
    require(b"Signature=adhoc" in signature and b"runtime" in signature, "Expecting an ad hoc hardened app")
    require(subprocess.check_output(["lipo", "-archs", binary]).strip() == b"arm64", "Requires Apple silicon")
    require(b"/Users/" not in binary.read_bytes(), "Local build path present")
    entitlements = subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", app],
                                          stderr=subprocess.DEVNULL)
    require(plistlib.loads(entitlements) == plistlib.loads(Path("Resources/OpenDive.entitlements").read_bytes()),
            "Entitlements differ")
    require(digest(contents / "Resources/LICENSE") == digest(Path("LICENSE")), "License differs")
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    require(info == plistlib.loads(Path("Resources/Info.plist").read_bytes()), "Bundle metadata differs")
    require((contents / "Resources" / info["CFBundleIconFile"]).read_bytes().startswith(b"icns"), "Missing icon")
    environment = {k: v for k, v in os.environ.items() if k in ("PATH", "HOME", "TMPDIR", "LANG")}
    environment["OPENDIVE_HOME"] = str(temp / "empty-home")
    subprocess.run([binary, "--snapshot=" + str(temp / "offscreen"), "--check-practice"],
                   env=environment, check=True, timeout=45)
    return info


def main():
    os.chdir(ROOT)
    BUILD.mkdir(exist_ok=True)
    build_hash = inputs()
    with tempfile.TemporaryDirectory(dir=BUILD) as scratch:
        temp = Path(scratch)
        env = dict(os.environ, OPENDIVE_SIGN_IDENTITY="-", OPENDIVE_HOME=str(temp / "builder-home"))
        subprocess.run(["scripts/build-app.sh", "release"], env=env, check=True)
        subprocess.run(["scripts/package-zip.sh", "--preview"], env=env, check=True)
        original = BUILD / "OpenDive-macOS.zip"
        info = verify(original, temp)
        require(inputs() == build_hash, "Source changed during packaging")
        version = info["CFBundleShortVersionString"] + "-preview." + info["CFBundleVersion"]
        require(re.fullmatch(r"\d+\.\d+\.\d+-preview\.\d+", version), "Bad version")
        dest = BUILD / "preview" / version
        dest.mkdir(parents=True, exist_ok=True)
        zip_path = dest / f"OpenDive-{version}-macos-arm64.zip"
        shutil.copyfile(original, zip_path)
        sha = digest(zip_path)
        zip_path.with_suffix(".zip.sha256").write_text(f"{sha}  {zip_path.name}\n")
        manifest = dict(version=version, arch="arm64", minimumOS=info["LSMinimumSystemVersion"],
                        identifier=info["CFBundleIdentifier"], sha256=sha, buildInputsSHA256=build_hash,
                        signing="ad hoc", notarized=False, archive=zip_path.name)
        (dest / "manifest.json").write_text(json.dumps(manifest, indent=2, sort_keys=True) + "\n")
        notes = Path("Resources/preview.md.in").read_text()
        for name, value in (("VERSION", version), ("ARCHIVE", zip_path.name), ("SHA256", sha)):
            notes = notes.replace("@" + name + "@", value)
        (dest / "release.md").write_text(notes)
        subprocess.run([sys.executable, "scripts/build-site.py", "--preview-archive", zip_path], check=True)
        subprocess.run([sys.executable, "scripts/check-site.py", "--preview"], check=True)
        print(f"Preview ready in {dest.relative_to(ROOT)}. No artifacts uploaded.")


if __name__ == "__main__":
    main()
