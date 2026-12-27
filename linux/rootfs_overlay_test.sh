#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# rootfs の鮮度検査のホスト試験。make check-rootfs で実行する。
# 作業コピーの写しと偽の Buildroot を一時フォルダに置き、build.sh の toolchain と rootfs と、
# 照合だけを動かす。取得・コンパイルはしない。cpio と python3 が要る。
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
command -v cpio > /dev/null || { echo "cpio が要ります" >&2; exit 1; }
W=$(mktemp -d)
trap 'rm -r -- "$W"' EXIT
export PYTHONDONTWRITEBYTECODE=1
unset O OUT

mkdir -p "$W/top/linux/configs" "$W/top/third_party" "$W/lx/buildroot-test/configs" "$W/dl/buildroot-test"
cp "$HERE/build.sh" "$HERE/apply_rootfs_overlay.py" "$W/top/linux/"
cp "$HERE/configs/buildroot_dp10_defconfig" "$W/top/linux/configs/"
cp -r "$HERE/rootfs-overlay" "$W/top/linux/"

# 偽の Buildroot: 本物と同じく、overlay を target/ へ重ねて(消えたものは消さずに)cpio を作る
cat > "$W/lx/buildroot-test/Makefile" <<'M'
buildroot_dp10_defconfig:
	cp configs/buildroot_dp10_defconfig $(O)/.config
	printf 'olddefconfig:\nall:\n\tsh $(CURDIR)/fake.sh $$(CURDIR)\n' > $(O)/Makefile
	sed -i '1i .DEFAULT_GOAL := all' $(O)/Makefile
M
cat > "$W/lx/buildroot-test/fake.sh" <<'M'
set -e
cd "$1"
[ ! -e "$1/../fail" ] || exit 1
mkdir -p target/etc/init.d target/bin target/tmp images host/bin
[ -e target/etc/shadow ] || echo base > target/etc/shadow
[ -e target/bin/vi ] || ln -s busybox target/bin/vi
[ -e target/bin/busybox ] || echo busybox > target/bin/busybox
[ -e target/etc/inittab ] || echo base > target/etc/inittab
overlay=$(sed -n 's/^BR2_ROOTFS_OVERLAY="\(.*\)"$/\1/p' .config)
cp -r --remove-destination "$overlay/." target/
find target -depth -name "*~" -exec rm -r {} +
chmod 1777 target/tmp; chmod 600 target/etc/shadow    # 本物は device_table.txt に従う
(cd target && find . | LC_ALL=C sort | cpio --quiet -o -H newc) > images/rootfs.cpio
printf '#!/bin/sh\n' > host/bin/sh4aeb-buildroot-linux-musl-gcc
chmod +x host/bin/sh4aeb-buildroot-linux-musl-gcc
M
tar -C "$W/dl" -cJf "$W/lx/buildroot-test.tar.xz" buildroot-test
sha=$(sha256sum "$W/lx/buildroot-test.tar.xz" | cut -d' ' -f1)
# カーネルの SHA-256 は偽なので、照合を通った kernel は取得物の照合で必ず止まる
printf 'x' > "$W/lx/linux-test.tar.xz"
cat > "$W/top/third_party/deps.lock" <<M
LINUX_VERSION=test
LINUX_URL=file:///nonexistent
LINUX_SHA256=0000000000000000000000000000000000000000000000000000000000000000
BUILDROOT_VERSION=test
BUILDROOT_URL=file:///nonexistent
BUILDROOT_SHA256=$sha
M

