#!/usr/bin/env python3
"""
Build a pacman-style Luna repository (core + extra: <repo>.db, <repo>.files, *.dust.pkg)
in repo_dist/<repo>/ using DUSTPKG1 binary format and SHA-256 checksums.
"""

import hashlib
import os
import shutil
import struct
import sys
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT_ROOT = os.path.join(ROOT, "repo_dist")
BUILD_TS = str(int(time.time()))


def pack_dustpkg1(entries: list[tuple[str, int, bytes]]) -> bytes:
    parts = [b"DUSTPKG1", struct.pack("<I", len(entries))]
    for path, mode, data in entries:
        p = path.lstrip("/").encode("utf-8")
        parts.append(struct.pack("<HHI", len(p), mode, len(data)))
        parts.append(p)
        parts.append(data)
    return b"".join(parts)


def make_desc(pkg: dict, filename: str, csize: int, isize: int, sha: str) -> bytes:
    lines = [
        "%FILENAME%", filename, "",
        "%NAME%", pkg["name"], "",
        "%VERSION%", pkg["version"], "",
        "%DESC%", pkg["desc"], "",
        "%CSIZE%", str(csize), "",
        "%ISIZE%", str(isize), "",
        "%SHA256SUM%", sha, "",
        "%URL%", pkg.get("url", "https://luna.erth.ind"), "",
        "%LICENSE%", pkg.get("license", "MIT"), "",
        "%BUILDDATE%", pkg.get("builddate", BUILD_TS), "",
        "%PACKAGER%", pkg.get("packager", "ERTH Ind. <build@luna>"), "",
    ]
    for sec, key in (
        ("GROUPS", "groups"),
        ("DEPENDS", "depends"),
        ("OPTDEPENDS", "optdepends"),
        ("CONFLICTS", "conflicts"),
        ("PROVIDES", "provides"),
        ("REPLACES", "replaces"),
        ("BACKUP", "backup"),
    ):
        vals = pkg.get(key)
        if vals:
            lines.append(f"%{sec}%")
            lines.extend(vals)
            lines.append("")
    return ("\n".join(lines) + "\n").encode("utf-8")


def make_files_entry(pkg: dict) -> bytes:
    lines = ["%FILES%"]
    lines.extend(fpath.lstrip("/") for fpath, _, _ in pkg["files"])
    lines.append("")
    return ("\n".join(lines) + "\n").encode("utf-8")


def read_src(rel: str) -> bytes:
    with open(os.path.join(ROOT, rel), "rb") as f:
        return f.read()


def collect_grub_files() -> list[tuple[str, int, bytes]]:
    files: list[tuple[str, int, bytes]] = [
        ("boot/grub/boot.lua", 0o755, read_src("src/boot/stage1.lua")),
        ("boot/grub/grub.cfg", 0o644, read_src("src/boot/grub.cfg")),
    ]
    d = os.path.join(ROOT, "src", "boot")
    for name in sorted(os.listdir(d)):
        if name.endswith(".lua"):
            files.append((f"boot/kernel/src/boot/{name}", 0o644, read_src(f"src/boot/{name}")))
    return files


def collect_kernel_files() -> list[tuple[str, int, bytes]]:
    files: list[tuple[str, int, bytes]] = []
    for sub in ("core", "hal", "security", "blk", "fs", "kernel", "pkg"):
        d = os.path.join(ROOT, "src", sub)
        for name in sorted(os.listdir(d)):
            if name.endswith(".lua"):
                rel = f"src/{sub}/{name}"
                files.append((f"boot/kernel/{rel}", 0o644, read_src(rel)))
    return files


SHADOW_BINS = {"whoami.lua", "id.lua", "passwd.lua", "useradd.lua", "su.lua", "sudo.lua"}
SKIP_COREUTILS = SHADOW_BINS | {"lunainstall.lua"}


def collect_bin_files(shadow: bool) -> list[tuple[str, int, bytes]]:
    d = os.path.join(ROOT, "src", "user", "bin")
    files: list[tuple[str, int, bytes]] = []
    for name in sorted(os.listdir(d)):
        if not name.endswith(".lua"):
            continue
        if shadow:
            if name in SHADOW_BINS:
                files.append((f"bin/{name}", 0o755, read_src(f"src/user/bin/{name}")))
        else:
            if name not in SKIP_COREUTILS:
                files.append((f"bin/{name}", 0o755, read_src(f"src/user/bin/{name}")))
    return files


