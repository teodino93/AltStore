"""Materialize Classic's Watch dependencies without modifying any git submodule."""

import hashlib
import os
from pathlib import Path
import re
import shutil
from subprocess import check_output, run
import tempfile

ROOT = Path(__file__).resolve().parents[1]
OUT = Path("build/WatchSupport")
PATCHES = Path("WatchSupport/Patches")
TARGETS = ["aarch64-apple-ios", "aarch64-apple-darwin"]


def prepare_source(name, nested, patches):
    source = Path("Dependencies") / name
    output = OUT / name
    revision = check_output(["git", "rev-parse", "HEAD:" + str(source)])
    fingerprint = hashlib.sha256(revision)
    for _, patch in patches:
        fingerprint.update((PATCHES / patch).read_bytes())
    stamp = output / ".watch-source"
    if stamp.exists() and stamp.read_text() == fingerprint.hexdigest():
        return output.resolve()
    if output.exists():
        raise SystemExit(f"Stale generated files. Move {output} aside and rerun.")

    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        stage = Path(tmp).resolve().relative_to(ROOT)
        for subdir in ["", *nested]:
            destination = stage / subdir
            destination.mkdir(parents=True, exist_ok=True)
            with tempfile.TemporaryFile() as archive:
                run(["git", "-C", source / subdir, "archive", "HEAD"], stdout=archive, check=True)
                archive.seek(0)
                run(["tar", "-xf", "-", "-C", destination], stdin=archive, check=True)
        for subdir, patch in patches:
            run(["git", "apply", "--whitespace=nowarn", "--directory", stage / subdir,
                 PATCHES / patch], check=True)
        (stage / stamp.name).write_text(fingerprint.hexdigest())
        stage.rename(output)
    return output.resolve()


def build_idevice(source):
    for target in TARGETS:
        env = os.environ.copy()
        if target == "aarch64-apple-ios":
            sdk = check_output(["xcrun", "--sdk", "iphoneos", "--show-sdk-path"], text=True).strip()
            env["BINDGEN_EXTRA_CLANG_ARGS"] = f"--sysroot={sdk}"
            env["IPHONEOS_DEPLOYMENT_TARGET"] = "17.0"
        run(["cargo", "build", "--locked", "--release", "--target", target, "-p", "idevice-ffi"],
            cwd=source, env=env, check=True)


def package_idevice(source):
    swift = source / "swift"
    manifest = swift / "Package.swift"
    text, count = re.subn(r'url: "https://[^"]+/IDevice\.xcframework\.zip",\s+checksum: "[a-f0-9]+"',
                          'path: "IDevice.xcframework"', manifest.read_text())
    if not count and 'path: "IDevice.xcframework"' not in text:
        raise SystemExit("Unexpected IDevice package manifest")
    headers = swift / "include"
    shutil.copyfile(source / "ffi/idevice.h", headers / "idevice.h")
    args = ["xcodebuild", "-create-xcframework"]
    for target in TARGETS:
        lib = source / "target" / target / "release/libidevice_ffi.a"
        args += ["-library", lib, "-headers", headers]
    with tempfile.TemporaryDirectory(dir=swift) as tmp:
        bundle = swift / "IDevice.xcframework"
        staged = Path(tmp) / bundle.name
        run([*args, "-output", staged], check=True)
        if bundle.exists():
            bundle.rename(Path(tmp) / "old.xcframework")
        staged.rename(bundle)
    manifest.write_text(text)


def prepare_curl():
    # The arm64 members in Classic's fat archive are only 4-byte aligned.
    # Repack the original objects for Apple's current linker.
    archive = ROOT / "Dependencies/libcurl/libcurl.a"
    with tempfile.TemporaryDirectory(dir=OUT) as tmp:
        run(["xcrun", "lipo", archive, "-thin", "arm64", "-output", "curl.a"], cwd=tmp, check=True)
        run(["xcrun", "ar", "-x", "curl.a"], cwd=tmp, check=True)
        objects = sorted(Path(tmp).glob("*.o"))
        run(["xcrun", "libtool", "-static", "-no_warning_for_no_symbols", "-o",
             OUT / "libcurl.a", *objects], check=True)


def main():
    os.chdir(ROOT)
    status = check_output(["git", "submodule", "status", "--recursive",
                           "Dependencies/AltSign", "Dependencies/idevice"], text=True)
    if any(line.startswith(("-", "+", "U")) for line in status.splitlines()):
        raise SystemExit("Run git submodule update --init --recursive before preparing Watch support.")
    OUT.mkdir(parents=True, exist_ok=True)
    prepare_curl()
    ldid = "Dependencies/ldid"
    prepare_source("AltSign", [ldid, ldid + "/libplist", "Dependencies/OpenSSL"], [
        ("", "AltSign-companion.patch"),
        ("", "AltSign-watchos-devices.patch"),
        (ldid, "ldid-companion.patch"),
        (ldid, "ldid-arm64_32.patch"),
    ])
    idevice = prepare_source("idevice", [], [
        ("", "idevice-1-watch-install.patch"),
        ("", "idevice-2-wireguard.patch"),
    ])
    reflector = ROOT / "WatchSupport/wireguard.rs"
    destination = idevice / "ffi/src/wireguard.rs"
    if not destination.exists() or destination.read_bytes() != reflector.read_bytes():
        shutil.copyfile(reflector, destination)
    build_idevice(idevice)
    package_idevice(idevice)


if __name__ == "__main__":
    main()