OV=$W/top/linux/rootfs-overlay
BR=$W/lx/out-br
CPIO=$BR/images/rootfs.cpio
n=0
build() { LX="$W/lx" bash "$W/top/linux/build.sh" "$1" > "$W/log" 2>&1; }
ok() { n=$((n + 1)); echo "ok $n - $1"; }
ng() { echo "NG - $1" >&2; cat "$W/log" >&2; exit 1; }
pass() { if build "$1"; then ok "$2"; else ng "$2"; fi; }
stops() { # 段階、出力にあるはずの文、名前
    if build "$1"; then ng "$3"; fi
    if grep -qF -- "$2" "$W/log"; then ok "$3"; else ng "$3"; fi
}
fresh="sha256 mismatch: $W/lx/linux-test.tar.xz"
stale="今の rootfs-overlay・defconfig と合いません"
content() { cpio --quiet -i --to-stdout "$1" < "$CPIO" 2> /dev/null; }
same() { # cpio 内の名前、比べるファイル、名前
    if [ "$(content "$1")" = "$(cat "$2")" ]; then ok "$3"; else ng "$3"; fi
}

stops rootfs "rootfs.cpio が無い" "rootfs.cpio が無ければ rootfs は止まる"
pass toolchain "toolchain が通る(リンク数が 2 以上のディレクトリを含む cpio)"
same etc/inittab "$OV/etc/inittab" "overlay が土台のファイルを置き換える"
stops kernel "$fresh" "作った直後は kernel の照合を通る"
sum=$(sha256sum < "$CPIO")
pass rootfs "変更が無くても rootfs は通る"
if [ "$sum" = "$(sha256sum < "$CPIO")" ]; then ok "変更が無ければ cpio は変わらない"; else ng "cpio が変わった"; fi

echo '# changed' >> "$OV/etc/inittab"
mkdir "$OV/etc/new.d"
echo new > "$OV/etc/new.d/run.sh"
chmod +x "$OV/etc/new.d/run.sh"
mkdir "$OV/etc/a b"
echo space > "$OV/etc/a b/c d"
echo backup > "$OV/etc/inittab~"
mkdir "$OV/etc/old~" "$OV/tmp"
echo backup > "$OV/etc/old~/f"
echo t > "$OV/tmp/t"
echo secret > "$OV/etc/shadow"
stops kernel "$stale" "overlay を変えると kernel は止まる"
pass rootfs "rootfs で変更と追加を適用できる"
same etc/inittab "$OV/etc/inittab" "変更が入る"
same etc/new.d/run.sh "$OV/etc/new.d/run.sh" "追加が入る"
if cpio --quiet -itv < "$CPIO" 2> /dev/null | grep -q '^-rwxr-xr-x .*etc/new.d/run.sh$'; then ok "実行ビットが入る"; else ng "実行ビット"; fi
stops kernel "$fresh" "適用した後は kernel の照合を通る"

same "etc/a b/c d" "$OV/etc/a b/c d" "空白を含む名前が入り、記録を読み戻せる"
if cpio --quiet -it < "$CPIO" 2> /dev/null | grep -q '~'; then ng "エディタの控え"; else ok "エディタの控えは入らない"; fi

mode() { # 行頭のモード、cpio 内の名前、名前
    if cpio --quiet -itv "$2" < "$CPIO" 2> /dev/null | grep -q "^$1 "; then ok "$3"; else ng "$3"; fi
}
same etc/shadow "$OV/etc/shadow" "権限の付いたファイルの中身を置き換える"
mode -rw------- etc/shadow "rootfs の後も /etc/shadow は 0600 のまま"
mode drwxrwxrwt tmp "rootfs の後も /tmp は 1777 のまま"

echo '#!/bin/sh' > "$OV/etc/vi"
mkdir "$OV/bin"
mv "$OV/etc/vi" "$OV/bin/vi"
stops rootfs "make toolchain を再実行してください" "土台のリンクを置き換えるときは、toolchain の再実行を案内する"
if grep -qF "$BR を消してから" "$W/log"; then ng "要らない削除を案内した"; fi
pass toolchain "案内どおり toolchain を再実行できる"
same bin/vi "$OV/bin/vi" "土台のリンクが置き換わる"
mode -rw------- etc/shadow "toolchain の後も /etc/shadow は 0600 のまま"
mode drwxrwxrwt tmp "toolchain の後も /tmp は 1777 のまま"
stops kernel "$fresh" "置き換えた後は kernel の照合を通る"

