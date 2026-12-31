#!/usr/bin/env python3
"""Build the ART boot images for LumiROM's patched framework.jar.

LumiROM recompiles framework.jar/knoxsdk.jar with apktool, so the stock
boot-framework.art/.oat/.vdex shipped by Samsung are stale and removed by
scripts/ci/framework.sh. Without them ART has no precompiled framework classes
and falls back to interpretation/JIT, which makes SystemUI and app UI slower.

This script runs the same profman + dex2oat commands as the framework AOT
fix, but on the build host: the base image's own ART tools are executed under
qemu-user inside a bubblewrap namespace with the firmware's exact
BOOTCLASSPATH/DEX2OATBOOTCLASSPATH. The resulting boot image sets are
installed into system/framework/arm64 and system/framework/arm before the
system image is built, and dalvik.vm.boot-image points zygote at them.
"""

from __future__ import annotations

import argparse
import hashlib
import os
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile
from pathlib import Path

LOG_PREFIX = "[framework-aot]"
FULL_APEX_MODULES = {
    "com.android.art",
    "com.android.runtime",
    "com.android.i18n",
    "com.android.os.statsd",
}
REQUIRED_OUTPUTS = (
    "boot.art",
    "boot.oat",
    "boot-framework.art",
    "boot-framework.oat",
    "boot-framework.vdex",
    "boot-framework-adservices.art",
    "boot-framework-adservices.oat",
    "boot-framework-adservices.vdex",
)


def log(message: str) -> None:
    print(f"{LOG_PREFIX} {message}", flush=True)


def die(message: str) -> None:
    print(f"{LOG_PREFIX} ERROR: {message}", file=sys.stderr, flush=True)
    raise SystemExit(1)


def read_varint(data: bytes, pos: int) -> tuple[int, int]:
    value = 0
    shift = 0
    while True:
        if pos >= len(data):
            raise ValueError("truncated varint")
        byte = data[pos]
        pos += 1
        value |= (byte & 0x7F) << shift
        if not byte & 0x80:
            return value, pos
        shift += 7


def parse_package_name(manifest_pb: bytes) -> str | None:
    """Extract field 1 (package_name) from an ApexManifest protobuf."""
    try:
        key, pos = read_varint(manifest_pb, 0)
        field, wire = key >> 3, key & 7
        if field != 1 or wire != 2:
            return None
        length, pos = read_varint(manifest_pb, pos)
        return manifest_pb[pos:pos + length].decode("utf-8", "replace")
    except (ValueError, IndexError):
        return None


def parse_classpath_pb(data: bytes) -> list[str]:
    """Extract ordered, unique boot classpath paths from bootclasspath.pb."""
    paths: list[str] = []
    seen: set[str] = set()
    pos = 0
    while pos < len(data):
        key, pos = read_varint(data, pos)
        field, wire = key >> 3, key & 7
        if wire != 2:
            break
        length, pos = read_varint(data, pos)
        entry = data[pos:pos + length]
        pos += length
        if field != 1:
            continue
        inner = 0
        path = None
        while inner < len(entry):
            ikey, inner = read_varint(entry, inner)
            ifield, iwire = ikey >> 3, ikey & 7
            if iwire == 2:
                ilen, inner = read_varint(entry, inner)
                value = entry[inner:inner + ilen]
                inner += ilen
                if ifield == 1:
                    path = value.decode("utf-8", "replace")
            elif iwire == 0:
                _, inner = read_varint(entry, inner)
            else:
                break
        if path and path not in seen:
            seen.add(path)
            paths.append(path)
    return paths


def find_tool(name: str, env_name: str | None = None, *alt_names: str) -> str:
    if env_name and os.environ.get(env_name):
        candidate = os.environ[env_name]
        if os.path.isfile(candidate) and os.access(candidate, os.X_OK):
            return candidate
        die(f"{env_name}={candidate} is not executable")
    # Ubuntu 26.04 ships the static qemu-user binaries without the -static
    # suffix (qemu-aarch64 instead of qemu-aarch64-static), so accept both.
    for candidate_name in (name, *alt_names):
        found = shutil.which(candidate_name)
        if found:
            return found
    die(
        f"{name} not found; install qemu-user / bubblewrap "
        "(scripts/utils/install_packages.sh does this automatically)"
    )


def debugfs_cat(image: Path, guest_path: str) -> bytes:
    proc = subprocess.run(
        ["debugfs", "-R", f"cat {guest_path}", str(image)],
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
    )
    if proc.returncode != 0:
        return b""
    return proc.stdout


