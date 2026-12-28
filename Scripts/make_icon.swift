import AppKit
import Foundation

/// Writes the bundled iconset. Compiled together with `Sources/AppIcon.swift`.
@main
enum MakeIcon {
    static func main() throws {
        guard CommandLine.arguments.count >= 2 else {
            fputs("Usage: make_icon <output_iconset_dir>\n", stderr)
            exit(1)
        }

        let iconsetURL = URL(fileURLWithPath: CommandLine.arguments[1])
        try FileManager.default.createDirectory(at: iconsetURL, withIntermediateDirectories: true)

        for size in [16, 32, 128, 256, 512] {
            for (suffix, px) in [("", size), ("@2x", size * 2)] {
                guard let data = AppIcon.classic.bitmap(px: px)?.representation(using: .png, properties: [:]) else {
                    fputs("Failed to render \(size)\(suffix)\n", stderr)
                    exit(1)
                }
                try data.write(to: iconsetURL.appendingPathComponent("icon_\(size)x\(size)\(suffix).png"))
            }
        }
    }
}
