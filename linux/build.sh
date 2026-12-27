#!/bin/bash
# SPDX-License-Identifier: GPL-2.0-only
# DP10 用 Linux のビルド(WSL)。取得物・ソース・生成物は $LX に置き、リポジトリには入れない。
# 最上位の `make rootfs`、`make kernel`、`make kimg` から呼ぶ(make と同じ変数 O、LX を使う)。
# usage: bash linux/build.sh [toolchain|rootfs|kernel|kimg|all]   (既定 all)
#   toolchain: Buildroot で sh4aeb + musl のツールチェーンと BusyBox の rootfs(cpio)を作る(初回は 1 時間前後)
#   rootfs   : rootfs-overlay の追加・変更を既存の rootfs.cpio へ適用して鮮度記録を更新する
#   kernel   : Linux を展開し、overlay と patches を当て、tinyconfig + configs/dp10.fragment でビルドして vmlinux.bin を作る
#   kimg     : vmlinux.bin にローダ用ヘッダを付けて $OUT/dp10.kimg を作る
# 版・取得元・チェックサムは third_party/deps.lock(一覧は third_party/DEPENDENCIES.md)から読む。
set -euo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
TOP=$(cd "$HERE/.." && pwd)
O=${O:-$TOP/build}
LX=${LX:-$O/linux}
# shellcheck source=/dev/null
. "$TOP/third_party/deps.lock"
KVER=$LINUX_VERSION
BRVER=$BUILDROOT_VERSION
SHA256_KERNEL=$LINUX_SHA256
SHA256_BUILDROOT=$BUILDROOT_SHA256
BR_OUT=$LX/out-br
ROOTFS_STAMP=$BR_OUT/.rootfs-stamp
ROOTFS_BASE=$BR_OUT/.rootfs-base
KSRC=$LX/dp10/linux
OUT=${OUT:-$LX/out}
export PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin   # Windows 側の PATH(空白入り)を持ち込まない
what=${1:-all}

fetch() {
    local url=$1 file=$2 sha256=$3
    [ -f "$LX/$file" ] || (mkdir -p "$LX" && curl -sSfL -o "$LX/$file" "$url")
    echo "$sha256  $LX/$file" | sha256sum -c - || { echo "sha256 mismatch: $LX/$file (delete it and retry)" >&2; exit 1; }
}

# rootfs の記録は 2 つあり、どちらも buildroot defconfig と rootfs-overlay の SHA-256 である。
#   .rootfs-stamp: 完成した rootfs.cpio の中身。kernel で照合し、記録が無いか違えば止める。
#                  overlay が rootfs に入るのは toolchain と rootfs の実行時だけなので、照合しないと
#                  古い inittab などを内蔵したまま気付かずビルドが進む。
#   .rootfs-base : Buildroot の出力先($BR_OUT)に入れたもの。make の前に書き、make が失敗しても残す。
#                  増分の再実行では、外したパッケージと overlay から消したファイルが出力先に残るので、
#                  それらがあれば toolchain と rootfs を止める。
rootfs_records() {   # manifest 以外の副命令に、記録・overlay・defconfig を渡す
    python3 "$HERE/apply_rootfs_overlay.py" "$1" "$2" "$HERE/rootfs-overlay" "$HERE/configs/buildroot_dp10_defconfig" "${@:3}"
}

write_rootfs_record() {
    # 書けなかったときに空の記録を残さないよう、別名で書いてから置き換える
    python3 "$HERE/apply_rootfs_overlay.py" manifest "$HERE/rootfs-overlay" "$HERE/configs/buildroot_dp10_defconfig" > "$1.tmp"
    mv "$1.tmp" "$1"
}

check_rootfs_stamp() {
    if ! rootfs_records check "$ROOTFS_STAMP"; then
        echo "rootfs.cpio($BR_OUT/images/rootfs.cpio)が今の rootfs-overlay・defconfig と合いません" >&2
        echo "make rootfs を実行してください(O か LX を指定していれば同じ指定で)。直接反映できない変更なら、そこで止まって方法を表示します" >&2
        exit 1
    fi
}

