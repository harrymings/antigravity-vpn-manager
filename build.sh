#!/bin/zsh
set -euo pipefail

PROJECT_DIR="${0:A:h}"
APP_NAME="Antigravity VPN Manager"
BUNDLE_DIR="$PROJECT_DIR/build/$APP_NAME.app"
CONTENTS_DIR="$BUNDLE_DIR/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"
INSTALL_PATH="/Applications/$APP_NAME.app"

echo "=== Cleaning & preparing bundle directories ==="
rm -rf "$PROJECT_DIR/build"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"

# Shadow duplicate /Library/Developer/CommandLineTools/usr/include/swift/module.modulemap if present
SWIFT_VFS_FLAGS=()
if [[ -f "/Library/Developer/CommandLineTools/usr/include/swift/module.modulemap" && -f "/Library/Developer/CommandLineTools/usr/include/swift/bridging.modulemap" ]]; then
    EMPTY_MM="$PROJECT_DIR/build/empty.modulemap"
    VFS_YAML="$PROJECT_DIR/build/vfs.yaml"
    echo "// shadowed duplicate modulemap" > "$EMPTY_MM"
    cat > "$VFS_YAML" <<EOF
{
  "version": 0,
  "case-sensitive": "false",
  "roots": [
    {
      "name": "/Library/Developer/CommandLineTools/usr/include/swift",
      "type": "directory",
      "contents": [
        {
          "name": "module.modulemap",
          "type": "file",
          "external-contents": "$EMPTY_MM"
        }
      ]
    }
  ]
}
EOF
    SWIFT_VFS_FLAGS=(-vfsoverlay "$VFS_YAML" -Xcc -ivfsoverlay -Xcc "$VFS_YAML")
fi

echo "=== Generating AppIcon.icns ==="
ICONSET_DIR="$PROJECT_DIR/build/AppIcon.iconset"
mkdir -p "$ICONSET_DIR"

ICON_GEN_SWIFT="$PROJECT_DIR/build/gen_icon.swift"
cat > "$ICON_GEN_SWIFT" <<'EOF'
import AppKit

let outDir = CommandLine.arguments[1]
let sizes: [(Int, String)] = [
    (16, "icon_16x16.png"),
    (32, "icon_16x16@2x.png"),
    (32, "icon_32x32.png"),
    (64, "icon_32x32@2x.png"),
    (128, "icon_128x128.png"),
    (256, "icon_128x128@2x.png"),
    (256, "icon_256x256.png"),
    (512, "icon_256x256@2x.png"),
    (512, "icon_512x512.png"),
    (1024, "icon_512x512@2x.png")
]

for (px, name) in sizes {
    let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil,
        pixelsWide: px,
        pixelsHigh: px,
        bitsPerSample: 8,
        samplesPerPixel: 4,
        hasAlpha: true,
        isPlanar: false,
        colorSpaceName: .deviceRGB,
        bytesPerRow: 0,
        bitsPerPixel: 0
    )!
    rep.size = NSSize(width: px, height: px)

    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)

    let rect = NSRect(x: 0, y: 0, width: px, height: px)
    let inset = CGFloat(px) * 0.08
    let bgRect = rect.insetBy(dx: inset, dy: inset)
    let radius = CGFloat(px) * 0.22
    let bgPath = NSBezierPath(roundedRect: bgRect, xRadius: radius, yRadius: radius)

    let gradient = NSGradient(colors: [
        NSColor(calibratedRed: 0.08, green: 0.16, blue: 0.36, alpha: 1.0),
        NSColor(calibratedRed: 0.13, green: 0.45, blue: 0.65, alpha: 1.0)
    ])!
    gradient.draw(in: bgPath, angle: -45)

    // Draw subtle border
    NSColor.white.withAlphaComponent(0.18).setStroke()
    bgPath.lineWidth = max(1.0, CGFloat(px) * 0.015)
    bgPath.stroke()

    // Draw shield SF Symbol
    let symConfig = NSImage.SymbolConfiguration(pointSize: CGFloat(px) * 0.48, weight: .semibold)
    if let sym = NSImage(systemSymbolName: "shield.lefthalf.filled", accessibilityDescription: nil)?.withSymbolConfiguration(symConfig) {
        let tinted = NSImage(size: sym.size)
        tinted.lockFocus()
        NSColor.white.set()
        let symRect = NSRect(origin: .zero, size: sym.size)
        sym.draw(in: symRect)
        symRect.fill(using: .sourceAtop)
        tinted.unlockFocus()

        let drawRect = NSRect(
            x: (CGFloat(px) - sym.size.width) / 2.0,
            y: (CGFloat(px) - sym.size.height) / 2.0,
            width: sym.size.width,
            height: sym.size.height
        )
        tinted.draw(in: drawRect)
    }

    NSGraphicsContext.restoreGraphicsState()

    if let pngData = rep.representation(using: .png, properties: [:]) {
        try pngData.write(to: URL(fileURLWithPath: outDir).appendingPathComponent(name))
    }
}
EOF

swift "${SWIFT_VFS_FLAGS[@]}" "$ICON_GEN_SWIFT" "$ICONSET_DIR"
/usr/bin/iconutil -c icns "$ICONSET_DIR" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$ICONSET_DIR" "$ICON_GEN_SWIFT"

echo "=== Writing Info.plist ==="
cat > "$CONTENTS_DIR/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>Antigravity VPN Manager</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.antigravityvpn.manager</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Antigravity VPN Manager</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>1.0</string>
    <key>CFBundleVersion</key>
    <string>1</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
EOF

echo "=== Compiling Swift sources ==="
/usr/bin/swiftc \
    -O \
    "${SWIFT_VFS_FLAGS[@]}" \
    -parse-as-library \
    -target arm64-apple-macosx14.0 \
    -framework AppKit \
    -framework SwiftUI \
    -framework Security \
    -framework CryptoKit \
    "$PROJECT_DIR"/Sources/*.swift \
    -o "$MACOS_DIR/$APP_NAME"

echo "=== Bundling helper scripts ==="
cp "$PROJECT_DIR"/Resources/*.sh "$RESOURCES_DIR/"
chmod 755 "$RESOURCES_DIR"/*.sh

echo "=== Ad-hoc code signing ==="
/usr/bin/codesign --force --deep --sign - "$BUNDLE_DIR"
/usr/bin/codesign --verify --deep --strict "$BUNDLE_DIR"

echo "=== Installing to $INSTALL_PATH ==="
rm -rf "$INSTALL_PATH"
cp -R "$BUNDLE_DIR" "$INSTALL_PATH"
/usr/bin/codesign --verify --deep --strict "$INSTALL_PATH"

echo "Done: $INSTALL_PATH"