DEFAULT_DUST_CONF = b"""[options]
LocalServer = http://127.0.0.1:8787

[core]
Server = https://raw.githubusercontent.com/TheEartHTM/luna-blade/main/repo_dist/core

[extra]
Server = https://raw.githubusercontent.com/TheEartHTM/luna-blade/main/repo_dist/extra
"""


def collect_dust_files() -> list[tuple[str, int, bytes]]:
    files: list[tuple[str, int, bytes]] = [
        ("bin/dust.lua", 0o755, read_src("src/user/dust.lua")),
        ("etc/dust.conf", 0o644, DEFAULT_DUST_CONF),
    ]
    for rel in (
        "core/errno.lua",
        "blk/bin.lua",
        "security/sha256.lua",
        "pkg/desc.lua",
        "pkg/archive.lua",
        "pkg/alpm.lua",
    ):
        files.append((f"lib/src/{rel}", 0o644, read_src(f"src/{rel}")))
    return files


def collect_tests_files() -> list[tuple[str, int, bytes]]:
    d = os.path.join(ROOT, "tests")
    files: list[tuple[str, int, bytes]] = []
    for name in sorted(os.listdir(d)):
        if name.endswith(".lua"):
            files.append((f"usr/share/luna-tests/{name}", 0o644, read_src(f"tests/{name}")))
    return files


REPOS = {
    "core": [
        {
            "name": "luna-bios",
            "version": "1.0-1",
            "desc": "LunaBIOS Stage 0 bootloader and setup utility",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://github.com/TheEartHTM/luna-blade",
            "depends": [],
            "provides": ["bios"],
            "files": [
                ("boot/stage0.lua", 0o755, read_src("dist/blade/startup.lua")),
                ("boot/bios_setup.lua", 0o755, read_src("src/bios/setup_ui.lua")),
            ],
        },
        {
            "name": "luna-grub",
            "version": "1.0-1",
            "desc": "LunaGRUB Stage 1 boot menu, cmdline editor, and os-prober",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://github.com/TheEartHTM/luna-blade",
            "depends": ["luna-bios"],
            "provides": ["grub", "bootloader"],
            "backup": ["boot/grub/grub.cfg"],
            "files": collect_grub_files(),
        },
        {
            "name": "luna-kernel",
            "version": "1.0-4",
            "desc": "Luna OS kernel, HAL, security gate, and filesystem/block drivers",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://github.com/TheEartHTM/luna-blade",
            "depends": ["luna-grub"],
            "provides": ["kernel"],
            "files": collect_kernel_files(),
            "install_script": b'''return {
    post_install = function(ver, _, log)
        (log or print)(":: Kernel " .. tostring(ver) .. " staged in /boot. Reboot to apply.")
    end,
    post_upgrade = function(new_ver, old_ver, log)
        (log or print)(":: Kernel upgraded (" .. tostring(old_ver) .. " -> " .. tostring(new_ver) .. "). Reboot to apply.")
    end,
}
''',
        },
        {
            "name": "luna-bash",
            "version": "1.0-1",
            "desc": "Luna OS Bourne-again style interactive shell",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://luna.erth.ind/bash",
            "depends": ["luna-kernel"],
            "provides": ["sh", "bash"],
            "files": [("bin/sh", 0o755, read_src("src/user/shell.lua"))],
        },
        {
            "name": "luna-coreutils",
            "version": "1.0-1",
            "desc": "Luna OS basic file, shell and text utilities",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://luna.erth.ind/coreutils",
            "depends": ["luna-kernel"],
            "provides": ["coreutils"],
            "files": collect_bin_files(shadow=False),
        },
        {
            "name": "luna-shadow",
            "version": "1.0-1",
            "desc": "Luna OS user authentication and account management tools",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://luna.erth.ind/shadow",
            "depends": ["luna-kernel"],
            "provides": ["shadow"],
            "files": [("sbin/login", 0o755, read_src("src/user/login.lua"))] + collect_bin_files(shadow=True),
        },
        {
            "name": "luna-systemd",
            "version": "1.0-1",
            "desc": "Luna OS service manager and journal tools",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://luna.erth.ind/systemd",
            "depends": ["luna-kernel"],
            "provides": ["systemd"],
            "files": [
                ("bin/systemctl.lua", 0o755, read_src("src/user/systemctl.lua")),
                ("bin/journalctl.lua", 0o755, read_src("src/user/journalctl.lua")),
            ],
        },
        {
            "name": "luna-micro",
            "version": "1.0-1",
            "desc": "Terminal text editor for Luna OS",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://luna.erth.ind/micro",
            "depends": ["luna-kernel"],
            "provides": ["micro"],
            "files": [("bin/micro.lua", 0o755, read_src("src/user/micro.lua"))],
        },
        {
            "name": "dust",
            "version": "1.0-1",
            "desc": "Luna OS pacman-style package manager",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://luna.erth.ind/dust",
            "depends": ["luna-kernel"],
            "provides": ["pacman"],
            "backup": ["etc/dust.conf"],
            "files": collect_dust_files(),
        },
        {
            "name": "lunainstall",
            "version": "1.0-1",
            "desc": "Interactive installer for Luna OS",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://github.com/TheEartHTM/luna-blade",
            "depends": ["dust", "luna-bash", "luna-coreutils"],
            "provides": ["installer"],
            "files": [("bin/lunainstall.lua", 0o755, read_src("src/user/bin/lunainstall.lua"))],
        },
        {
            "name": "luna-base",
            "version": "1.0-4",
            "desc": "Minimal package set to define a basic Luna OS installation",
            "groups": ["base"],
            "license": "MIT",
            "url": "https://github.com/TheEartHTM/luna-blade",
            "depends": [
                "luna-bios",
                "luna-grub",
                "luna-kernel",
                "luna-bash",
                "luna-coreutils",
                "luna-shadow",
                "luna-systemd",
                "luna-micro",
                "dust",
                "lunainstall",
            ],
            "provides": ["sh", "dust", "micro"],
            "files": [("etc/luna-release", 0o644, b"Luna OS (ERTH Ind.)\n")],
        },
    ],
    "extra": [
        {
            "name": "luna-tests",
            "version": "1.0-1",
            "desc": "Luna OS automated test suite scripts",
            "groups": ["tests"],
            "license": "MIT",
            "depends": [],
            "files": collect_tests_files(),
        },
    ],
}


