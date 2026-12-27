#!/bin/bash
# ./build.sh          собрать macos-screenshots.app рядом
# ./build.sh test     прогнать тесты
# ./build.sh zip      универсальная сборка (arm64 + x86_64) в macos-screenshots.zip
# ./build.sh install  собрать, положить в /Applications и запустить
set -euo pipefail
cd "$(dirname "$0")"

if [ "${1:-}" = test ]; then
    # Без Xcode SwiftPM находит плагин макросов swift-testing через раз — подсказываем путь.
    plugins="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
    [ -d "$plugins" ] && exec swift test -Xswiftc -plugin-path -Xswiftc "$plugins"
    exec swift test
fi

bin=()
if [ "${1:-}" = zip ]; then
    # Две сборки и lipo: `--arch a --arch b` работает только с полным Xcode.
    for arch in arm64 x86_64; do
        args=(-c release --triple "$arch-apple-macosx15.0" --scratch-path ".build/$arch")
        swift build "${args[@]}" --product macos-screenshots
        bin+=("$(swift build "${args[@]}" --show-bin-path)/macos-screenshots")
    done
else
    swift build -c release --product macos-screenshots
    bin+=("$(swift build -c release --show-bin-path)/macos-screenshots")
fi
rm -rf macos-screenshots.app
mkdir -p macos-screenshots.app/Contents/MacOS macos-screenshots.app/Contents/Resources
cp Resources/AppIcon.icns macos-screenshots.app/Contents/Resources/
lipo -create "${bin[@]}" -output macos-screenshots.app/Contents/MacOS/macos-screenshots
cat > macos-screenshots.app/Contents/Info.plist <<P
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleIdentifier</key><string>io.github.fred01.macos-screenshots</string>
<key>CFBundleName</key><string>macos-screenshots</string>
<key>CFBundleDisplayName</key><string>macos-screenshots</string>
<key>CFBundleExecutable</key><string>macos-screenshots</string>
<key>CFBundleIconFile</key><string>AppIcon</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleShortVersionString</key><string>${VERSION:-0.0.0}</string>
<key>CFBundleVersion</key><string>${VERSION:-0.0.0}</string>
<key>LSMinimumSystemVersion</key><string>15.0</string>
<key>LSUIElement</key><true/>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
P
# Обычная ad-hoc подпись привязана к хешу бинарника, и доступ к записи экрана слетал бы
# после каждой пересборки. Явное требование по идентификатору это исправляет.
codesign --force --sign - --identifier io.github.fred01.macos-screenshots -r='designated => identifier "io.github.fred01.macos-screenshots"' macos-screenshots.app
echo "Готово: $PWD/macos-screenshots.app"

if [ "${1:-}" = zip ]; then
    # ditto, а не zip: сохраняет подпись и атрибуты бандла.
    ditto -c -k --keepParent macos-screenshots.app macos-screenshots.zip
    echo "Готово: $PWD/macos-screenshots.zip"
fi

if [ "${1:-}" = install ]; then
    # -f, а не -x: имя процесса длиннее 16 символов ядро обрезает.
    pkill -f "^/Applications/macos-screenshots.app/Contents/MacOS/" && sleep 1 || true
    rm -rf /Applications/macos-screenshots.app
    cp -R macos-screenshots.app /Applications/
    open /Applications/macos-screenshots.app
fi