mv "$OV" "$W/overlay"
stops toolchain "rootfs-overlay" "overlay を読めないと toolchain は止まる"
if grep -qE "消えたファイル|$BR を消してから" "$W/log"; then ng "読めない overlay を、消えたファイルと扱った"; fi
mv "$W/overlay" "$OV"

ln -s inittab "$OV/etc/link"
for s in kernel rootfs toolchain; do
    stops "$s" "etc/link は通常ファイルでもディレクトリでも" "overlay にシンボリックリンクがあると $s は止まる"
    if grep -qF "$BR を消してから" "$W/log"; then ng "$s が、直らない削除を案内した"; fi
done
rm "$OV/etc/link"

chmod -x "$OV/etc/new.d/run.sh"
stops kernel "$stale" "実行ビットの変更でも kernel は止まる"
chmod +x "$OV/etc/new.d/run.sh"
pass toolchain "追加・変更だけなら toolchain を再実行できる"

rm "$OV/etc/new.d/run.sh"
stops kernel "$stale" "overlay から消すと kernel は止まる"
stops rootfs "$BR を消してから" "消したファイルは rootfs では適用できない"
stops toolchain "$BR を消してから" "消したファイルが残る toolchain の再実行は止まる"
stops kernel "$stale" "止まった後も kernel は通らない"
echo new > "$OV/etc/new.d/run.sh"
chmod +x "$OV/etc/new.d/run.sh"

echo '# changed' >> "$W/top/linux/configs/buildroot_dp10_defconfig"
stops kernel "$stale" "defconfig を変えると kernel は止まる"
stops rootfs "$BR を消してから" "defconfig の変更は rootfs では適用できない"
stops toolchain "$BR を消してから" "defconfig を変えた toolchain の再実行は止まる"
rm -r -- "$BR"
pass toolchain "出力先を消せば toolchain で作り直せる"
stops kernel "$fresh" "作り直した後は kernel の照合を通る"

# 途中で失敗した toolchain
fail_toolchain() {
    touch "$W/lx/fail"
    if build toolchain; then ng "失敗する toolchain"; fi
    rm "$W/lx/fail"
}
fail_toolchain
stops kernel "の記録" "toolchain が途中で失敗すると完成の記録が残らず kernel は止まる"
pass toolchain "失敗した toolchain は、変更が無ければ再実行できる"
fail_toolchain
mv "$OV/etc/new.d" "$W/new.d"
stops toolchain "$BR を消してから" "失敗の後に overlay から消しても toolchain は止まる"
stops rootfs "$BR を消してから" "失敗の後に overlay から消しても rootfs は止まる"
mv "$W/new.d" "$OV/etc/new.d"
pass rootfs "失敗の後でも、rootfs.cpio があれば rootfs で復旧できる"
stops kernel "$fresh" "復旧した後は kernel の照合を通る"

# この検査より前に作った、記録の無い out-br
rm "$BR/.rootfs-stamp" "$BR/.rootfs-base"
stops toolchain "make rootfs で記録を作れます" "記録の無い out-br では toolchain は止まる"
cp "$W/top/linux/configs/buildroot_dp10_defconfig" "$W/defconfig"
echo '# changed again' >> "$W/top/linux/configs/buildroot_dp10_defconfig"
stops rootfs "$BR を消してから" "記録が無く defconfig が違えば rootfs は止まる"
mv "$W/defconfig" "$W/top/linux/configs/buildroot_dp10_defconfig"
pass rootfs "記録が無く defconfig が同じなら rootfs で記録を作れる"
stops kernel "$fresh" "記録を作った後は kernel の照合を通る"
pass toolchain "記録を作った後は toolchain を再実行できる"
mv "$BR/.rootfs-base" "$W/base"
mv "$CPIO" "$W/cpio"
stops toolchain "$BR を消してから" "記録も rootfs.cpio も無い途中の out-br では toolchain は止まる"
mv "$W/base" "$BR/.rootfs-base"
mv "$W/cpio" "$CPIO"
echo broken > "$BR/.rootfs-stamp"
stops kernel "記録の形式が分かりません" "壊れた記録では kernel は止まる"
echo "$n 件すべて合格"