def extract_apex_payload(apex_path: Path, tmp_dir: Path) -> Path:
    """Write apex_payload.img from an .apex/.capex to a temp file."""
    payload = tmp_dir / "apex_payload.img"
    original = tmp_dir / "original_apex"
    with zipfile.ZipFile(apex_path) as outer:
        names = set(outer.namelist())
        if "original_apex" in names:
            with outer.open("original_apex") as src, open(original, "wb") as dst:
                shutil.copyfileobj(src, dst)
            with zipfile.ZipFile(original) as inner:
                with inner.open("apex_payload.img") as src, open(payload, "wb") as dst:
                    shutil.copyfileobj(src, dst)
        elif "apex_payload.img" in names:
            with outer.open("apex_payload.img") as src, open(payload, "wb") as dst:
                shutil.copyfileobj(src, dst)
        else:
            raise RuntimeError(f"no apex_payload.img in {apex_path}")
    return payload


def write_file(path: Path, data: bytes) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(path, "wb") as f:
        f.write(data)


def extract_apexes(
    apex_dir: Path,
    qapex: Path,
    tmp_dir: Path,
) -> dict[str, list[str]]:
    """Extract minimal or full APEX trees needed to run linkerconfig/dex2oat."""
    module_classpaths: dict[str, list[str]] = {}
    apex_files = sorted(
        list(apex_dir.glob("*.apex")) + list(apex_dir.glob("*.capex"))
    )
    if not apex_files:
        die(f"no apex files found in {apex_dir}")

    for apex_path in apex_files:
        with zipfile.ZipFile(apex_path) as z:
            outer_manifest = z.read("apex_manifest.pb")
        pkg = parse_package_name(outer_manifest)
        if not pkg:
            log(f"skipping {apex_path.name}: could not read apex_manifest.pb")
            continue

        try:
            payload = extract_apex_payload(apex_path, tmp_dir)
        except Exception as exc:
            log(f"skipping {apex_path.name}: {exc}")
            continue

        try:
            manifest = debugfs_cat(payload, "/apex_manifest.pb") or outer_manifest
            classpath_pb = debugfs_cat(payload, "/etc/classpaths/bootclasspath.pb")
            classpaths = parse_classpath_pb(classpath_pb) if classpath_pb else []

            if pkg not in FULL_APEX_MODULES and not classpaths:
                continue

            dest = qapex / pkg
            dest.mkdir(parents=True, exist_ok=True)
            write_file(dest / "apex_manifest.pb", manifest)
            if classpath_pb:
                write_file(dest / "etc/classpaths/bootclasspath.pb", classpath_pb)
                module_classpaths[pkg] = classpaths

            linker_config = debugfs_cat(payload, "/etc/linker.config.pb")
            if linker_config:
                write_file(dest / "etc/linker.config.pb", linker_config)

            if pkg in FULL_APEX_MODULES:
                log(f"extracting {pkg} (full apex)")
                dest.mkdir(parents=True, exist_ok=True)
                subprocess.run(
                    ["debugfs", "-R", f"rdump / {dest}", str(payload)],
                    stdout=subprocess.DEVNULL,
                    stderr=subprocess.DEVNULL,
                )
            else:
                for path in classpaths:
                    prefix = f"/apex/{pkg}/"
                    if not path.startswith(prefix):
                        continue
                    rel = path[len(prefix):]
                    data = debugfs_cat(payload, "/" + rel)
                    if not data:
                        die(f"could not extract {path} from {apex_path.name}")
                    write_file(dest / rel, data)
        finally:
            try:
                payload.unlink()
            except OSError:
                pass
            try:
                (tmp_dir / "original_apex").unlink()
            except OSError:
                pass

    if "com.android.art" not in module_classpaths:
        die("com.android.art bootclasspath.pb was not extracted")

    for required, check in (
        (qapex / "com.android.art" / "bin" / "profman", "profman"),
        (qapex / "com.android.art" / "bin" / "dex2oat64", "dex2oat64"),
        (qapex / "com.android.art" / "bin" / "dex2oat32", "dex2oat32"),
        (qapex / "com.android.runtime" / "bin" / "linker64", "linker64"),
        (qapex / "com.android.runtime" / "bin" / "linker", "linker"),
        (qapex / "com.android.os.statsd" / "lib64" / "libstatspull.so", "libstatspull.so"),
    ):
        if not required.is_file():
            die(f"required APEX file missing after extraction: {check}")

    return module_classpaths


