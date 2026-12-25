#!/usr/bin/env bash
set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VERSION="$(tr -d '[:space:]' < "${REPO_ROOT}/VERSION")"
NX_TAG="3.5.99.27"
ARCH="$(uname -m)"
NCPU="$(sysctl -n hw.ncpu)"

BREW_PREFIX="$(brew --prefix)"
QT5_PREFIX="${BREW_PREFIX}/opt/qt@5"
OPENSSL_PREFIX="${BREW_PREFIX}/opt/openssl@3"
LIBSSH_PREFIX="${BREW_PREFIX}/opt/libssh"
JPEG_PREFIX="${BREW_PREFIX}/opt/jpeg-turbo"
LIBPNG_PREFIX="${BREW_PREFIX}/opt/libpng"

BUILD_DIR="${REPO_ROOT}/build"
NX_SRC="${REPO_ROOT}/third_party/nx-libs"
NX_STAGE="${BUILD_DIR}/nx-stage"
CLIENT_BUILD="${BUILD_DIR}/x2goclient"
DIST_DIR="${REPO_ROOT}/dist"
DMG_STAGE="${DIST_DIR}/dmg-stage"
APP_BUNDLE="${CLIENT_BUILD}/x2goclient.app"
DMG_PATH="${DIST_DIR}/X2GoClient-${VERSION}-macos-${ARCH}.dmg"

export PATH="${QT5_PREFIX}/bin:${BREW_PREFIX}/bin:${PATH}"
export PKG_CONFIG_PATH="${NX_STAGE}/lib/pkgconfig:${OPENSSL_PREFIX}/lib/pkgconfig:${LIBSSH_PREFIX}/lib/pkgconfig:${JPEG_PREFIX}/lib/pkgconfig:${LIBPNG_PREFIX}/lib/pkgconfig:${BREW_PREFIX}/lib/pkgconfig"

for tool in qmake macdeployqt dylibbundler autoreconf pkg-config hdiutil codesign otool; do
  if ! command -v "${tool}" >/dev/null 2>&1; then
    echo "ERROR: Required tool '${tool}' not found in PATH." >&2
    exit 1
  fi
done

echo "==> [1/7] Preparing nx-libs ${NX_TAG}..."
mkdir -p "${REPO_ROOT}/third_party" "${BUILD_DIR}" "${DIST_DIR}"
if [ ! -d "${NX_SRC}/.git" ]; then
  git clone --depth 1 --branch "${NX_TAG}" https://github.com/ArcticaProject/nx-libs.git "${NX_SRC}"
fi

NX_PATCH="${REPO_ROOT}/patches/nx-libs-macos-var-run-display.patch"
if [ -f "${NX_PATCH}" ]; then
  if git -C "${NX_SRC}" apply --reverse --check "${NX_PATCH}" >/dev/null 2>&1; then
    echo "    Patch already applied."
  else
    echo "    Applying ${NX_PATCH}..."
    git -C "${NX_SRC}" apply "${NX_PATCH}"
  fi
fi

echo "==> [2/7] Building native ${ARCH} nxcomp + nxproxy..."
rm -rf "${NX_STAGE}"
mkdir -p "${NX_STAGE}/lib/pkgconfig"

restore_version_links() {
  for sub in nxcomp nxproxy; do
    if [ -d "${NX_SRC}/${sub}" ] && [ ! -e "${NX_SRC}/${sub}/VERSION" ]; then
      ln -sf ../VERSION "${NX_SRC}/${sub}/VERSION"
    fi
  done
}
trap restore_version_links EXIT

export CPPFLAGS="-I${JPEG_PREFIX}/include -I${LIBPNG_PREFIX}/include -I${BREW_PREFIX}/include"
export LDFLAGS="-L${JPEG_PREFIX}/lib -L${LIBPNG_PREFIX}/lib -L${BREW_PREFIX}/lib"

cd "${NX_SRC}/nxcomp"
ln -sf ../VERSION VERSION
autoreconf -fi
./configure --prefix="${NX_STAGE}" --disable-static
rm -f VERSION
make -C src -j"${NCPU}"
make -C src install
install -m 644 nxcomp.pc "${NX_STAGE}/lib/pkgconfig/nxcomp.pc"
ln -sf ../VERSION VERSION