def build_repo(repo_name: str, pkgs: list[dict]) -> None:
    out_dir = os.path.join(OUT_ROOT, repo_name)
    shutil.rmtree(out_dir, ignore_errors=True)
    os.makedirs(out_dir, exist_ok=True)
    db_entries = []
    files_entries = []

    for pkg in pkgs:
        filename = f"{pkg['name']}-{pkg['version']}.dust.pkg"
        pkginfo_lines = [
            f"pkgname = {pkg['name']}",
            f"pkgver = {pkg['version']}",
            f"pkgdesc = {pkg['desc']}",
            f"url = {pkg.get('url', 'https://luna.erth.ind')}",
            f"license = {pkg.get('license', 'MIT')}",
            f"builddate = {pkg.get('builddate', BUILD_TS)}",
            f"packager = {pkg.get('packager', 'ERTH Ind. <build@luna>')}",
        ]
        for g in pkg.get("groups", []):
            pkginfo_lines.append(f"group = {g}")
        for d in pkg.get("depends", []):
            pkginfo_lines.append(f"depend = {d}")
        for od in pkg.get("optdepends", []):
            pkginfo_lines.append(f"optdepend = {od}")
        for c in pkg.get("conflicts", []):
            pkginfo_lines.append(f"conflict = {c}")
        for p in pkg.get("provides", []):
            pkginfo_lines.append(f"provides = {p}")
        for b in pkg.get("backup", []):
            pkginfo_lines.append(f"backup = {b}")
        pkginfo = ("\n".join(pkginfo_lines) + "\n").encode("utf-8")

        entries = [(".PKGINFO", 0o644, pkginfo)]
        if pkg.get("install_script"):
            entries.append((".INSTALL", 0o644, pkg["install_script"]))
        isize = 0
        for fpath, fmode, fdata in pkg["files"]:
            entries.append((fpath, fmode, fdata))
            isize += len(fdata)

        pkg_blob = pack_dustpkg1(entries)
        pkg_path = os.path.join(out_dir, filename)
        with open(pkg_path, "wb") as f:
            f.write(pkg_blob)

        sha = hashlib.sha256(pkg_blob).hexdigest()
        desc_bytes = make_desc(pkg, filename, len(pkg_blob), isize, sha)
        db_entries.append((f"{pkg['name']}-{pkg['version']}/desc", 0o644, desc_bytes))
        files_entries.append((f"{pkg['name']}-{pkg['version']}/files", 0o644, make_files_entry(pkg)))
        print(f"[{repo_name}] Built {filename} ({len(pkg_blob)} B, sha256={sha[:12]}...)")

    db_blob = pack_dustpkg1(db_entries)
    with open(os.path.join(out_dir, f"{repo_name}.db"), "wb") as f:
        f.write(db_blob)

    files_blob = pack_dustpkg1(files_entries)
    with open(os.path.join(out_dir, f"{repo_name}.files"), "wb") as f:
        f.write(files_blob)

    print(f"[{repo_name}] Built {repo_name}.db ({len(db_blob)} B) & {repo_name}.files ({len(files_blob)} B) [{len(pkgs)} packages]")


