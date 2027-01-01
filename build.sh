#!/usr/bin/env bash
#
# build.sh — build + .deb packaging of llama.cpp (Vulkan) for MI50-on-RPi5.
#
# Usage:
#   ./build.sh              build (x86 -> arm64 cross by default; native on aarch64)
#   ./build.sh --deb        build + assemble llama-cpp-vulkan_<ver>_arm64.deb
#   ./build.sh --clean      remove build artifacts (build/sysroot is kept)
#
# Options:
#   --tag REF       tag to build (default: latest release)
#   --print-latest  resolve the latest release tag, print it, exit
#   --native        force a native build
#   --jobs N        parallelism (default: half of the cores, keeps the machine usable)
#   --out DIR       artifact directory (default: build/out)
#   --reuse         reuse an existing clone (skip fetch)
#
# Env: REF, HF_UI_VERSION, SYSROOT, CPU, DEB_KEYRING_DIR
#
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
BUILD_DIR="$HERE/build"
SYSROOT_DIR="${SYSROOT:-$HERE/build/sysroot}"

REF="${REF:-latest}"
HF_UI_VERSION="${HF_UI_VERSION:-}"
NATIVE=0
DEB=0
CLEAN=0
REUSE=0
PRINT_LATEST=0
JOBS=""
OUT_DIR_OPT=""

die()  { echo "error: $*" >&2; exit 1; }
note() { echo "==> $*"; }

usage() { awk 'NR<3{next} /^#/{sub(/^# ?/,""); print; next} {exit}' "${BASH_SOURCE[0]}"; }

while [ $# -gt 0 ]; do
  case "$1" in
    --deb)          DEB=1 ;;
    --native)       NATIVE=1 ;;
    --clean)        CLEAN=1 ;;
    --reuse)        REUSE=1 ;;
    --print-latest) PRINT_LATEST=1 ;;
    --tag)          REF="${2:?--tag needs REF}"; shift ;;
    --jobs)         JOBS="${2:?--jobs needs N}"; shift ;;
    --out)          OUT_DIR_OPT="${2:?--out needs DIR}"; shift ;;
    -h|--help)      usage; exit 0 ;;
    *) die "unknown option: $1 (see --help)" ;;
  esac
  shift
done

REPO="https://github.com/ggml-org/llama.cpp"
SRC="$BUILD_DIR/src"
OUT_DIR="$BUILD_DIR/out"
PKG="llama-cpp-vulkan"
UI_CMAKE=(-DLLAMA_BUILD_UI=OFF -DLLAMA_USE_PREBUILT_UI=ON)
PKG_DESC="llama.cpp Vulkan inference server (MI50 on RPi5)
 llama.cpp built with the Vulkan (RADV) backend and the embedded Llama Chat UI,
 for the MI50-on-Raspberry-Pi-5 box. Ships llama-server + CLI tools, the
 llama-cpp.service unit, and the router preset
 /etc/llama-cpp/models.ini."
[ -n "$OUT_DIR_OPT" ] && OUT_DIR="$OUT_DIR_OPT"

if [ "$CLEAN" = 1 ]; then
  rm -rf "$SRC" "$OUT_DIR"
  rm -f "$BUILD_DIR/toolchain-aarch64.cmake"
  note "cleaned build artifacts (sysroot kept: rm -rf $SYSROOT_DIR to drop it)"
  exit 0
fi

resolve_latest_tag() {
  local auth=()
  [ -n "${GH_TOKEN:-}" ] && auth=(-H "Authorization: Bearer $GH_TOKEN")
  curl -fsSL "${auth[@]}" "https://api.github.com/repos/${REPO#https://github.com/}/releases/latest" \
    | sed -n 's/.*"tag_name": "\([^"]*\)".*/\1/p' | head -1
}

if [ "$PRINT_LATEST" = 1 ]; then
  TAG="$(resolve_latest_tag)"
  [ -n "$TAG" ] || die "could not resolve the latest release tag (GitHub API reachable?)"
  echo "$TAG"
  exit 0
fi

if [ "$REF" = "latest" ]; then
  REF="$(resolve_latest_tag)"
  [ -n "$REF" ] || die "could not resolve the latest release tag; pin explicitly: REF=v1.1.1 ./build.sh"
  note "tracking latest release: $REF"