# 引数は apply_rootfs_overlay.py の終了コード。3 は $BR_OUT を消せば直る違い、4 は、土台のリンクを
# 通常のファイルで置き換えるなど、Buildroot を再実行すれば直る違い。それ以外は、
# 消しても直らないので(overlay のシンボリックリンクなど)、表示済みの理由だけで止まる
stop_rootfs() {
    [ "$1" -ne 3 ] || stop_rebuild
    [ "$1" -ne 4 ] || echo "make toolchain を再実行してください($BR_OUT は消さなくてよい)" >&2
    exit 1
}

stop_rebuild() {
    echo "$BR_OUT を消してから make toolchain で作り直してください(自動では消しません。1 時間前後かかります)" >&2
    exit 1
}

# overlay の追加・変更を、既存の rootfs.cpio へ直接適用して記録を更新する。
do_rootfs() {
    local cpio=$BR_OUT/images/rootfs.cpio used=$LX/buildroot-$BRVER/configs/buildroot_dp10_defconfig
    [ -f "$cpio" ] || { echo "rootfs.cpio が無い: $cpio(先に make toolchain)" >&2; exit 1; }
    if [ -f "$ROOTFS_BASE" ]; then
        rootfs_records check-base "$ROOTFS_BASE" || stop_rootfs $?
    else
        # 記録を付ける前の版で作った rootfs。defconfig は、そのとき Buildroot へ写したものと比べる
        cmp -s "$used" "$HERE/configs/buildroot_dp10_defconfig" || { echo "rootfs の記録が無く、作ったときの defconfig($used)も今のものと一致しません" >&2; stop_rebuild; }
        echo "rootfs の記録がありません。overlay の全件を適用して記録を作ります。以前に overlay から消したファイルは残ることがあります" >&2
    fi
    if [ -f "$ROOTFS_STAMP" ]; then
        rootfs_records apply "$ROOTFS_STAMP" "$cpio" "$cpio.tmp" || stop_rootfs $?
    else
        python3 "$HERE/apply_rootfs_overlay.py" apply-all "$HERE/rootfs-overlay" "$cpio" "$cpio.tmp" || stop_rootfs $?
    fi
    mv "$cpio.tmp" "$cpio"
    write_rootfs_record "$ROOTFS_BASE"
    write_rootfs_record "$ROOTFS_STAMP"
}

do_toolchain() {
    if [ -f "$ROOTFS_BASE" ]; then
        rootfs_records check-base "$ROOTFS_BASE" || stop_rootfs $?
    elif [ -f "$BR_OUT/images/rootfs.cpio" ]; then
        echo "$BR_OUT に rootfs の記録がありません。この検査より前に作ったものなら、make rootfs で記録を作れます" >&2
        exit 1
    elif [ -e "$BR_OUT/.config" ]; then
        echo "$BR_OUT は途中までで、rootfs の記録がありません" >&2
        stop_rebuild
    fi
    fetch "$BUILDROOT_URL" "buildroot-$BRVER.tar.xz" "$SHA256_BUILDROOT"
    [ -d "$LX/buildroot-$BRVER" ] || tar -C "$LX" -xf "$LX/buildroot-$BRVER.tar.xz"
    cp "$HERE/configs/buildroot_dp10_defconfig" "$LX/buildroot-$BRVER/configs/"
    mkdir -p "$BR_OUT"
    rm -f "$ROOTFS_STAMP"   # make が途中で失敗したら、完成の記録は無いままにする
    write_rootfs_record "$ROOTFS_BASE"
    make -C "$LX/buildroot-$BRVER" O="$BR_OUT" buildroot_dp10_defconfig
    # rootfs のオーバーレイ(inittab など)は作業コピーの絶対パスが要るので、ここで足す
    echo "BR2_ROOTFS_OVERLAY=\"$HERE/rootfs-overlay\"" >> "$BR_OUT/.config"
    make -C "$BR_OUT" olddefconfig
    make -C "$BR_OUT" -j"$(nproc)"
    # overlay の全件が入っていることを確かにしてから記録を書く
    python3 "$HERE/apply_rootfs_overlay.py" apply-all "$HERE/rootfs-overlay" "$BR_OUT/images/rootfs.cpio" "$BR_OUT/images/rootfs.cpio.tmp"
    mv "$BR_OUT/images/rootfs.cpio.tmp" "$BR_OUT/images/rootfs.cpio"
    write_rootfs_record "$ROOTFS_STAMP"
}