cd "${NX_SRC}/nxproxy"
ln -sf ../VERSION VERSION
autoreconf -fi
./configure --prefix="${NX_STAGE}"
rm -f VERSION
make -j"${NCPU}"
make install
ln -sf ../VERSION VERSION

unset CPPFLAGS LDFLAGS

echo "==> [3/7] Building X2Go Client ${VERSION} (${ARCH})..."
rm -rf "${CLIENT_BUILD}"
mkdir -p "${CLIENT_BUILD}"
cd "${CLIENT_BUILD}"

qmake "${REPO_ROOT}/x2goclient.pro" \
  CONFIG+=release CONFIG+=sdk_no_version_check \
  QMAKE_APPLE_DEVICE_ARCHS="${ARCH}" \
  INCLUDEPATH+="${OPENSSL_PREFIX}/include" \
  INCLUDEPATH+="${LIBSSH_PREFIX}/include" \
  INCLUDEPATH+="${BREW_PREFIX}/include" \
  LIBS+="-L${OPENSSL_PREFIX}/lib" \
  LIBS+="-L${LIBSSH_PREFIX}/lib" \
  LIBS+="-L${BREW_PREFIX}/lib" \
  TS_DIR="${CLIENT_BUILD}"

# macOS APFS is case-insensitive, so -I<repo_root> causes libc++ #include <version>
# to pick up the repository's VERSION file.
REPO_BASENAME="$(basename "${REPO_ROOT}")"
python3 -c 'import re, sys; p = sys.argv[1]; r = sys.argv[2]; t = open(p).read(); t = re.sub(r"-I\S*" + re.escape(r) + r"(?=\s|$)", "", t); open(p, "w").write(t)' Makefile "${REPO_BASENAME}"

make -j"${NCPU}"

echo "==> [4/7] Bundling nxproxy, Qt frameworks, and dylibs..."
mkdir -p "${APP_BUNDLE}/Contents/exe" "${APP_BUNDLE}/Contents/Frameworks"
cp -f "${NX_STAGE}/bin/nxproxy" "${APP_BUNDLE}/Contents/exe/nxproxy"
chmod +x "${APP_BUNDLE}/Contents/exe/nxproxy"

macdeployqt "${APP_BUNDLE}" -always-overwrite

chmod -R u+w "${APP_BUNDLE}/Contents/Frameworks" "${APP_BUNDLE}/Contents/exe" "${APP_BUNDLE}/Contents/MacOS"

DYLIB_SEARCH=(
  -s "${NX_STAGE}/lib"
  -s "${OPENSSL_PREFIX}/lib"
  -s "${LIBSSH_PREFIX}/lib"
  -s "${JPEG_PREFIX}/lib"
  -s "${LIBPNG_PREFIX}/lib"
  -s "${BREW_PREFIX}/lib"
)

dylibbundler -of -b \
  -x "${APP_BUNDLE}/Contents/MacOS/x2goclient" \
  -d "${APP_BUNDLE}/Contents/Frameworks" \
  -p "@executable_path/../Frameworks/" \
  "${DYLIB_SEARCH[@]}"

dylibbundler -of -b \
  -x "${APP_BUNDLE}/Contents/exe/nxproxy" \
  -d "${APP_BUNDLE}/Contents/Frameworks" \
  -p "@executable_path/../Frameworks/" \
  "${DYLIB_SEARCH[@]}"

