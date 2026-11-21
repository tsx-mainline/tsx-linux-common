#!/usr/bin/env python3
# Host test of autoupdate/usr/local/libexec/tsx/tsx-restart-class (docs/autoupdate.md
# "The restart class by files"). A made-up root: /sbin/init -> /bin/busybox, /lib ->
# usr/lib (a /usr merge), an inittab, OpenRC services in the sysinit, boot and
# default runlevels, small generated ELF files (64 and 32 bit) with DT_NEEDED and
# PT_INTERP, an installed database, and fake .apk files (a gzip tar with .PKGINFO,
# install scripts and files). It runs the tool as a program, as tsx-autoupdate does.
import gzip
import io
import os
import struct
import subprocess
import sys
import tarfile
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
TOOL = os.path.join(HERE, "..", "autoupdate", "usr", "local", "libexec", "tsx", "tsx-restart-class")
N = F = 0


def ok(msg):
    global N
    N += 1
    print("  ok: " + msg)


def bad(msg):
    global F
    F += 1
    print("  FAIL: " + msg)


def eq(got, want, msg):
    if got == want:
        ok(msg)
    else:
        bad("%s (got %r, want %r)" % (msg, got, want))


def elf(path, needed, interp=None, bits=64):
    """a minimal ELF file: one PT_LOAD over the whole file, PT_DYNAMIC, PT_INTERP"""
    e = "<"
    strtab = b"\0"
    offs = []
    for n in needed:
        offs.append(len(strtab))
        strtab += n.encode() + b"\0"
    interp_b = (interp.encode() + b"\0") if interp else b""
    if bits == 64:
        ehsz, phsz, dynsz = 64, 56, 16
    else:
        ehsz, phsz, dynsz = 52, 32, 8
    nph = 3 if interp else 2
    ph_off = ehsz
    interp_off = ph_off + nph * phsz
    str_off = interp_off + len(interp_b)
    dyn_off = str_off + len(strtab)
    dyn_ents = [(1, o) for o in offs] + [(5, str_off), (0, 0)]
    total = dyn_off + len(dyn_ents) * dynsz
    vbase = 0x400000
    if bits == 64:
        hdr = b"\x7fELF" + bytes([2, 1, 1]) + b"\0" * 9
        hdr += struct.pack(e + "HHIQQQIHHHHHH", 3, 183, 1, 0, ph_off, 0, 0, ehsz, phsz, nph, 64, 0, 0)
        ph = struct.pack(e + "IIQQQQQQ", 1, 5, 0, vbase, vbase, total, total, 0x1000)
        ph += struct.pack(e + "IIQQQQQQ", 2, 6, dyn_off, vbase + dyn_off, vbase + dyn_off,
                          len(dyn_ents) * dynsz, len(dyn_ents) * dynsz, 8)
        if interp:
            ph += struct.pack(e + "IIQQQQQQ", 3, 4, interp_off, 0, 0, len(interp_b), len(interp_b), 1)
        dyn = b"".join(struct.pack(e + "qQ", t, (vbase + v if t == 5 else v)) for t, v in dyn_ents)
    else:
        hdr = b"\x7fELF" + bytes([1, 1, 1]) + b"\0" * 9
        hdr += struct.pack(e + "HHIIIIIHHHHHH", 3, 40, 1, 0, ph_off, 0, 0, ehsz, phsz, nph, 40, 0, 0)
        ph = struct.pack(e + "IIIIIIII", 1, 0, vbase, vbase, total, total, 5, 0x1000)
        ph += struct.pack(e + "IIIIIIII", 2, dyn_off, vbase + dyn_off, vbase + dyn_off,
                          len(dyn_ents) * dynsz, len(dyn_ents) * dynsz, 6, 4)
        if interp:
            ph += struct.pack(e + "IIIIIIII", 3, interp_off, 0, 0, len(interp_b), len(interp_b), 4, 1)
        dyn = b"".join(struct.pack(e + "iI", t, (vbase + v if t == 5 else v)) for t, v in dyn_ents)
    data = hdr + ph + interp_b + strtab + dyn
    assert len(data) == total
    write(path, data, 0o755)


