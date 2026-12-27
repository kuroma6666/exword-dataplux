#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-2.0-only
"""rootfs.cpio の鮮度記録と、rootfs-overlay の cpio への直接適用。

linux/build.sh から呼ぶ。記録(stamp)は Buildroot の出力先に置き、
rootfs.cpio を作ったときの buildroot defconfig の SHA-256 と、
rootfs-overlay の一覧(種類・モード・SHA-256)を残す。

  manifest OVERLAY DEFCONFIG
      記録の内容を標準出力へ書く(toolchain 実行後に記録する)。
  check STAMP OVERLAY DEFCONFIG
      記録と今の overlay・defconfig が一致すれば 0、違えば違いを
      表示して 1。記録が無いときも 1(kernel はこれで止まる)。
  check-base STAMP OVERLAY DEFCONFIG
      Buildroot の出力先を消さずに作り直せるなら 0。defconfig が違うか、
      overlay から消えたファイルがあれば 3。Buildroot を増分で再実行しても、
      外したパッケージと消したファイルは出力先に残るため。記録か
      overlay を読めないときは 1。
  apply-all OVERLAY CPIO_IN CPIO_OUT
      overlay の全件を適用する(toolchain 直後と、記録が無いとき用)。
  apply STAMP OVERLAY DEFCONFIG CPIO_IN CPIO_OUT
      overlay の追加・変更だけを cpio(newc)へ適用して CPIO_OUT へ書く。
      defconfig が記録と違うときと、overlay から消えたファイルが
      あるときは適用しない(消えたファイルが cpio に残るか、土台側の
      ファイルまで消すか判別できないため)。その場合は Buildroot の
      出力先を消して作り直す(終了コード 3)。overlay 内のシンボリックリンクと特殊ファイルも
      扱わず、止める。

記録と、新しく足すエントリのモードは、ディレクトリ 0755、ファイルは
実行ビットがあれば 0755、無ければ 0644 に正規化する。作業コピーの umask で記録が変わったり、
cpio の /etc が 0770 になったりしないため(git が残すのも実行
ビットだけである)。cpio に既にあるエントリでは、Buildroot が付けた権限を
残し、ファイルの実行ビットだけを合わせる。

cpio の他のエントリはそのまま保持する。置き換えるエントリは
inode・所有者・時刻を保ち、新しいエントリの所有者と時刻は親
ディレクトリのエントリから取るので、同じ入力からは同じ出力になる。
"""
import hashlib
import os
import stat
import sys


REBUILD = 3     # Buildroot の出力先を消して作り直せば直る違い
RERUN = 4       # Buildroot を増分で再実行すれば直る違い


def fail(msg, status=1):
    print(msg, file=sys.stderr)
    return status


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def excluded(name):
    """Buildroot が overlay を写すときに除く名前(rsync の --exclude)。"""
    return name.endswith("~") or name in (
        ".empty", ".svn", ".git", ".hg", ".bzr", "CVS")


def raise_error(e):
    raise e         # os.walk は、既定では読めないディレクトリを黙って飛ばす


def overlay_entries(overlay):
    """overlay の中身を {相対パス: (種類, モード, 内容か None)} で返す。"""
    entries = {}
    for root, dirs, files in os.walk(overlay, onerror=raise_error):
        dirs[:] = sorted(d for d in dirs if not excluded(d))
        for name in dirs + sorted(f for f in files if not excluded(f)):
            if "\n" in name:
                raise ValueError("rootfs-overlay に改行を含む名前があります")
            full = os.path.join(root, name)
            rel = os.path.relpath(full, overlay).replace(os.sep, "/")
            st = os.lstat(full)
            if stat.S_ISDIR(st.st_mode):
                entries[rel] = ("d", 0o755, None)
            elif stat.S_ISREG(st.st_mode):
                mode = 0o755 if st.st_mode & 0o111 else 0o644
                with open(full, "rb") as f:
                    entries[rel] = ("f", mode, f.read())
            else:
                raise ValueError(
                    "rootfs-overlay の %s は通常ファイルでもディレクトリでも"
                    "ありません。cpio への直接適用では扱えません" % rel)
    return entries


def manifest(overlay, defconfig):
    with open(defconfig, "rb") as f:
        lines = ["defconfig " + sha256(f.read()), "overlay:"]
    for rel, (kind, mode, data) in sorted(overlay_entries(overlay).items()):
        if kind == "d":
            lines.append("d %04o %s" % (mode, rel))
        else:
            lines.append("f %04o %s %s" % (mode, sha256(data), rel))
    return "\n".join(lines) + "\n"