fi

if [ -z "$HF_UI_VERSION" ]; then
  HF_UI_VERSION="$(curl -fsSL "$REPO/releases/download/$REF/nightly-tag.txt" 2>/dev/null | tr -d '[:space:]' || true)"
  [ -n "$HF_UI_VERSION" ] || die "release $REF has no nightly-tag.txt asset — pin the UI explicitly, e.g. HF_UI_VERSION=<ver> (or 'latest') ./build.sh ..."
  note "UI bundle: HF_UI_VERSION=$HF_UI_VERSION (from $REF's nightly-tag.txt)"
fi

CROSS=1
[ "$(uname -m)" = "aarch64" ] && CROSS=0
[ "$NATIVE" = 1 ] && CROSS=0

# Pi 5 = Cortex-A76 (ARMv8.2-A, dotprod+fp16); CPU=<t> overrides, CPU= disables
if [ -z "${CPU+x}" ]; then
  if [ "$CROSS" = 1 ]; then CPU=cortex-a76; else CPU=native; fi
fi
CPU_FLAGS=()
[ -n "$CPU" ] && CPU_FLAGS=( "-DCMAKE_C_FLAGS=-mcpu=$CPU" "-DCMAKE_CXX_FLAGS=-mcpu=$CPU" )

note "preflight ($([ "$CROSS" = 1 ] && echo "cross: x86 -> arm64" || echo "native"))"
for t in git cmake ninja; do
  command -v "$t" >/dev/null 2>&1 || die "$t not found — sudo apt install $t"
done
command -v glslangValidator >/dev/null 2>&1 \
  || die "glslangValidator not found — sudo apt install glslang-tools"
if [ "$CROSS" = 1 ]; then
  command -v aarch64-linux-gnu-gcc >/dev/null 2>&1 \
    || die "cross C compiler not found — sudo apt install gcc-aarch64-linux-gnu"
  command -v aarch64-linux-gnu-g++ >/dev/null 2>&1 \
    || die "cross C++ compiler not found — sudo apt install g++-aarch64-linux-gnu"
  command -v mmdebstrap >/dev/null 2>&1 \
    || die "mmdebstrap not found (needed for the arm64 sysroot) — sudo apt install mmdebstrap"
else
  command -v g++ >/dev/null 2>&1 || die "g++ not found — sudo apt install build-essential"
fi
if [ "$DEB" = 1 ]; then
  command -v dpkg-deb >/dev/null 2>&1 || die "dpkg-deb not found"
  case "$REF" in
    v[0-9]*) ;;
    *) die "--deb needs a release tag (v1.1.1); non-release refs (commit SHAs) build but produce no deb" ;;
  esac
fi

if [ "$REUSE" = 1 ] && [ -d "$SRC/.git" ]; then
  note "reusing existing clone: $SRC"
else
  note "cloning $REPO @ $REF (shallow)"
  rm -rf "$SRC"
  mkdir -p "$BUILD_DIR"
  git clone --depth 1 --branch "$REF" "$REPO" "$SRC"
fi
VER="${REF#v}"
note "source: $REF @ $(git -C "$SRC" rev-parse --short HEAD)"

