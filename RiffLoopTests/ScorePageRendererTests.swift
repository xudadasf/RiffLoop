import ImageIO
import PDFKit
import UIKit
import UniformTypeIdentifiers
import XCTest
@testable import RiffLoop

@MainActor
final class ScorePageRendererTests: XCTestCase {
    func testMeasureUnderlineUsesDetectedWidthsAndOriginalPhotoSlope() throws {
        let width = 460, height = 180
        var pixels = [UInt8](repeating: 255, count: width * height)
        for x in 20..<430 {
            let offset = Int((Double(x) * 0.05).rounded())
            for row in 0..<6 {
                let y = 42 + 12 * row + offset
                pixels[y * width + x] = 0
                pixels[(y+1) * width + x] = 0
            }
            if (129...132).contains(x) {
                for y in (42+offset)...(103+offset) { pixels[y*width+x] = 0 }
            }
        }
        let raster = try TabRaster(width: width, height: height, pixels: pixels).deskewed()
        let system = try XCTUnwrap(raster.systems().first)
        XCTAssertEqual(system.boundaries.count, 3)
        guard system.boundaries.count == 3 else { return }
        let line = try XCTUnwrap(raster.measureLine(system: system, left: system.boundaries[1], right: system.boundaries[2]))
        XCTAssertEqual(line.x1 * Double(width), 130, accuracy: 5)
        XCTAssertEqual(line.x2 * Double(width), 430, accuracy: 5)
        XCTAssertEqual((line.y2-line.y1) * Double(height), 15, accuracy: 3)
    }

    func testReviewCropFindsPairedFiveLineStaffAndLeavesOtherTABSystemsAlone() throws {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func page(_ rows: [Int]) throws -> CGImage {
            let image = UIGraphicsImageRenderer(size: CGSize(width: 480, height: 300), format: format).image { ctx in
                ctx.cgContext.setFillColor(UIColor.white.cgColor)
                ctx.fill(CGRect(x: 0, y: 0, width: 480, height: 300))
                ctx.cgContext.setFillColor(UIColor.black.cgColor)
                for y in rows { ctx.fill(CGRect(x: 24, y: y, width: 430, height: 1)) }
            }
            return try XCTUnwrap(image.cgImage)
        }
        let source = GuitarSource(name: "score.png", digest: String(repeating: "a", count: 64), page: 0,
                                  region: .init(x: 0.04, y: 0.58, width: 0.92, height: 0.23))
        let staff = [110, 119, 128, 137, 146], tab = [180, 190, 200, 210, 220, 230]
        let full = try page([87] + staff + tab)
        let result = ScoreReferenceCrop.includingStaff(source, in: full)
        let top = try XCTUnwrap(result.referenceTop)
        XCTAssertLessThan(top * 300, 87, "Keep high notes and beams above the staff")
        XCTAssertGreaterThan(top * 300, 30)
        XCTAssertEqual(result.region, source.region)
        let rect = ScoreReferenceCrop.rect(for: result, in: full)
        XCTAssertEqual(rect.maxY, 243, accuracy: 1)
        let priorTAB = [50, 58, 66, 74, 82, 90]
        let guarded = ScoreReferenceCrop.includingStaff(source, in: try page(priorTAB + staff + tab))
        XCTAssertGreaterThan(try XCTUnwrap(guarded.referenceTop) * 300, 90)
        XCTAssertNil(ScoreReferenceCrop.includingStaff(source, in: try page(tab)).referenceTop)
        XCTAssertNil(ScoreReferenceCrop.includingStaff(source, in: try page([101] + staff + tab)).referenceTop)
    }

    func testPhotoPreviewMatchesOriginalDrawingForEveryExifOrientation() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let image = makeTestImage()
        let cgImage = try XCTUnwrap(image.cgImage)

