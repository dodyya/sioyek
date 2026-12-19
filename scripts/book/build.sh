#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
src="$(cd "$here/../.." && pwd)"
out="${1:-$src/build-book}"
mkdir -p "$out"
cd "$out"
qmake "$src/pdf_viewer_build_config.pro" CONFIG+=non_portable -after QMAKE_MACOSX_DEPLOYMENT_TARGET=26 QMAKE_APPLE_DEVICE_ARCHS=arm64 QMAKE_CXXFLAGS+=-Wno-implicit-function-declaration
make -j6
make -f "$src/tests/regression.mk" check-book
files=sioyek.app/Contents/Resources
mkdir -p "$files"
cp -R "$src"/pdf_viewer/{shaders,prefs.config,keys.config,prefs_user.config,keys_user.config,icon2.ico,Book.icns} "$src/tutorial.pdf" "$files/"
plutil -replace CFBundleIconFile -string Book.icns sioyek.app/Contents/Info.plist
plutil -replace LSEnvironment -json '{"PATH":"/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"}' sioyek.app/Contents/Info.plist
macdeployqt sioyek.app -no-codesign
rm -f sioyek.app/Contents/PlugIns/{platforminputcontexts/libqtvirtualkeyboardplugin.dylib,imageformats/libqpdf.dylib}
cp "$src/pdf_viewer/book-qt.conf" "$files/qt.conf"
python3 "$here/relink.py" sioyek.app
codesign --force --deep --sign - sioyek.app
codesign --verify --deep --strict sioyek.app
echo "$out/sioyek.app"