# 展開済みソースに使った版・tarball・パッチの SHA-256 と、overlay のファイル名の一覧。
# prep_kernel が記録し、do_kernel が次のビルドで照合する。版・tarball・パッチが違えば、
# 古いソースへ新しいパッチが当たらないままビルドが進むのを防ぐため、make clean が要ることを
# 表示して止める(自動では消さない)。overlay は毎回同期するので中身の変更と追加では止めず、
# 同期では古いファイルが残る削除のときだけ止める。
prep_stamp() {
    echo "linux $KVER $SHA256_KERNEL"
    (cd "$HERE" && find patches -type f | LC_ALL=C sort | xargs sha256sum)
}

overlay_files() {
    (cd "$HERE" && find overlay -type f | LC_ALL=C sort)
}

write_prep_stamp() {
    { prep_stamp; echo "overlay-files:"; overlay_files; } > "$(dirname "$KSRC")/.prep-stamp"
}

check_prep_stamp() {
    local stamp_file="$(dirname "$KSRC")/.prep-stamp" now recorded missing
    if [ ! -f "$stamp_file" ]; then
        echo "展開済みのカーネルソース($KSRC)の記録($stamp_file)がありません。展開が途中で失敗したか、記録の無い古いソースです" >&2
        echo "make clean してから、もう一度実行してください(自動では消しません)" >&2
        exit 1
    fi
    now=$(prep_stamp)
    recorded=$(sed '/^overlay-files:$/,$d' "$stamp_file")
    if [ "$now" != "$recorded" ]; then
        echo "展開済みのカーネルソース($KSRC)に使った版・tarball・パッチが、今のものと違います:" >&2
        diff <(echo "$recorded") <(echo "$now") >&2 || true
        echo "make clean してから、もう一度実行してください(自動では消しません)" >&2
        exit 1
    fi
    missing=$(LC_ALL=C comm -23 <(sed -n '/^overlay-files:$/,$p' "$stamp_file" | tail -n +2) <(overlay_files))
    if [ -n "$missing" ]; then
        echo "overlay から消えたファイルが、展開済みのカーネルソース($KSRC)に残っています:" >&2
        echo "$missing" >&2
        echo "make clean してから、もう一度実行してください(自動では消しません)" >&2
        exit 1
    fi
}

# dp10.fragment の各行が最終の .config に残ったか確かめる。残っていなければ、
# 依存関係で落とされた設定に気付かないままビルドが進むので、行を表示して止める。
check_fragment() {
    local config=$1 line missing=0
    while IFS= read -r line || [ -n "$line" ]; do
        case $line in
            CONFIG_*=* | '# CONFIG_'*' is not set')
                grep -qxF "$line" "$config" || { echo "dp10.fragment の行が .config に残っていません: $line" >&2; missing=1; }
                ;;
        esac
    done < "$HERE/configs/dp10.fragment"
    [ "$missing" -eq 0 ] || exit 1
}

