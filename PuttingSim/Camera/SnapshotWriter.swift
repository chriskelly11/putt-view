import CoreGraphics
import Foundation
import UIKit

/// Saves what the detector saw to Documents/snapshots/<time>/ so it shows up in the
/// Files app (On My iPhone > Putt Counter) and can be shared for review.
enum SnapshotWriter {
    static func write(frame: [UInt8], frameWidth: Int, frameHeight: Int,
                      zone: [UInt8], mask: [UInt8], gridWidth: Int, gridHeight: Int,
                      info: [String: Any]) -> String? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let name = formatter.string(from: Date())
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("snapshots", isDirectory: true)
            .appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try png(frame, frameWidth, frameHeight)?.write(to: dir.appendingPathComponent("frame.png"))
            try png(zone, gridWidth, gridHeight)?.write(to: dir.appendingPathComponent("box.png"))
            try png(mask, gridWidth, gridHeight)?.write(to: dir.appendingPathComponent("box-mask.png"))
            let json = try JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys])
            try json.write(to: dir.appendingPathComponent("info.json"))
            return name
        } catch {
            return nil
        }
    }

    private static func png(_ pixels: [UInt8], _ width: Int, _ height: Int) -> Data? {
        guard width > 0, height > 0, pixels.count >= width * height,
              let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: width, height: height,
                                  bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: width,
                                  space: CGColorSpaceCreateDeviceGray(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
                                  provider: provider, decode: nil,
                                  shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return UIImage(cgImage: image).pngData()
    }
}