def parse_stamp(text):
    lines = text.splitlines()
    if len(lines) < 2 or not lines[0].startswith("defconfig ") \
            or lines[1] != "overlay:":
        raise ValueError("記録の形式が分かりません")
    recorded = {}
    for line in lines[2:]:
        # 名前は最後の欄で、空白を含むことがある
        parts = line.split(" ", 2 if line.startswith("d ") else 3)
        if parts[0] == "d" and len(parts) == 3:
            recorded[parts[2]] = ("d", int(parts[1], 8), None)
        elif parts[0] == "f" and len(parts) == 4:
            recorded[parts[3]] = ("f", int(parts[1], 8), parts[2])
        else:
            raise ValueError("記録の行が分かりません: %s" % line)
    return lines[0].split(" ", 1)[1], recorded


def differences(stamp_path, overlay, defconfig):
    """(defconfig が違うか, 追加・変更の一覧, 削除の一覧) を返す。

    記録が無い・読めないときは ValueError。追加・変更は
    (相対パス, 種類, モード, 内容)、削除は相対パスの一覧。
    """
    if not os.path.isfile(stamp_path):
        raise ValueError("rootfs の記録(%s)がありません" % stamp_path)
    with open(stamp_path, "r", encoding="utf-8") as f:
        recorded_defconfig, recorded = parse_stamp(f.read())
    with open(defconfig, "rb") as f:
        defconfig_differs = sha256(f.read()) != recorded_defconfig
    now = overlay_entries(overlay)
    changed = []
    for rel in sorted(now):
        kind, mode, data = now[rel]
        old = recorded.get(rel)
        digest = sha256(data) if kind == "f" else None
        if old is None or old != (kind, mode, digest):
            changed.append((rel, kind, mode, data))
    removed = sorted(set(recorded) - set(now))
    return defconfig_differs, changed, removed


def do_check(stamp, overlay, defconfig):
    try:
        defconfig_differs, changed, removed = differences(
            stamp, overlay, defconfig)
    except (OSError, ValueError) as e:
        return fail(str(e))
    if not defconfig_differs and not changed and not removed:
        return 0
    if defconfig_differs:
        print("buildroot defconfig が rootfs を作ったときと違います",
              file=sys.stderr)
    for rel, _kind, _mode, _data in changed:
        print("rootfs-overlay の追加・変更: %s" % rel, file=sys.stderr)
    for rel in removed:
        print("rootfs-overlay から消えたファイル: %s" % rel, file=sys.stderr)
    return 1


def do_check_base(stamp, overlay, defconfig):
    try:
        defconfig_differs, _changed, removed = differences(
            stamp, overlay, defconfig)
    except (OSError, ValueError) as e:
        return fail(str(e))
    if defconfig_differs:
        print("buildroot defconfig が rootfs を作ったときと違います",
              file=sys.stderr)
    for rel in removed:
        print("rootfs-overlay から消えたファイル: %s" % rel, file=sys.stderr)
    return REBUILD if defconfig_differs or removed else 0


def parse_cpio(path):
    with open(path, "rb") as f:
        data = f.read()
    entries = []
    off = 0
    while True:
        if off + 110 > len(data) or data[off:off + 6] != b"070701":
            raise ValueError("%s は newc 形式の cpio ではありません" % path)
        fields = [int(data[off + 6 + i * 8:off + 14 + i * 8], 16)
                  for i in range(13)]
        namesize, filesize = fields[11], fields[6]
        name = data[off + 110:off + 110 + namesize - 1].decode()
        header = (110 + namesize + 3) & ~3
        body = data[off + header:off + header + filesize]
        if len(body) != filesize:
            raise ValueError("%s が途中で切れています" % path)
        if name == "TRAILER!!!":
            return entries
        entries.append([name, fields, body])
        off += header + ((filesize + 3) & ~3)


def write_cpio(path, entries):
    out = bytearray()
    for name, fields, body in entries:
        namesize = len(name.encode()) + 1
        fields = list(fields)
        fields[6] = len(body)
        fields[11] = namesize
        fields[12] = 0
        out += b"070701" + b"".join(b"%08x" % x for x in fields)
        out += name.encode() + b"\0"
        out += b"\0" * (((110 + namesize + 3) & ~3) - 110 - namesize)
        out += body
        out += b"\0" * (((len(body) + 3) & ~3) - len(body))
    name = b"TRAILER!!!\0"
    out += b"070701" + b"".join(
        b"%08x" % x for x in [0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, len(name), 0])
    out += name
    out += b"\0" * (((110 + len(name) + 3) & ~3) - 110 - len(name))
    out += b"\0" * ((-len(out)) % 512)
    with open(path, "wb") as f:
        f.write(out)