def unpack_dustpkg1(blob: bytes) -> list[tuple[str, int, bytes]]:
    if not blob.startswith(b"DUSTPKG1"):
        raise ValueError("Invalid DUSTPKG1 magic")
    count = struct.unpack("<I", blob[8:12])[0]
    off = 12
    out = []
    for _ in range(count):
        plen, mode, dlen = struct.unpack("<HHI", blob[off:off + 8])
        off += 8
        path = blob[off:off + plen].decode("utf-8")
        off += plen
        data = blob[off:off + dlen]
        off += dlen
        out.append((path, mode, data))
    return out


def reindex_repo(repo_name: str) -> None:
    out_dir = os.path.join(OUT_ROOT, repo_name)
    if not os.path.isdir(out_dir):
        return
    db_entries = []
    files_entries = []
    pkgs = sorted(f for f in os.listdir(out_dir) if f.endswith(".dust.pkg"))
    for filename in pkgs:
        pkg_path = os.path.join(out_dir, filename)
        with open(pkg_path, "rb") as f:
            pkg_blob = f.read()
        sha = hashlib.sha256(pkg_blob).hexdigest()
        entries = unpack_dustpkg1(pkg_blob)
        meta: dict = {"groups": [], "depends": [], "optdepends": [], "conflicts": [], "provides": [], "replaces": [], "backup": []}
        file_paths = []
        isize = 0
        for fpath, _, fdata in entries:
            if fpath == ".PKGINFO":
                for raw in fdata.decode("utf-8", errors="replace").splitlines():
                    if "=" in raw:
                        k, v = [x.strip() for x in raw.split("=", 1)]
                        if k == "pkgname": meta["name"] = v
                        elif k == "pkgver": meta["version"] = v
                        elif k == "pkgdesc": meta["desc"] = v
                        elif k == "url": meta["url"] = v
                        elif k == "license": meta["license"] = v
                        elif k == "builddate": meta["builddate"] = v
                        elif k == "packager": meta["packager"] = v
                        elif k == "group": meta["groups"].append(v)
                        elif k == "depend": meta["depends"].append(v)
                        elif k == "optdepend": meta["optdepends"].append(v)
                        elif k == "conflict": meta["conflicts"].append(v)
                        elif k == "provides": meta["provides"].append(v)
                        elif k == "replaces": meta["replaces"].append(v)
                        elif k == "backup": meta["backup"].append(v)
            elif fpath != ".INSTALL":
                file_paths.append(fpath.lstrip("/"))
                isize += len(fdata)
        if "name" not in meta or "version" not in meta:
            continue
        meta.setdefault("desc", "")
        meta["files"] = [(p, 0, b"") for p in file_paths]
        desc_bytes = make_desc(meta, filename, len(pkg_blob), isize, sha)
        db_entries.append((f"{meta['name']}-{meta['version']}/desc", 0o644, desc_bytes))
        files_entries.append((f"{meta['name']}-{meta['version']}/files", 0o644, make_files_entry(meta)))
    db_blob = pack_dustpkg1(db_entries)
    with open(os.path.join(out_dir, f"{repo_name}.db"), "wb") as f:
        f.write(db_blob)
    files_blob = pack_dustpkg1(files_entries)
    with open(os.path.join(out_dir, f"{repo_name}.files"), "wb") as f:
        f.write(files_blob)
    print(f"[{repo_name}] Reindexed {repo_name}.db ({len(db_blob)} B) & {repo_name}.files ({len(files_blob)} B) [{len(db_entries)} packages]")


def main() -> int:
    if "--reindex" in sys.argv:
        if os.path.isdir(OUT_ROOT):
            for repo_name in sorted(os.listdir(OUT_ROOT)):
                if os.path.isdir(os.path.join(OUT_ROOT, repo_name)):
                    reindex_repo(repo_name)
        return 0
    os.makedirs(OUT_ROOT, exist_ok=True)
    for repo_name, pkgs in REPOS.items():
        build_repo(repo_name, pkgs)
    return 0


if __name__ == "__main__":
    sys.exit(main())