prep_kernel() {
    # 記録は最後まで終わってから書く。途中で失敗したら記録の無いままにし、次の実行で
    # 不完全なソースのままビルドが進まないようにする(前の記録も先に消す)
    rm -f "$(dirname "$KSRC")/.prep-stamp"
    fetch "$LINUX_URL" "linux-$KVER.tar.xz" "$SHA256_KERNEL"
    mkdir -p "$(dirname "$KSRC")"
    tar -C "$(dirname "$KSRC")" -xf "$LX/linux-$KVER.tar.xz"
    mv "$(dirname "$KSRC")/linux-$KVER" "$KSRC"
    cd "$KSRC"
    for p in "$HERE"/patches/*.patch; do patch -p1 -s < "$p"; done
    cp -a "$HERE/overlay/." "$KSRC/"
    write_prep_stamp
}

do_kernel() {
    [ -x "$BR_OUT/host/bin/sh4aeb-buildroot-linux-musl-gcc" ] || { echo "toolchain が無い: $BR_OUT(先に bash linux/build.sh toolchain。または LX に作成済みの場所を指定)" >&2; exit 1; }
    # 古い rootfs を内蔵しないよう、カーネル側の照合より先に止める
    check_rootfs_stamp
    # 途中で失敗した展開も含め、ソースがあれば必ず照合する(記録が無ければ止まる)
    if [ -e "$KSRC" ]; then
        check_prep_stamp
    else
        prep_kernel
    fi
    cd "$KSRC"
    # overlay だけは、展開済みのソースへも毎回同期する(開発中の再ビルド)。
    # 記録は同期の前に書く。同期が途中で失敗しても、コピー済みのファイルを後で消したことが分かる
    write_prep_stamp
    cp -a "$HERE/overlay/." "$KSRC/"
    export ARCH=sh CROSS_COMPILE="$BR_OUT/host/bin/sh4aeb-buildroot-linux-musl-"
    mkdir -p "$OUT"
    cp "$BR_OUT/images/rootfs.cpio" "$OUT/rootfs.cpio"
    make O="$OUT/kbuild" tinyconfig
    "$KSRC/scripts/kconfig/merge_config.sh" -m -O "$OUT/kbuild" "$OUT/kbuild/.config" "$HERE/configs/dp10.fragment" > /dev/null
    echo "CONFIG_INITRAMFS_SOURCE=\"$OUT/rootfs.cpio\"" >> "$OUT/kbuild/.config"
    make O="$OUT/kbuild" olddefconfig
    check_fragment "$OUT/kbuild/.config"
    make O="$OUT/kbuild" -j"$(nproc)" vmlinux
    "${CROSS_COMPILE}objcopy" -O binary -R .note -R .comment -S "$OUT/kbuild/vmlinux" "$OUT/vmlinux.bin"
    ls -l "$OUT/vmlinux.bin"
}

do_kimg() {
    # vmlinux.bin(objcopy -O binary)は最初の節 .empty_zero_page(= _text)から始まる。ゼロページはその先頭の 4 KiB。エントリは _stext
    local nm=${BR_OUT}/host/bin/sh4aeb-buildroot-linux-musl-nm
    local text entry text_phys
    text=$($nm "$OUT/kbuild/vmlinux" | awk '$3=="_text"{print "0x"$1}')
    entry=$($nm "$OUT/kbuild/vmlinux" | awk '$3=="_stext"{print "0x"$1}')
    text_phys=$(printf '0x%08x' $(( text & 0x1fffffff )))
    python3 "$TOP/tools/mkkimg.py" "$OUT/vmlinux.bin" "$text_phys" "$entry" "$text_phys" "${KCMDLINE:-console=tty0 rdinit=/init}" "$OUT/dp10.kimg"
}

case $what in
    toolchain) do_toolchain ;;
    rootfs) do_rootfs ;;
    kernel) do_kernel ;;
    kimg) do_kimg ;;
    all) do_toolchain; do_kernel; do_kimg ;;
    *) echo "usage: $0 [toolchain|rootfs|kernel|kimg|all]"; exit 2 ;;
esac
