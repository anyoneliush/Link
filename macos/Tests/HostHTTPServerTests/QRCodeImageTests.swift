import AppKit
import CoreImage
import XCTest
@testable import Link

final class QRCodeImageTests: XCTestCase {
    private func decode(_ image: NSImage) -> String? {
        var rect = NSRect(origin: .zero, size: image.size)
        guard let cg = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        let side = 352
        guard let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: side, height: side))
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let flattened = context.makeImage() else { return nil }
        let detector = CIDetector(
            ofType: CIDetectorTypeQRCode,
            context: nil,
            options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]
        )
        return (detector?.features(in: CIImage(cgImage: flattened)) ?? [])
            .compactMap { ($0 as? CIQRCodeFeature)?.messageString }
            .first
    }

    func testRoundedQRCodesStillDecode() throws {
        let urls = [
            "http://192.168.211.30:7777/?token=SZA3JA",
            "http://10.10.10.7:7444/?token=XK6MQ7",
            "http://172.20.10.2:3333/?token=ABC123",
            "http://1.1.1.1:1024/?token=ABCDEF",
            "http://255.255.255.255:65535/?token=ABCDEF",
            "http://192.168.211.30:7777/?token=000000",
            "http://192.168.211.30:7777/?token=ZZZZZZ",
            "http://192.168.211.30:7777/?token=A0B1C2",
            "http://10.0.0.7:7777/?token=9PQRST",
            "http://172.20.10.2:3333/?token=7KJ4H2",
        ]
        for url in urls {
            let image = try XCTUnwrap(QRCodeImage.make(from: url), "QR generation failed for \(url)")
            XCTAssertEqual(decode(image), url, "QR no longer decodes after corner rounding: \(url)")
        }
    }
}