def write_apex_info_list(qapex: Path) -> None:
    modules = sorted(
        p.name for p in qapex.iterdir() if p.is_dir() and (p / "apex_manifest.pb").is_file()
    )
    lines = [
        '<?xml version="1.0" encoding="utf-8"?>',
        "<apex-info-list>",
    ]
    for module in modules:
        lines.append(
            f'<apex-info moduleName="{module}" modulePath="/apex/{module}" '
            f'preinstalledModulePath="/apex/{module}" versionCode="1" versionName="" '
            'isFactory="true" isActive="true" lastUpdateMillis="0" '
            'provideSharedApexLibs="false" partition="SYSTEM">'
        )
        lines.append("</apex-info>")
    lines.append("</apex-info-list>")
    (qapex / "apex-info-list.xml").write_text("\n".join(lines) + "\n")


def build_classpath(
    system_dir: Path,
    system_ext_dir: Path | None,
    qapex: Path,
    module_classpaths: dict[str, list[str]],
) -> tuple[list[str], list[str]]:
    system_pb = system_dir / "etc" / "classpaths" / "bootclasspath.pb"
    if not system_pb.is_file():
        die(f"missing {system_pb}")
    system_paths = parse_classpath_pb(system_pb.read_bytes())

    art_paths = module_classpaths["com.android.art"]
    dcp: list[str] = []
    seen_dcp: set[str] = set()
    for path in art_paths + system_paths:
        if path not in seen_dcp:
            seen_dcp.add(path)
            dcp.append(path)

    bcp: list[str] = []
    seen_bcp: set[str] = set()

    def add_all(paths: list[str]) -> None:
        for path in paths:
            if path not in seen_bcp:
                seen_bcp.add(path)
                bcp.append(path)

    add_all(art_paths)
    add_all(system_paths)
    for module in sorted(module_classpaths):
        if module == "com.android.art":
            continue
        add_all(module_classpaths[module])

    for path in bcp:
        if path.startswith("/system/"):
            file_path = system_dir / path[len("/system/"):]
        elif path.startswith("/system_ext/"):
            if system_ext_dir is None:
                die(f"no /system_ext directory for {path}")
            file_path = system_ext_dir / path[len("/system_ext/"):]
        elif path.startswith("/apex/"):
            file_path = qapex / path[len("/apex/"):]
        else:
            die(f"unexpected boot classpath entry: {path}")
        if not file_path.is_file():
            die(f"boot classpath entry missing: {path} ({file_path})")

    log(f"classpath: {len(bcp)} boot jars, {len(dcp)} dex2oat jars")
    return bcp, dcp


def detect_isa_variant(firm_dir: Path, arch: str = "arm64") -> str:
    key = f"dalvik.vm.isa.{arch}.variant="
    for prop in (firm_dir / "vendor" / "build.prop", firm_dir / "system" / "system" / "build.prop"):
        if not prop.is_file():
            continue
        for line in prop.read_text(errors="replace").splitlines():
            if line.startswith(key):
                value = line.split("=", 1)[1].strip()
                if re.fullmatch(r"[A-Za-z0-9_-]+", value):
                    return value
    return "cortex-a53"