def norm(name):
    return name[2:] if name.startswith("./") else name


def do_apply(stamp, overlay, defconfig, cpio_in, cpio_out):
    try:
        defconfig_differs, changed, removed = differences(
            stamp, overlay, defconfig)
        if defconfig_differs:
            return fail("buildroot defconfig が rootfs を作ったときと"
                        "違います。直接適用では反映できません", REBUILD)
        if removed:
            for rel in removed:
                print("rootfs-overlay から消えたファイル: %s" % rel,
                      file=sys.stderr)
            return fail("消えたファイルは cpio への直接適用では"
                        "取り除けません", REBUILD)
    except (OSError, ValueError) as e:
        return fail(str(e))
    return apply_changed(changed, cpio_in, cpio_out)


def do_apply_all(overlay, cpio_in, cpio_out):
    try:
        changed = [(rel, kind, mode, data) for rel, (kind, mode, data)
                   in sorted(overlay_entries(overlay).items())]
    except (OSError, ValueError) as e:
        return fail(str(e))
    return apply_changed(changed, cpio_in, cpio_out)


def apply_changed(changed, cpio_in, cpio_out):
    try:
        entries = parse_cpio(cpio_in)
    except (OSError, ValueError) as e:
        return fail(str(e))
    by_name = {}
    for entry in entries:
        by_name.setdefault(norm(entry[0]), []).append(entry)
    next_ino = max([e[1][0] for e in entries], default=0) + 1
    for rel, kind, mode, data in changed:
        found = by_name.get(rel, [])
        if len(found) > 1:
            return fail("cpio に %s が複数あります。直接適用では"
                        "扱えません" % rel)
        want_mode = (0o040000 if kind == "d" else 0o100000) | mode
        if found:
            entry = found[0]
            if (entry[1][1] & 0o170000) != (want_mode & 0o170000):
                return fail("cpio の %s と overlay で種類が違います" % rel,
                            RERUN)
            # ディレクトリのリンク数は、ハードリンクでなくても 2 以上になる
            if kind == "f" and entry[1][4] > 1:
                return fail("cpio の %s はハードリンクです。直接適用では"
                            "扱えません" % rel, RERUN)
            # Buildroot が付けた権限(/tmp の 1777、/etc/shadow の 0600 など)は
            # 残し、ファイルの実行ビットだけを overlay に合わせる
            if kind == "f":
                old = entry[1][1]
                entry[1][1] = old & ~0o111
                if mode & 0o111:
                    entry[1][1] |= (old & 0o444) >> 2
                entry[2] = data
            print("rootfs.cpio を更新: %s" % rel)
            continue
        parent = by_name.get(rel.rpartition("/")[0], [])
        ref = parent[0][1] if parent else (
            entries[0][1] if entries else [0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0])
        fields = [next_ino, want_mode, ref[2], ref[3],
                  2 if kind == "d" else 1, ref[5],
                  0, 0, 0, 0, 0, 0, 0]
        next_ino += 1
        entry = [rel, fields, data if kind == "f" else b""]
        entries.append(entry)
        by_name[rel] = [entry]
        print("rootfs.cpio へ追加: %s" % rel)
    try:
        write_cpio(cpio_out, entries)
    except OSError as e:
        return fail(str(e))
    return 0


def main(argv):
    if len(argv) == 4 and argv[1] == "manifest":
        try:
            sys.stdout.write(manifest(argv[2], argv[3]))
        except (OSError, ValueError) as e:
            return fail(str(e))
        return 0
    if len(argv) == 5 and argv[1] == "check":
        return do_check(argv[2], argv[3], argv[4])
    if len(argv) == 5 and argv[1] == "check-base":
        return do_check_base(argv[2], argv[3], argv[4])
    if len(argv) == 7 and argv[1] == "apply":
        return do_apply(argv[2], argv[3], argv[4], argv[5], argv[6])
    if len(argv) == 5 and argv[1] == "apply-all":
        return do_apply_all(argv[2], argv[3], argv[4])
    print("usage: apply_rootfs_overlay.py "
          "manifest OVERLAY DEFCONFIG | check STAMP OVERLAY DEFCONFIG | "
          "check-base STAMP OVERLAY DEFCONFIG | "
          "apply STAMP OVERLAY DEFCONFIG CPIO_IN CPIO_OUT | "
          "apply-all OVERLAY CPIO_IN CPIO_OUT", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv))