# Copy any transitive @rpath/*.dylib missed by macdeployqt (e.g. libbrotlicommon, libsharpyuv).
echo "    Resolving missing @rpath dylibs..."
for _pass in 1 2 3 4 5; do
  COPIED_ANY=0
  while IFS= read -r -d '' bin; do
    if file "${bin}" | grep -q "Mach-O"; then
      DEPS="$(otool -L "${bin}" | tail -n +2 | awk '{print $1}')"
      while IFS= read -r dep; do
        case "${dep}" in
          @rpath/*.dylib)
            name="${dep#@rpath/}"
            if [ ! -e "${APP_BUNDLE}/Contents/Frameworks/${name}" ]; then
              if [ -e "${BREW_PREFIX}/lib/${name}" ]; then
                cp -L "${BREW_PREFIX}/lib/${name}" "${APP_BUNDLE}/Contents/Frameworks/${name}"
                chmod u+w "${APP_BUNDLE}/Contents/Frameworks/${name}"
                echo "    Copied missing @rpath dylib: ${name}"
                COPIED_ANY=1
              fi
            fi
            ;;
        esac
      done <<< "${DEPS}"
    fi
  done < <(find "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/exe" "${APP_BUNDLE}/Contents/Frameworks" "${APP_BUNDLE}/Contents/PlugIns" -type f -print0 2>/dev/null)
  [ "${COPIED_ANY}" -eq 0 ] && break
done

chmod -R u+w "${APP_BUNDLE}/Contents/Frameworks"

echo "==> [5/7] Auditing Mach-O dependencies for standalone portability..."
BAD_REFS=0
while IFS= read -r -d '' bin; do
  if file "${bin}" | grep -q "Mach-O"; then
    SELF_ID="$(otool -D "${bin}" | tail -n +2 | head -n 1 || true)"
    DEPS="$(otool -L "${bin}" | tail -n +2 | awk '{print $1}')"
    while IFS= read -r dep; do
      [ -n "${SELF_ID}" ] && [ "${dep}" = "${SELF_ID}" ] && continue
      case "${dep}" in
        /opt/homebrew/*|/usr/local/*|/opt/local/*|"${BUILD_DIR}"/*)
          echo "ERROR: Unbundled dependency in ${bin}: ${dep}" >&2
          BAD_REFS=1
          ;;
        @executable_path/../Frameworks/*)
          rel="${dep#@executable_path/../Frameworks/}"
          if [ ! -e "${APP_BUNDLE}/Contents/Frameworks/${rel}" ]; then
            echo "ERROR: Missing bundled dependency in ${bin}: ${dep}" >&2
            BAD_REFS=1
          fi
          ;;
        @rpath/*)
          rel="${dep#@rpath/}"
          if [ ! -e "${APP_BUNDLE}/Contents/Frameworks/${rel}" ]; then
            echo "ERROR: Missing @rpath bundled dependency in ${bin}: ${dep}" >&2
            BAD_REFS=1
          fi
          ;;
      esac
    done <<< "${DEPS}"
  fi
done < <(find "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/exe" "${APP_BUNDLE}/Contents/Frameworks" "${APP_BUNDLE}/Contents/PlugIns" -type f -print0 2>/dev/null)

if [ "${BAD_REFS}" -ne 0 ]; then
  echo "ERROR: Standalone dependency audit failed!" >&2
  exit 1
fi
echo "    Audit passed: zero Homebrew, MacPorts, /usr/local, or build/ references."

echo "==> [6/7] Ad-hoc codesigning app bundle..."
codesign --force --deep --sign - "${APP_BUNDLE}"
codesign --verify --deep --strict "${APP_BUNDLE}"

echo "==> [7/7] Creating DMG: ${DMG_PATH}..."
rm -rf "${DMG_STAGE}" "${DMG_PATH}"
mkdir -p "${DMG_STAGE}"
cp -R "${APP_BUNDLE}" "${DMG_STAGE}/x2goclient.app"
ln -s /Applications "${DMG_STAGE}/Applications"

hdiutil create \
  -volname "X2Go Client" \
  -srcfolder "${DMG_STAGE}" \
  -ov \
  -format UDZO \
  "${DMG_PATH}"

hdiutil verify "${DMG_PATH}"

echo ""
echo "==> Smoke testing bundled binaries..."
VER_OUT="$("${APP_BUNDLE}/Contents/MacOS/x2goclient" --version 2>&1 || true)"
echo "${VER_OUT}" | grep -q "${VERSION}" || { echo "ERROR: x2goclient --version failed: ${VER_OUT}" >&2; exit 1; }
HLP_OUT="$("${APP_BUNDLE}/Contents/exe/nxproxy" -help 2>&1 || true)"
echo "${HLP_OUT}" | grep -q "Usage: nxproxy" || { echo "ERROR: nxproxy -help failed: ${HLP_OUT}" >&2; exit 1; }
echo "    Smoke test passed."

echo "SUCCESS: Built standalone DMG at ${DMG_PATH}"
ls -lh "${DMG_PATH}"