def write(path, data, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data if isinstance(data, bytes) else data.encode())
    os.chmod(path, mode)


def link(path, target):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    os.symlink(target, path)


def apk(dirpath, name, version, files, scripts=None, pkginfo_name=None, corrupt=False):
    """a fake .apk: a gzip tar with .PKGINFO, the scripts and the files"""
    os.makedirs(dirpath, exist_ok=True)
    path = os.path.join(dirpath, "%s-%s.apk" % (name, version))
    if corrupt:
        write(path, b"not a gzip file")
        return
    buf = io.BytesIO()
    with tarfile.open(fileobj=buf, mode="w") as t:
        def add(n, data=b"", kind="file", target=""):
            ti = tarfile.TarInfo(n)
            if kind == "dir":
                ti.type = tarfile.DIRTYPE
                t.addfile(ti)
            elif kind == "link":
                ti.type = tarfile.SYMTYPE
                ti.linkname = target
                t.addfile(ti)
            else:
                ti.size = len(data)
                t.addfile(ti, io.BytesIO(data))
        add(".PKGINFO", ("pkgname = %s\npkgver = %s\n" % (pkginfo_name or name, version)).encode())
        for k, v in (scripts or {}).items():
            add(k, v.encode())
        for f in files:
            if f.endswith("/"):
                add(f.rstrip("/"), kind="dir")
            elif " -> " in f:
                a, b = f.split(" -> ")
                add(a, kind="link", target=b)
            else:
                add(f, b"x")
    write(path, gzip.compress(buf.getvalue()))