        for exif in 1...8 {
            let url = folder.appendingPathComponent("orientation-\(exif).jpg")
            let destination = try XCTUnwrap(CGImageDestinationCreateWithURL(
                url as CFURL, UTType.jpeg.identifier as CFString, 1, nil
            ))
            let properties: [String: Any] = [
                kCGImagePropertyOrientation as String: exif,
                kCGImageDestinationLossyCompressionQuality as String: 1.0,
            ]
            CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
            XCTAssertTrue(CGImageDestinationFinalize(destination))
            let original = try XCTUnwrap(UIImage(contentsOfFile: url.path))
            let expectedOrientations: [UIImage.Orientation] = [
                .up, .upMirrored, .down, .downMirrored, .leftMirrored, .right, .rightMirrored, .left,
            ]
            XCTAssertEqual(original.imageOrientation, expectedOrientations[exif - 1], "EXIF test image must retain its orientation")
            let raw = try XCTUnwrap(original.cgImage)
            let swapped: Bool
            switch original.imageOrientation {
            case .left, .right, .leftMirrored, .rightMirrored: swapped = true
            default: swapped = false
            }
            let size = CGSize(width: CGFloat(swapped ? raw.height : raw.width),
                              height: CGFloat(swapped ? raw.width : raw.height))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            // This is the original preview path, used as the coordinate reference.
            let reference = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                original.draw(in: CGRect(origin: .zero, size: size))
            }
            let preview = await Task.detached {
                ScorePageRenderer.render(source: url, index: 0)
            }.value
            XCTAssertNil(preview.error, "EXIF \(exif)")
            XCTAssertEqual(preview.pageCount, 1)
            XCTAssertEqual(preview.orientation, original.imageOrientation.rawValue, "EXIF \(exif)")
            let rendered = try XCTUnwrap(preview.image)
            XCTAssertEqual(rendered.size, size, "EXIF \(exif)")
            try assertMatchingSamples(reference, rendered, label: "EXIF \(exif)")
        }
    }

    func testLargeImagePreviewHasBoundedDimensions() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 4096, height: 128), format: format).image { context in
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4096, height: 128))
        }
        try XCTUnwrap(image.pngData()).write(to: url)
        let preview = await Task.detached {
            ScorePageRenderer.render(source: url, index: 0)
        }.value
        let result = try XCTUnwrap(preview.image?.cgImage)
        XCTAssertLessThanOrEqual(max(result.width, result.height), 2048)
        XCTAssertEqual(result.width, 2048)
        XCTAssertEqual(result.height, 64)
    }

    func testPdfPageCountAndRotatedPagePreview() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("pages.pdf")
        let document = PDFDocument()
        let first = try XCTUnwrap(PDFPage(image: makeTestImage()))
        let second = try XCTUnwrap(PDFPage(image: makeTestImage()))
        second.rotation = 90
        document.insert(first, at: 0)
        document.insert(second, at: 1)
        XCTAssertTrue(document.write(to: url))
        let written = try XCTUnwrap(PDFDocument(url: url))
        XCTAssertEqual(written.page(at: 1)?.rotation, 90)

        let normal = await Task.detached {
            ScorePageRenderer.render(source: url, index: 0)
        }.value
        XCTAssertEqual(normal.pageCount, 2)
        XCTAssertNotNil(normal.image)
        XCTAssertNil(normal.error)
        XCTAssertEqual(normal.orientation, 0)
        let rotated = await Task.detached {
            ScorePageRenderer.render(source: url, index: 1)
        }.value
        XCTAssertEqual(rotated.pageCount, 2)
        XCTAssertNotNil(rotated.image)
        XCTAssertNil(rotated.error)
        XCTAssertEqual(rotated.orientation, 90)
        let image = try XCTUnwrap(rotated.image?.cgImage)
        XCTAssertGreaterThan(image.height, image.width)
    }

    func testSmallPdfPreviewIsSharpAndKeepsCropBoxCoordinates() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("cropped.pdf")
        let document = PDFDocument()
        let page = try XCTUnwrap(PDFPage(image: makeTestImage()))
        // A nonzero crop origin exercises the mapping from saved normalized
        // regions to the visible page, rather than only testing full pages.
        page.setBounds(CGRect(x: 20, y: 10, width: 80, height: 60), for: .cropBox)
        document.insert(page, at: 0)
        XCTAssertTrue(document.write(to: url))
        let savedDocument = try XCTUnwrap(PDFDocument(url: url))
        let savedPage = try XCTUnwrap(savedDocument.page(at: 0))
        let crop = savedPage.bounds(for: .cropBox)
        XCTAssertEqual(crop.origin.x, 20, accuracy: 0.01)
        XCTAssertEqual(crop.origin.y, 10, accuracy: 0.01)

        let preview = await Task.detached {
            ScorePageRenderer.render(source: url, index: 0)
        }.value
        XCTAssertNil(preview.error)
        let image = try XCTUnwrap(preview.image)
        let bitmap = try XCTUnwrap(image.cgImage)
        XCTAssertEqual(bitmap.width, 2048)
        XCTAssertEqual(bitmap.height, 1536)
        XCTAssertLessThanOrEqual(max(bitmap.width, bitmap.height), 2048)

        // Compare the new preview against PDFKit's established CropBox view.
        // Rasterize both at a fixed scale to compare matching normalized points.
        let sampleSize = CGSize(width: 80, height: 60)
        let reference = savedPage.thumbnail(of: sampleSize, for: .cropBox)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        func resized(_ source: UIImage) -> UIImage {
            UIGraphicsImageRenderer(size: sampleSize, format: format).image { _ in
                source.draw(in: CGRect(origin: .zero, size: sampleSize))
            }
        }
        try assertMatchingSamples(resized(reference), resized(image), label: "PDF CropBox")
    }

    func testLargePdfPagePreviewRemainsBounded() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let url = folder.appendingPathComponent("large-page.pdf")
        let pageRect = CGRect(x: 0, y: 0, width: 4096, height: 2048)
        let data = UIGraphicsPDFRenderer(bounds: pageRect).pdfData { context in
            context.beginPage()
            UIColor.black.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 4096, height: 2048))
        }
        try data.write(to: url)
        let preview = await Task.detached {
            ScorePageRenderer.render(source: url, index: 0)
        }.value
        XCTAssertNil(preview.error)
        let bitmap = try XCTUnwrap(preview.image?.cgImage)
        XCTAssertEqual(bitmap.width, 2048)
        XCTAssertEqual(bitmap.height, 1024)
    }

    func testSmallPdfThinVectorLineSurvivesPreviewRendering() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
        defer { try? FileManager.default.removeItem(at: url) }
        let data = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 200, height: 100)).pdfData { context in
            context.beginPage()
            UIColor.black.setStroke()
            let line = UIBezierPath()
            line.lineWidth = 0.15
            line.move(to: CGPoint(x: 50, y: 10))
            line.addLine(to: CGPoint(x: 50, y: 90))
            line.stroke()
        }
        try data.write(to: url)
        let preview = await Task.detached {
            ScorePageRenderer.render(source: url, index: 0)
        }.value
        let bitmap = try XCTUnwrap(preview.image?.cgImage)
        XCTAssertEqual(bitmap.width, 2048)
        XCTAssertEqual(bitmap.height, 1024)
        var pixels = [UInt8](repeating: 255, count: bitmap.width * bitmap.height)
        let rendered = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: bitmap.width, height: bitmap.height,
                                          bitsPerComponent: 8, bytesPerRow: bitmap.width,
                                          space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(bitmap, in: CGRect(x: 0, y: 0, width: CGFloat(bitmap.width), height: CGFloat(bitmap.height)))
            return true
        }
        XCTAssertTrue(rendered)
        let row = bitmap.height / 2 * bitmap.width
        let expectedX = bitmap.width / 4
        let linePixels = (expectedX - 4...expectedX + 4).map { pixels[row + $0] }
        let clearPixels = (expectedX - 110...expectedX - 100).map { pixels[row + $0] }
        XCTAssertLessThan(try XCTUnwrap(linePixels.min()), 220)
        XCTAssertGreaterThan(try XCTUnwrap(clearPixels.min()), 245)
    }

    private func makeTestImage() -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 120, height: 80), format: format).image { context in
            let colors: [UIColor] = [.red, .green, .blue, .yellow, .magenta, .cyan]
            for row in 0..<2 {
                for column in 0..<3 {
                    colors[row * 3 + column].setFill()
                    context.fill(CGRect(x: CGFloat(column * 40), y: CGFloat(row * 40), width: 40, height: 40))
                }
            }
        }
    }

    private func assertMatchingSamples(_ first: UIImage, _ second: UIImage, label: String,
                                       file: StaticString = #filePath, line: UInt = #line) throws {
        let firstImage = try XCTUnwrap(first.cgImage, file: file, line: line)
        let secondImage = try XCTUnwrap(second.cgImage, file: file, line: line)
        XCTAssertEqual(firstImage.width, secondImage.width, label, file: file, line: line)
        XCTAssertEqual(firstImage.height, secondImage.height, label, file: file, line: line)
        guard firstImage.width == secondImage.width, firstImage.height == secondImage.height else { return }
        let width = firstImage.width, height = firstImage.height
        func pixels(_ image: CGImage) throws -> [UInt8] {
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let rendered = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = CGContext(
                    data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
                ) else { return false }
                context.interpolationQuality = .none
                context.draw(image, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(height)))
                return true
            }
            XCTAssertTrue(rendered, file: file, line: line)
            return bytes
        }
        let expected = try pixels(firstImage)
        let actual = try pixels(secondImage)
        for y in [1, 3, 5, 7].map({ height * $0 / 8 }) {
            for x in [1, 3, 5, 7].map({ width * $0 / 8 }) {
                for channel in 0..<3 {
                    let index = (y * width + x) * 4 + channel
                    XCTAssertLessThanOrEqual(abs(Int(expected[index]) - Int(actual[index])), 15,
                                             "\(label): sample \(x),\(y), channel \(channel)",
                                             file: file, line: line)
                }
            }
        }
    }
}