def run_checked(cmd: list[str], desc: str) -> None:
    try:
        subprocess.run(cmd, check=True)
    except subprocess.CalledProcessError as exc:
        die(f"{desc} failed with exit code {exc.returncode}")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--firm-dir", required=True, help="Extracted firmware directory (FIRM_DIR)")
    parser.add_argument("--work-dir", help="Directory for temporary build files")
    args = parser.parse_args()

    firm_dir = Path(args.firm_dir).resolve()
    system_dir = firm_dir / "system" / "system"
    system_ext_dir = firm_dir / "system" / "system_ext"
    if not system_ext_dir.is_dir():
        alt = firm_dir / "system_ext"
        system_ext_dir = alt if alt.is_dir() else None

    apex_dir = system_dir / "apex"
    framework_dir = system_dir / "framework"
    if not framework_dir.is_dir():
        die(f"framework directory not found: {framework_dir}")
    if not apex_dir.is_dir():
        die(f"apex directory not found: {apex_dir}")

    qemu = find_tool("qemu-aarch64-static", "QEMU_AARCH64_STATIC", "qemu-aarch64")
    qemu_arm = find_tool("qemu-arm-static", "QEMU_ARM_STATIC", "qemu-arm")
    bwrap = find_tool("bwrap", "BWRAP")
    if not shutil.which("debugfs"):
        die("debugfs not found; install e2fsprogs")

    work_parent = Path(args.work_dir) if args.work_dir else Path(tempfile.gettempdir())
    work_parent.mkdir(parents=True, exist_ok=True)

    with tempfile.TemporaryDirectory(prefix="framework-aot-", dir=str(work_parent)) as tmp:
        work = Path(tmp)
        qroot = work / "root"
        qapex = qroot / "apex"
        qwork = qroot / "work"
        for directory in (
            qroot / "usr",
            qroot / "lib",
            qroot / "lib64",
            qroot / "etc",
            qroot / "bin",
            qroot / "proc",
            qroot / "dev",
            qroot / "tmp",
            qroot / "system",
            qroot / "system_ext",
            qroot / "linkerconfig",
            qroot / "data" / "system" / "environ",
            qapex,
            qwork,
        ):
            directory.mkdir(parents=True, exist_ok=True)
        (qroot / "qemu-aarch64-static").touch()
        (qroot / "qemu-arm-static").touch()

        log("extracting APEX jars and ART tools...")
        module_classpaths = extract_apexes(apex_dir, qapex, work)
        write_apex_info_list(qapex)

        bcp, dcp = build_classpath(system_dir, system_ext_dir, qapex, module_classpaths)
        classpath_file = qroot / "data" / "system" / "environ" / "classpath"
        classpath_file.write_text(
            f"export BOOTCLASSPATH {':'.join(bcp)}\n"
            f"export DEX2OATBOOTCLASSPATH {':'.join(dcp)}\n"
        )

        variant64 = detect_isa_variant(firm_dir, "arm64")
        variant32 = detect_isa_variant(firm_dir, "arm")
        log(f"using ISA variants: arm64={variant64}, arm={variant32}")

        run_script = qwork / "run_build.sh"
        run_script.write_text(
            f"""#!/usr/bin/env bash
set -u
export PATH=/usr/bin:/bin
Q64=/qemu-aarch64-static
Q32=/qemu-arm-static
ART=/apex/com.android.art/bin
out=/work/out
w=$out/work
F=/data/system/environ/classpath
BCP=$(sed -n 's/^export BOOTCLASSPATH //p' "$F")
DCP=$(sed -n 's/^export DEX2OATBOOTCLASSPATH //p' "$F")
[ -n "$BCP" ] && [ -n "$DCP" ] || {{ echo "no classpath"; exit 1; }}
rm -rf "$out"; mkdir -p "$out/arm64" "$out/arm" "$w/arm64" "$w/arm"
x=""; y=""; a=""
for j in $(echo "$BCP" | tr ':' ' '); do
  case ":$DCP:" in
    *":$j:"*) y="$y --dex-file=$j --dex-location=$j"; a="$a --apk=$j --dex-location=$j" ;;
    *) x="$x --dex-file=$j --dex-location=$j" ;;
  esac
done
grep -E '^[a-zA-Z]' /system/etc/preloaded-classes | sed 's/\\./\\//g; s/^/L/; s/$/;/' > "$w/classes.txt"
echo "profman: generating boot profile"
nice -n 10 $Q64 $ART/profman --create-profile-from="$w/classes.txt" $a --reference-profile-file="$w/boot.prof" --output-profile-type=boot > "$w/profman.log" 2>&1 || {{ echo "profman failed"; tail -n 20 "$w/profman.log"; exit 1; }}
build_arch() {{
  local arch=$1 q=$2 compiler=$3 isa=$4 v=$5 base=$6
  local c="--instruction-set=$isa --instruction-set-variant=${{v:-generic}} --instruction-set-features=default --android-root=out/empty --compiler-filter=speed --profile-file=$w/boot.prof --generate-mini-debug-info --no-watch-dog -j6 --runtime-arg -Xms64m --runtime-arg -Xmx512m"
  echo "dex2oat: building $arch primary boot images"
  nice -n 10 $q $ART/$compiler $c $y --image="$out/$arch/boot.art" --oat-file="$out/$arch/boot.oat" --oat-location=/system/framework/$arch/boot.oat --base=$base --runtime-arg -Xbootclasspath:$DCP --runtime-arg -Xbootclasspath-locations:$DCP > "$w/primary-$arch.log" 2>&1 || {{ rc=$?; echo "$arch primary dex2oat failed rc=$rc"; cat "$w/primary-$arch.log"; exit 1; }}
  echo "dex2oat: building $arch extension boot images"
  nice -n 10 $q $ART/$compiler $c --boot-image="$out/boot.art" $x --single-image --image="$w/$arch/boot.art" --oat-file="$w/$arch/boot.oat" --oat-location=/system/framework/$arch/boot.oat --runtime-arg -Xbootclasspath:$BCP --runtime-arg -Xbootclasspath-locations:$BCP > "$w/ext-$arch.log" 2>&1 || {{ rc=$?; echo "$arch extension dex2oat failed rc=$rc"; cat "$w/ext-$arch.log"; exit 1; }}
  mv "$w"/$arch/* "$out/$arch/"
  [ -s "$out/$arch/boot-framework.oat" ] && [ -s "$out/$arch/boot-framework-adservices.oat" ] || {{ echo "$arch boot images missing"; exit 1; }}
}}
build_arch arm64 $Q64 dex2oat64 arm64 {variant64} 0x70000000
build_arch arm $Q32 dex2oat32 arm {variant32} 0x70000000
rm -rf "$out/work"
echo "ART boot images built"
""",
            encoding="utf-8",
        )

        qemu_inside = "/qemu-aarch64-static"
        base_bwrap = [
            bwrap,
            "--bind", str(qroot), "/",
            "--ro-bind", "/usr", "/usr",
            "--ro-bind", "/lib", "/lib",
            "--ro-bind", "/lib64", "/lib64",
            "--ro-bind", "/etc", "/etc",
            "--ro-bind", str(system_dir), "/system",
            "--ro-bind", str(system_ext_dir) if system_ext_dir else str(qroot / "system_ext"), "/system_ext",
            "--ro-bind", qemu, qemu_inside,
            "--ro-bind", qemu_arm, "/qemu-arm-static",
            "--proc", "/proc",
            "--dev", "/dev",
            "--chdir", "/",
        ]

        # Linker configuration for the Android binaries we are about to run.
        linker_out = qwork / "linkerconfig"
        linker_out.mkdir(parents=True, exist_ok=True)
        log("generating linker configuration...")
        run_checked(
            base_bwrap + [
                qemu_inside,
                "/apex/com.android.runtime/bin/linkerconfig",
                "--target",
                "/work/linkerconfig",
            ],
            "linkerconfig",
        )
        if not (linker_out / "ld.config.txt").is_file() or not (
            linker_out / "com.android.art" / "ld.config.txt"
        ).is_file():
            die("linkerconfig did not generate the expected configuration files")

        log("compiling framework boot images under qemu (this takes about a minute)...")
        run_checked(
            base_bwrap + [
                "--ro-bind", str(linker_out), "/linkerconfig",
                "/usr/bin/bash",
                "/work/run_build.sh",
            ],
            "qemu dex2oat build",
        )

        total_mb = 0
        aot_hash = hashlib.sha256()
        for arch in ("arm64", "arm"):
            built = qwork / "out" / arch
            missing = [name for name in REQUIRED_OUTPUTS if not (built / name).is_file() or (built / name).stat().st_size == 0]
            if missing:
                die(f"{arch} boot image build is incomplete, missing: " + ", ".join(missing))

            target = framework_dir / arch
            if target.exists():
                shutil.rmtree(target)
            shutil.copytree(built, target)
            for item in target.iterdir():
                if item.is_file():
                    os.chmod(item, 0o644)
            os.chmod(target, 0o755)
            total_mb += sum(p.stat().st_size for p in target.iterdir() if p.is_file()) // (1024 * 1024)
            aot_hash.update((target / "boot-framework.oat").read_bytes())
            log(f"installed {arch} framework boot images into system/framework/{arch}")
        log(f"installed framework boot images ({total_mb} MB)")

        # Let the ROM's first-boot script know when the framework boot image
        # changed, so SystemUI/launcher/Settings are recompiled against it.
        aot_id = aot_hash.hexdigest()[:16]
        prop_file = system_dir / "build.prop"
        if prop_file.is_file():
            lines = prop_file.read_text(errors="replace").splitlines()
            lines = [line for line in lines if not line.startswith("ro.lumi.aot.id=")]
            lines = [line for line in lines if not line.startswith("dalvik.vm.boot-image=")]
            lines.append(f"ro.lumi.aot.id={aot_id}")
            lines.append("dalvik.vm.boot-image=/system/framework/boot.art:/system/framework/boot-framework-adservices.art")
            prop_file.write_text("\n".join(lines) + "\n")
            log(f"recorded ro.lumi.aot.id={aot_id} and dalvik.vm.boot-image in system/build.prop")
    return 0


if __name__ == "__main__":
    sys.exit(main())
