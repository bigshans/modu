#!/usr/bin/env bash
# 统一构建脚本：移动端（Android APK）与 Arch 端（预编译包）。
#
#   ./build.sh android            分 ABI 的 release APK + universal APK
#   ./build.sh android --split    只要分 ABI 的三个
#   ./build.sh android --universal 只要 universal 那个
#   ./build.sh arch               构建 linux release + 打成 pacman 包
#   ./build.sh all                android（全部）+ arch
#
# 常用选项（放在子命令后面）：
#   --suffix dev      版本名后加后缀，产物形如 modu-1.1.4-dev-linux-x64.tar.gz
#   --pkgrel N        Arch 包的 pkgrel（默认 1）
#   --clean           构建前 flutter clean（默认不 clean，增量最快）
#
# 环境变量：
#   DRY_RUN=1         只打印要执行的命令
#
# 产物统一放 dist/；中间产物（tarball、makepkg 的 src/pkg）全在临时目录里，
# 跑完就删，不在仓库里留垃圾。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT"

DIST="$ROOT/dist"
TMP=""
CLEAN=0
PKGREL=1
SUFFIX=""
ANDROID_PARTS=()   # split / universal

log()  { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m!!\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31mxx\033[0m %s\n' "$*" >&2; exit 1; }

run() {
  if [[ "${DRY_RUN:-0}" == "1" ]]; then
    printf '  $ %s\n' "$*"
    return 0
  fi
  "$@"
}

cleanup() {
  if [[ -n "$TMP" && -d "$TMP" ]]; then rm -rf "$TMP"; fi
}
trap cleanup EXIT

# ---------------------------------------------------------------- 版本

read_version() {
  local raw
  raw="$(awk -F': ' '/^version:/{print $2; exit}' pubspec.yaml | tr -d '[:space:]')"
  [[ -n "$raw" ]] || die "读不到 pubspec.yaml 里的 version"
  VERSION="${raw%%+*}"      # 1.1.4+6 -> 1.1.4
  BUILD_NUM="${raw##*+}"    # 1.1.4+6 -> 6
  [[ "$BUILD_NUM" == "$VERSION" ]] && BUILD_NUM=""
  # --suffix dev -> -dev
  if [[ -n "$SUFFIX" && "$SUFFIX" != -* ]]; then SUFFIX="-$SUFFIX"; fi
  NAME_VER="$VERSION$SUFFIX"
}

# ---------------------------------------------------------------- Android

build_android() {
  log "Android $NAME_VER（versionCode ${BUILD_NUM:-auto}）"
  run mkdir -p "$DIST"

  local parts=("${ANDROID_PARTS[@]}")
  if [[ ${#parts[@]} -eq 0 ]]; then parts=(split universal); fi

  for part in "${parts[@]}"; do
    case "$part" in
      split)
        log "flutter build apk --split-per-abi"
        run flutter build apk --release --split-per-abi
        for abi in arm64-v8a armeabi-v7a x86_64; do
          local src="build/app/outputs/flutter-apk/app-$abi-release.apk"
          [[ "${DRY_RUN:-0}" == "1" ]] || [[ -f "$src" ]] || die "没找到 $src"
          run cp "$src" "$DIST/modu-$NAME_VER-$abi.apk"
        done
        ;;
      universal)
        log "flutter build apk --release（universal）"
        run flutter build apk --release
        run cp build/app/outputs/flutter-apk/app-release.apk \
               "$DIST/modu-$NAME_VER-universal.apk"
        ;;
      *) die "未知的 android 目标：$part" ;;
    esac
  done
}

# ---------------------------------------------------------------- Arch

build_arch() {
  # pacman 的 pkgver 里不能出现 '-'，1.1.4-dev 写成 1.1.4.dev
  local arch_ver="${NAME_VER//-/.}"
  log "Arch 包 $arch_ver-$PKGREL（先 flutter build linux --release）"
  command -v makepkg >/dev/null || die "没有 makepkg，这台机器不像 Arch"
  run flutter build linux --release

  local release_dir="build/linux/x64/release"
  local tarball="modu-$NAME_VER-linux-x64.tar.gz"
  run mkdir -p "$DIST"

  log "打包 $tarball"
  if [[ "${DRY_RUN:-0}" == "1" ]]; then
    printf '  $ tar -C %s -czf %s bundle\n' "$release_dir" "$DIST/$tarball"
    # 后面几步都依赖真实文件，dry-run 到此为止
    return 0
  fi
  tar -C "$release_dir" -czf "$DIST/$tarball" bundle

  # makepkg 必须在有 PKGBUILD 的目录里跑，而且会往那儿写 src/ pkg/ *.pkg.tar.zst，
  # 所以整个打包过程搬到临时目录里做，仓库里只留 dist 里的成品。
  TMP="$(mktemp -d)"
  local work="$TMP/modu"
  mkdir -p "$work"
  cp packaging/arch/PKGBUILD packaging/arch/modu.desktop README.md "$work/"
  cp packaging/arch/icons/*.png "$work/"
  cp "$DIST/$tarball" "$work/"

  # pkgver / pkgrel 跟着 pubspec 走
  sed -i \
    -e "s/^pkgver=.*/pkgver=$arch_ver/" \
    -e "s/^pkgrel=.*/pkgrel=$PKGREL/" \
    "$work/PKGBUILD"

  log "makepkg -f（在临时目录 $work）"
  ( cd "$work" && makepkg -f ) || die "makepkg 失败"

  local pkg
  pkg="$(find "$work" -maxdepth 1 -name "modu-$arch_ver-$PKGREL-*.pkg.tar.zst" -print -quit)"
  [[ -n "$pkg" ]] || die "makepkg 跑完了但没找到包"
  cp "$pkg" "$DIST/"
  log "装：sudo pacman -U $DIST/$(basename "$pkg")"
}

# ---------------------------------------------------------------- main

usage() {
  awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"
  exit "${1:-0}"
}

cmd=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    android|arch|all) cmd="$1" ;;
    --split)     ANDROID_PARTS+=(split) ;;
    --universal) ANDROID_PARTS+=(universal) ;;
    --suffix)    SUFFIX="${2:-}"; shift ;;
    --pkgrel)    PKGREL="${2:-1}"; shift ;;
    --clean)     CLEAN=1 ;;
    --no-clean)  CLEAN=0 ;;  # 老写法，兼容一下
    -h|--help)   usage 0 ;;
    *) die "不认识的参数：$1（-h 看用法）" ;;
  esac
  shift
done
[[ -n "$cmd" ]] || usage 1

read_version
log "modu $NAME_VER（build ${BUILD_NUM:-?}）→ $DIST"

# 默认不 clean：flutter clean 会把 .dart_tool 一起删掉，sqlite3 的预编译 .so 也得重下
# （那次下载偶尔会握手失败），增量构建既快又不用碰网络。
if [[ "$CLEAN" == "1" && "${DRY_RUN:-0}" != "1" ]]; then
  log "flutter clean"
  flutter clean >/dev/null
fi
if [[ "${DRY_RUN:-0}" != "1" ]]; then
  flutter pub get >/dev/null
fi

case "$cmd" in
  android) build_android ;;
  arch)    build_arch ;;
  all)     build_android; build_arch ;;
esac

log "完成，产物在 $DIST"
if [[ "${DRY_RUN:-0}" != "1" ]]; then
  ls -1t "$DIST" | head -n 8 | sed 's/^/    /'
fi