if [ "$CROSS" = 1 ]; then
  if [ -d "$SYSROOT_DIR/usr" ]; then
    note "reusing sysroot: $SYSROOT_DIR"
  else
    note "creating arm64 trixie sysroot (mmdebstrap; first time only, ~1 GB download)"
    # host lacks Debian archive keys; vendored trixie keys (initial apt-get only)
    KEYRING_ARGS=()
    DEB_KEYRING_DIR="${DEB_KEYRING_DIR:-$HERE/debkeys}"
    [ -d "$DEB_KEYRING_DIR" ] && KEYRING_ARGS=( "--keyring=$DEB_KEYRING_DIR" )
    sudo mmdebstrap --variant=buildd --architectures=arm64 \
      --include=build-essential,libvulkan-dev,spirv-headers \
      --components=main \
      "${KEYRING_ARGS[@]}" \
      trixie "$SYSROOT_DIR"
  fi
  [ -d "$SYSROOT_DIR/usr" ] || die "sysroot creation failed ($SYSROOT_DIR)"
  # target libstdc++ dev lives in the multiarch gcc dir, not usr/lib/aarch64-linux-gnu/
  find "$SYSROOT_DIR/usr/lib/gcc" -name "libstdc++.so" -print -quit 2>/dev/null | grep -q . \
    || die "sysroot lacks target libstdc++ dev files — add libstdc++-14-dev to the mmdebstrap --include list"
  TOOLCHAIN="$BUILD_DIR/toolchain-aarch64.cmake"
  cat > "$TOOLCHAIN" <<EOF
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_C_COMPILER aarch64-linux-gnu-gcc)
set(CMAKE_CXX_COMPILER aarch64-linux-gnu-g++)
set(CMAKE_SYSROOT $SYSROOT_DIR)
set(CMAKE_FIND_ROOT_PATH $SYSROOT_DIR)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
EOF
  CMAKE_EXTRA=( "-DCMAKE_TOOLCHAIN_FILE=$TOOLCHAIN" "${CPU_FLAGS[@]}" )
else
  CMAKE_EXTRA=( "${CPU_FLAGS[@]}" )
fi

if [ -z "$JOBS" ]; then
  NPROC=$(nproc)
  JOBS=$(( NPROC / 2 )); [ "$JOBS" -lt 1 ] && JOBS=1
fi
note "configure: Vulkan=ON, UI=prebuilt($HF_UI_VERSION), prefix=/usr${CPU:+, -mcpu=$CPU}, -j$JOBS"
rm -rf "$SRC/build"
HF_UI_VERSION="$HF_UI_VERSION" cmake -B "$SRC/build" -S "$SRC" -G Ninja \
  -DCMAKE_BUILD_TYPE=Release \
  -DGGML_VULKAN=ON \
  -DLLAMA_BUILD_TESTS=OFF \
  "${UI_CMAKE[@]}" \
  -DCMAKE_INSTALL_PREFIX=/usr \
  "${CMAKE_EXTRA[@]}"

note "building (-j$JOBS)"
cmake --build "$SRC/build" -j"$JOBS"

# the provisioner SILENTLY falls back to a UI-less binary; only a real embed yields a sizable ui.cpp
note "asserting embedded UI"
UI_GEN=$(find "$SRC/build" -name ui.cpp -size +50k 2>/dev/null | head -1)
[ -n "$UI_GEN" ] || die "UI assets NOT embedded (no sizable generated ui.cpp).
    Prebuilt bundle for HF_UI_VERSION=$HF_UI_VERSION unavailable? Options:
      HF_UI_VERSION=latest ./build.sh ...        (track the newest UI bundle)
      -DLLAMA_BUILD_UI=ON (npm build; needs node) — see README.md"

note "staging to $OUT_DIR"
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/stage"
DESTDIR="$OUT_DIR/stage" cmake --install "$SRC/build"
install -D -m 0644 "$HERE/llama-cpp.service" "$OUT_DIR/stage/lib/systemd/system/llama-cpp.service"
install -D -m 0644 "$HERE/llama-cpp.sysusers" "$OUT_DIR/stage/usr/lib/sysusers.d/llama-cpp.conf"
install -D -m 0644 "$HERE/models.ini"        "$OUT_DIR/stage/etc/llama-cpp/models.ini"

echo "$REF"  > "$OUT_DIR/VERSION"
git -C "$SRC" rev-parse HEAD > "$OUT_DIR/COMMIT"
tar -C "$OUT_DIR/stage" -czf "$OUT_DIR/${PKG}_${VER}_arm64.tar.gz" usr etc lib