def run(root, *args):
    p = subprocess.run([sys.executable, "-I", TOOL, "--root", root] + list(args),
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
    return p.returncode, p.stdout


def lines(out):
    return [l for l in out.splitlines() if not l.startswith("boot path:")]


def make_root(R, bits=64):
    # a /usr merge: /lib -> usr/lib; /sbin/init -> /bin/busybox
    link(R + "/lib", "usr/lib")
    elf(R + "/usr/lib/ld-musl-aarch64.so.1", [], bits=bits)
    link(R + "/usr/lib/libc.musl-aarch64.so.1", "ld-musl-aarch64.so.1")
    elf(R + "/bin/busybox", ["libc.musl-aarch64.so.1"], "/lib/ld-musl-aarch64.so.1", bits=bits)
    link(R + "/sbin/init", "/bin/busybox")
    link(R + "/bin/sh", "busybox")
    write(R + "/etc/inittab", "::sysinit:/sbin/openrc sysinit\n::wait:/sbin/openrc default\n")
    elf(R + "/sbin/openrc", ["librc.so.1"], "/lib/ld-musl-aarch64.so.1", bits=bits)
    elf(R + "/usr/lib/librc.so.1", ["libeinfo.so.1"], bits=bits)
    elf(R + "/usr/lib/libeinfo.so.1", [], bits=bits)
    write(R + "/etc/fstab", "/dev/root / ext4 rw 0 1\n")
    # a boot service that runs udevadm (a word) and /usr/sbin/bootprog (a path)
    write(R + "/etc/init.d/udev", "#!/sbin/openrc-run\nstart() {\n\tudevadm trigger\n\t/usr/sbin/bootprog --x\n}\n",
          0o755)
    elf(R + "/sbin/openrc-run", [], bits=bits)
    elf(R + "/usr/bin/udevadm", ["libudev.so.1"], bits=bits)
    elf(R + "/usr/lib/libudev.so.1", ["libz.so.1"], bits=bits)
    elf(R + "/usr/lib/libz.so.1", [], bits=bits)
    # bootprog needs a library that is not installed (a new dependency to come)
    elf(R + "/usr/sbin/bootprog", ["libnew.so.2"], bits=bits)
    link(R + "/etc/runlevels/sysinit/udev", "/etc/init.d/udev")
    # a default-runlevel service of the board (--service), a shell script that runs markprog
    write(R + "/etc/init.d/boot-ok", "#!/sbin/openrc-run\nstart() { /usr/sbin/markscript; }\n", 0o755)
    write(R + "/usr/sbin/markscript", "#!/bin/sh\nmarkprog --now\n", 0o755)
    elf(R + "/usr/bin/markprog", ["libmark.so.1"], bits=bits)
    elf(R + "/usr/lib/libmark.so.1", [], bits=bits)
    link(R + "/etc/runlevels/default/boot-ok", "/etc/init.d/boot-ok")
    # a default service that is not on the boot path
    write(R + "/etc/init.d/kiosk", "#!/sbin/openrc-run\nstart() { /usr/bin/chromium; }\n", 0o755)
    elf(R + "/usr/bin/chromium", ["libfontenc.so.1"], bits=bits)
    elf(R + "/usr/lib/libfontenc.so.1", [], bits=bits)
    link(R + "/etc/runlevels/default/kiosk", "/etc/init.d/kiosk")
    write(R + "/lib/modules/6.18/kernel/x.ko", "m")
    # a boot script that names pseudo files (never read): /proc/kcore, /dev/console
    write(R + "/etc/init.d/devfs", "#!/sbin/openrc-run\nstart() { cat /proc/kcore > /dev/null; ls /sys/x /run/y; }\n", 0o755)
    link(R + "/etc/runlevels/sysinit/devfs", "/etc/init.d/devfs")
    write(R + "/proc/kcore", b"\x7fELF\x02\x01\x01" + b"\0" * 9 + b"\xff" * 4)
    # a boot service whose program is a script with its own interpreter, and an
    # ELF program with its own loader (PT_INTERP)
    write(R + "/etc/init.d/clock", "#!/sbin/openrc-run\nstart() { /usr/sbin/clockset; /usr/sbin/clockelf; }\n", 0o755)
    write(R + "/usr/sbin/clockset", "#!/usr/bin/luax -e\nprint(1)\n", 0o755)
    elf(R + "/usr/bin/luax", [], bits=bits)
    elf(R + "/usr/sbin/clockelf", [], "/opt/ld-custom.so.1", bits=bits)
    elf(R + "/opt/ld-custom.so.1", [], bits=bits)
    link(R + "/etc/runlevels/boot/clock", "/etc/init.d/clock")
    db = []
    for name, paths in [("musl", ["usr/lib/ld-musl-aarch64.so.1"]), ("busybox", ["bin/busybox"]),
                        ("openrc", ["sbin/openrc", "usr/lib/librc.so.1"]), ("eudev", ["usr/bin/udevadm"]),
                        ("eudev-libs", ["usr/lib/libudev.so.1"]), ("zlib", ["usr/lib/libz.so.1"]),
                        ("libfontenc", ["usr/lib/libfontenc.so.1"]), ("chromium", ["usr/bin/chromium"]),
                        ("bootfiles", ["usr/sbin/bootprog"]), ("markpkg", ["usr/bin/markprog"]),
                        ("oldboot", ["usr/libexec/old/helper", "etc/init.d/kiosk"])]:
        db.append("P:" + name)
        cur = None
        for p in paths:
            d, b = os.path.split(p)
            if d != cur:
                db.append("F:" + d)
                cur = d
            db.append("R:" + b)
        db.append("")
    # two installed packages with apk triggers: busybox (applet links, on the allowlist) and foocache (not)
    db += ["C:Q1busyboxsum=", "P:busybox-extra", "", "C:Q1foocachesum=", "P:foocache", ""]
    db = [l if l != "P:busybox-extra" else "P:busybox" for l in db]
    write(R + "/lib/apk/db/installed", "\n".join(db) + "\n")
    write(R + "/lib/apk/db/triggers", "Q1busyboxsum= /bin /usr/bin /sbin /usr/sbin\nQ1foocachesum= /usr/share/foo /usr/lib/foo/*\n")


def main():
    with tempfile.TemporaryDirectory() as T:
        R, D = T + "/root", T + "/fetch"
        make_root(R)
        print("== the boot path and boot-owners ==")
        rc, out = run(R, "--service", "boot-ok", "boot-owners")
        eq(rc, 0, "boot-owners exits 0")
        owners = sorted(l.split()[0] for l in lines(out))
        eq(owners, ["bootfiles", "busybox", "eudev", "eudev-libs", "markpkg", "musl", "oldboot", "openrc", "zlib"],
           "the owners: init, the loader, OpenRC and its library, the sysinit service's program and its "
           "library closure, the board's --service chain (a shell script that runs markprog)")
        rc, out = run(R, "boot-owners")
        eq("markpkg" in out, False, "without --service the default runlevel does not count")
        eq(out.splitlines()[0], "boot path: %s files, services: clock devfs udev" % out.splitlines()[0].split()[2],
           "the sysinit and boot runlevels count by themselves; /proc/kcore (a broken ELF here) is never read")

        print("== decide ==")
        apk(D, "libfontenc", "1.1.10-r0", ["usr/", "usr/lib/", "usr/lib/libfontenc.so.1.0.0",
                                           "usr/lib/libfontenc.so.1 -> libfontenc.so.1.0.0"])
        rc, out = run(R, "--service", "boot-ok", "decide", D, "libfontenc=1.1.10-r0")
        eq((rc, lines(out)), (10, ["libfontenc plain", "decision 0"]), "no overlap: plain, decision 0, exit 10")

        apk(D, "zlib", "1.4-r0", ["usr/lib/libz.so.1"])
        rc, out = run(R, "decide", D, "zlib=1.4-r0")
        eq((rc, lines(out)[-1]), (1, "decision 1"), "a library of the closure (zlib): decision 1, exit 1")
        eq("zlib restart its installed version has /usr/lib/libz.so.1" in out, True, "the reason names the file")

        # a new package that adds a file on the boot path (lib/ -> usr/lib in the package)
        apk(D, "newpkg", "1-r0", ["lib/modules/6.18/extra/y.ko"])
        rc, out = run(R, "decide", D, "newpkg=1-r0")
        eq("newpkg restart its file /lib/modules/6.18/extra/y.ko is on the boot path" in out, True,
           "overlap with a boot folder (/lib/modules), through the /lib -> usr/lib link")
        # a new library dependency: libnew.so.2 is not installed, the new package brings it
        apk(D, "libnew", "2-r0", ["usr/lib/libnew.so.2"])
        rc, out = run(R, "decide", D, "libnew=2-r0")
        eq("libnew restart its file /usr/lib/libnew.so.2 is on the boot path" in out, True,
           "a new library that a boot program needs (not installed yet): restart")
        # removal of a boot-path file: the installed version owns it, the new version does not
        apk(D, "bootfiles", "2-r0", ["usr/share/doc/bootfiles/README"])
        rc, out = run(R, "decide", D, "bootfiles=2-r0")
        eq("bootfiles restart its installed version has /usr/sbin/bootprog on the boot path" in out, True,
           "a new version without the boot file: restart (the installed version owns it)")
        # an unreadable list, a missing file, a wrong name or version
        apk(D, "broken", "1-r0", [], corrupt=True)
        rc, out = run(R, "decide", D, "broken=1-r0")
        eq(("broken restart its file list cannot be read" in out, lines(out)[-1]), (True, "decision 1"),
           "an unreadable file list: restart")
        rc, out = run(R, "decide", D, "missing=1-r0")
        eq("missing restart no fetched package file" in out, True, "no fetched file: restart")
        apk(D, "other", "1-r0", ["usr/share/a"], pkginfo_name="impostor")
        rc, out = run(R, "decide", D, "other=1-r0")
        eq("other restart the fetched file is impostor 1-r0, not other 1-r0" in out, True,
           "a fetched file of another package: restart")
        # the marker and the install scripts
        apk(D, "declared", "1-r0", ["usr/share/tsx/restart-class/declared"])
        rc, out = run(R, "decide", D, "declared=1-r0")
        eq("declared restart it declares itself" in out, True, "the marker usr/share/tsx/restart-class/: restart")
        apk(D, "scripted", "1-r0", ["usr/bin/s"], scripts={".post-install": "#!/bin/sh\nrc-update add s boot\n"})
        rc, out = run(R, "decide", D, "scripted=1-r0")
        eq("scripted restart its .post-install names rc-update" in out, True, "a script that names rc-update: restart")
        apk(D, "quiet", "1-r0", ["usr/bin/q"], scripts={".post-install": "#!/bin/sh\necho hello\n"})
        rc, out = run(R, "decide", D, "quiet=1-r0")
        eq(lines(out)[0], "quiet restart it has an install script (.post-install) and is not on the script allowlist",
           "any install script counts (owner Q15), unless allowlisted")
        # an init script of a non-boot service and the default program: plain
        apk(D, "chromium", "2-r0", ["usr/bin/chromium"])
        rc, out = run(R, "--service", "boot-ok", "decide", D, "chromium=2-r0")
        eq(lines(out), ["chromium plain", "decision 0"], "a default-runlevel program (not named by the board): plain")
        apk(D, "markpkg", "2-r0", ["usr/bin/markprog"])
        rc, out = run(R, "--service", "boot-ok", "decide", D, "markpkg=2-r0")
        eq(lines(out)[-1], "decision 1", "the board's --service chain: restart")
        rc, out = run(R, "decide", D, "markpkg=2-r0")
        eq(lines(out)[-1], "decision 0", "the same package without --service: plain")
        # the interpreter of a boot script and the loader of a boot program
        apk(D, "luax", "2-r0", ["usr/bin/luax"])
        rc, out = run(R, "decide", D, "luax=2-r0")
        eq("luax restart its file /usr/bin/luax is on the boot path" in out, True, "the #! interpreter of a boot script: restart")
        apk(D, "ldcustom", "2-r0", ["opt/ld-custom.so.1"])
        rc, out = run(R, "decide", D, "ldcustom=2-r0")
        eq("ldcustom restart its file /opt/ld-custom.so.1 is on the boot path" in out, True, "the PT_INTERP loader of a boot program: restart")
        # owned: the installed versions only (no fetch needed)
        rc, out = run(R, "owned", "zlib", "libfontenc")
        eq((rc, lines(out)), (1, ["zlib restart its installed version has /usr/lib/libz.so.1 on the boot path",
                                  "libfontenc unknown", "decision 1"]), "owned: zlib by its installed files, exit 1")
        rc, out = run(R, "owned", "libfontenc", "newpkg")
        eq((rc, lines(out)[-1]), (10, "decision unknown"), "owned: none by the installed files: exit 10 (fetch needed)")
        # what the boot services read: udev rules, modprobe.d, any service file; scripts that edit them
        apk(D, "udevrules", "1-r0", ["usr/lib/udev/rules.d/60-x.rules"])
        rc, out = run(R, "decide", D, "udevrules=1-r0")
        eq(lines(out)[-1], "decision 1", "a udev rule (lib/udev through the /usr merge): restart")
        apk(D, "svcpkg", "1-r0", ["etc/init.d/othersvc"])
        rc, out = run(R, "decide", D, "svcpkg=1-r0")
        eq(lines(out)[-1], "decision 1", "an init script of any service: restart")
        apk(D, "depmodder", "1-r0", ["usr/bin/d"], scripts={".trigger": "#!/bin/sh\ndepmod -a\n"})
        rc, out = run(R, "decide", D, "depmodder=1-r0")
        eq("depmodder restart its .trigger names depmod" in out, True, "a script that runs depmod: restart")
        apk(D, "fstabber", "1-r0", ["usr/bin/f"], scripts={".post-install": "#!/bin/sh\necho x >> /etc/fstab\n"})
        rc, out = run(R, "decide", D, "fstabber=1-r0")
        eq(lines(out)[-1], "decision 1", "a script that edits /etc/fstab: restart")
        apk(D, "nlname", "1-r0", ["usr/share/a\ndecision 0"])
        rc, out = run(R, "decide", D, "nlname=1-r0")
        eq((rc, lines(out)[-1]), (1, "decision 1"), "a member name with a line break: restart, exit 1")
        # triggers: a file in a folder that an installed trigger watches
        apk(D, "binpkg", "1-r0", ["usr/bin/newtool"])
        rc, out = run(R, "decide", D, "binpkg=1-r0")
        eq(lines(out), ["binpkg plain", "decision 0"], "a file under /usr/bin fires busybox's trigger, which is allowlisted: plain")
        apk(D, "foodata", "1-r0", ["usr/share/foo/data.bin"])
        rc, out = run(R, "decide", D, "foodata=1-r0")
        eq(lines(out)[0], "foodata restart its file /usr/share/foo/data.bin fires the trigger of foocache (/usr/share/foo), "
           "which is not on the trigger allowlist", "a file that fires a trigger not on the allowlist: restart")
        apk(D, "foomod", "1-r0", ["usr/lib/foo/plug/m.so"])
        rc, out = run(R, "decide", D, "foomod=1-r0")
        eq(lines(out)[-1], "decision 1", "a trigger pattern with *: restart")
        # several: one restart makes the decision 1
        rc, out = run(R, "decide", D, "libfontenc=1.1.10-r0", "zlib=1.4-r0")
        eq(lines(out), ["libfontenc plain",
                        "zlib restart its installed version has /usr/lib/libz.so.1 on the boot path",
                        "decision 1"], "two packages: one restart class: decision 1")
        # errors: no installed database, a bad argument, usage
        os.rename(R + "/lib/apk/db/installed", R + "/lib/apk/db/x")
        rc, out = run(R, "decide", D, "libfontenc=1.1.10-r0")
        eq((rc, lines(out)[-1], out.count("error:")), (1, "decision 1", 1), "no installed database: error, decision 1, exit 1")
        os.rename(R + "/lib/apk/db/x", R + "/lib/apk/db/installed")
        rc, out = run(R, "decide", D, "noversion")
        eq(lines(out)[-1], "decision 1", "a bad argument: decision 1")
        rc, out = run(R, "decide")
        eq(rc, 2, "usage: exit 2")
        # a boot program that is not a readable ELF file: error, decision 1
        write(R + "/usr/bin/udevadm", b"\x7fELF\x02\x01\x01" + b"\0" * 9 + b"\xff" * 4, 0o755)
        rc, out = run(R, "decide", D, "libfontenc=1.1.10-r0")
        eq((lines(out)[0].startswith("error: cannot read the ELF file /usr/bin/udevadm"), lines(out)[-1]),
           (True, "decision 1"), "a broken ELF file on the boot path: error, decision 1")

    print("== a root without the /usr merge (/lib is a folder, as on the UC-P10) ==")
    with tempfile.TemporaryDirectory() as T:
        R, D = T + "/root", T + "/fetch"
        write(R + "/lib/apk/db/installed", "P:nothing\n\n")
        os.makedirs(R + "/usr/lib")
        for f in ("lib/modules-load.d/x.conf", "lib/sysctl.d/x.conf", "lib/modprobe.d/x.conf", "lib/udev/rules.d/x.rules"):
            n = "p" + str(abs(hash(f)) % 1000)
            apk(D, n, "1-r0", [f])
            rc, out = run(R, "decide", D, n + "=1-r0")
            eq((rc, lines(out)[-1]), (1, "decision 1"), "no /usr merge: %s is on the boot path" % f)

    print("== 32-bit ELF files ==")
    with tempfile.TemporaryDirectory() as T:
        R, D = T + "/root", T + "/fetch"
        make_root(R, bits=32)
        apk(D, "zlib", "1.4-r0", ["usr/lib/libz.so.1"])
        apk(D, "libfontenc", "1.1.10-r0", ["usr/lib/libfontenc.so.1.0.0"])
        rc, out = run(R, "decide", D, "zlib=1.4-r0", "libfontenc=1.1.10-r0")
        eq(lines(out), ["zlib restart its installed version has /usr/lib/libz.so.1 on the boot path",
                        "libfontenc plain", "decision 1"], "32-bit: the same closure")

    print("%d passed, %d failed" % (N, F))
    return 1 if F else 0


if __name__ == "__main__":
    sys.exit(main())