if [ "$DEB" = 1 ]; then
  note "assembling deb"
  DEBDIR="$OUT_DIR/deb"
  rm -rf "$DEBDIR"; cp -a "$OUT_DIR/stage" "$DEBDIR"
  mkdir -p "$DEBDIR/DEBIAN"

  # dpkg-shlibdeps can't resolve arm64 libs here, so deps are explicit; assert DT_NEEDED stays covered
  READELF=readelf
  [ "$CROSS" = 1 ] && READELF=aarch64-linux-gnu-readelf
  while IFS= read -r f; do
    for lib in $("$READELF" -d "$f" | sed -n 's/.*Shared library: \[\(.*\)\]/\1/p' | sort -u); do
      case "$lib" in
        libllama*.so*|libggml*.so*|libmtmd.so*) ;;
        libgcc_s.so.1|libm.so.6|libc.so.6|ld-linux*.so*|libstdc++.so.6|libgomp.so.1|libvulkan.so.1) ;;
        *) die "unexpected DT_NEEDED $lib in $f — update the explicit Depends" ;;
      esac
    done
  done < <(find "$DEBDIR" -type f \( -path "*/usr/bin/*" -o -name "*.so*" \) | sort)
  DEPS="libc6, libgcc-s1, libgomp1, libstdc++6, libvulkan1"

  DEBVER="$VER"
  case "$DEBVER" in *-*) ;; *) DEBVER="$VER-1" ;; esac

  cat > "$DEBDIR/DEBIAN/control" <<EOF
Package: $PKG
Version: $DEBVER
Architecture: arm64
Maintainer: Kotowski <323534251+kotowski-app@users.noreply.github.com>
Depends: $DEPS, systemd
Section: science
Priority: optional
Homepage: https://github.com/kotowski-app/llama-cpp-vulkan-rpi5-mi50
Description: $PKG_DESC
EOF
  echo "/etc/llama-cpp/models.ini" > "$DEBDIR/DEBIAN/conffiles"
  cat > "$DEBDIR/DEBIAN/postinst" <<'EOF'
#!/bin/sh
set -e
systemd-sysusers /usr/lib/sysusers.d/llama-cpp.conf || systemd-sysusers
install -d -m 0755 -o llama-cpp -g llama-cpp /var/lib/llama-cpp
ldconfig || true
if [ -d /run/systemd/system ]; then
  systemctl daemon-reload || true
  deb-systemd-invoke try-restart llama-cpp.service >/dev/null || true
fi
EOF
  cat > "$DEBDIR/DEBIAN/prerm" <<'EOF'
#!/bin/sh
set -e
case "$1" in
  remove|deconfigure|failed-upgrade)
    if [ -d /run/systemd/system ]; then
      systemctl disable --now llama-cpp.service 2>/dev/null || true
    fi
    ;;
esac
EOF
  cat > "$DEBDIR/DEBIAN/postrm" <<'EOF'
#!/bin/sh
set -e
case "$1" in
  remove|purge|disappear)
    if [ -d /run/systemd/system ]; then
      systemctl daemon-reload 2>/dev/null || true
    fi
    ldconfig || true
    ;;
esac
if [ "$1" = "purge" ]; then
  [ -L /var/lib/llama-cpp/models ] && rm -f /var/lib/llama-cpp/models
  rmdir --ignore-fail-on-non-empty /var/lib/llama-cpp 2>/dev/null || true
  rmdir --ignore-fail-on-non-empty /etc/llama-cpp 2>/dev/null || true
fi
EOF
  chmod 0755 "$DEBDIR/DEBIAN/postinst" "$DEBDIR/DEBIAN/prerm" "$DEBDIR/DEBIAN/postrm"

  DEBNAME="${PKG}_${DEBVER}_arm64.deb"
  dpkg-deb --build --root-owner-group "$DEBDIR" "$OUT_DIR/$DEBNAME"
  note "deb built: $OUT_DIR/$DEBNAME"
fi

( cd "$OUT_DIR" && sha256sum VERSION COMMIT "${PKG}_${VER}_arm64.tar.gz" \
    $( [ "$DEB" = 1 ] && echo "$DEBNAME" ) > SHA256SUMS )

cat <<EOF

Build complete.
  Source:  $REF @ $(git -C "$SRC" rev-parse --short HEAD)   UI: $HF_UI_VERSION
  Out:     $OUT_DIR
    stage/                                (usr/, etc/, lib/systemd/)
    ${PKG}_${VER}_arm64.tar.gz  (manual-install tarball)
$( [ "$DEB" = 1 ] && echo "    $DEBNAME   (install: sudo apt install ./<deb>)" )
    VERSION, COMMIT, SHA256SUMS

  Next: copy to the Pi; install: sudo apt install ./llama-cpp-vulkan_<ver>_arm64.deb
EOF
