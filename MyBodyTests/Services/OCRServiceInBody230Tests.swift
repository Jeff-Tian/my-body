import XCTest
@testable import MyBody

/// Regression test for the InBody 230 axis-scale misread bug
/// (see `.squad/decisions.md → 2026-05-24` entry).
///
/// The source image is `IMG_2245.HEIC`. After desensitization, drop it at
/// `MyBodyTests/Fixtures/InBody/inbody230-sample-01.heic` and the test
/// activates automatically. While the fixture is missing, the test skips
/// with a clear message rather than failing — so this file can be checked
/// in and run on CI today.
final class OCRServiceInBody230Tests: XCTestCase {

    /// Filename Jeff drops into `MyBodyTests/Fixtures/InBody/`.
    /// `UIImage(contentsOfFile:)` accepts HEIC / JPG / PNG — match whatever
    /// extension the desensitized export uses.
    private static let fixtureBaseName = "inbody230-sample-01"
    private static let fixtureExtensionCandidates = ["heic", "HEIC", "jpg", "jpeg", "png"]

    /// Expected values for `IMG_2245.HEIC` (scan dated 2026-05-22).
    /// See `MyBodyTests/Fixtures/InBody/README.md` for the full table and
    /// the bug context.
    private let expectedWeight: Double = 68.1
    private let expectedSkeletalMuscle: Double = 31.7
    private let expectedBodyFatMass: Double = 12.0
    private let expectedTotalBodyWater: Double = 41.2
    private let expectedLeanBodyMass: Double = 56.1
    private let numericTolerance: Double = 0.05

    func test_parseReport_inbody230_axisScaleRegression() throws {
        let image = try loadFixtureImage()

        let service = OCRService()
        let parsed = try service.parseReport(from: image)

        XCTAssertEqual(parsed.weight ?? .nan, expectedWeight, accuracy: numericTolerance,
                       "weight misread — likely picked up axis scale instead of bar value")
        XCTAssertEqual(parsed.skeletalMuscle ?? .nan, expectedSkeletalMuscle, accuracy: numericTolerance,
                       "skeletalMuscle misread — likely picked up axis scale")
        XCTAssertEqual(parsed.bodyFatMass ?? .nan, expectedBodyFatMass, accuracy: numericTolerance,
                       "bodyFatMass misread — likely picked up axis scale")
        XCTAssertEqual(parsed.totalBodyWater ?? .nan, expectedTotalBodyWater, accuracy: numericTolerance,
                       "totalBodyWater misread — likely picked up axis scale")
        XCTAssertEqual(parsed.leanBodyMass ?? .nan, expectedLeanBodyMass, accuracy: numericTolerance,
                       "leanBodyMass misread — likely picked up axis scale")

        // Date is parsed off the full report text, not the bar chart, so it
        // is independent of the axis-scale bug — assert separately as a
        // sanity check that the rest of the pipeline still works.
        let date = try XCTUnwrap(parsed.scanDate, "scanDate should be parseable from report text")
        let cal = Calendar(identifier: .gregorian)
        let comps = cal.dateComponents([.year, .month, .day], from: date)
        XCTAssertEqual(comps.year, 2026)
        XCTAssertEqual(comps.month, 5)
        XCTAssertEqual(comps.day, 22)
    }

    // MARK: - Fixture loading

    private func loadFixtureImage() throws -> UIImage {
        let bundle = Bundle(for: type(of: self))
        for ext in Self.fixtureExtensionCandidates {
            if let url = bundle.url(forResource: Self.fixtureBaseName, withExtension: ext),
               let data = try? Data(contentsOf: url),
               let image = UIImage(data: data) {
                return image
            }
        }
        throw XCTSkip("""
            Fixture not found. Drop the desensitized InBody 230 image at:
              MyBodyTests/Fixtures/InBody/\(Self.fixtureBaseName).heic
            See MyBodyTests/Fixtures/InBody/README.md for desensitization
            notes and expected values.
            """)
    }

    // MARK: - 横拍照片（旋转 90°）OCR 回归

    /// 真机横拍的 InBody 报告（inbody230-sample-02.png，EXIF orientation 或
    /// 像素方向为横向）必须解析出正确的体重 67.6，而不是 30 或其他乱码值。
    ///
    /// 根因：`VNImageRequestHandler` 若未指定 orientation，Vision 拿到的是
    /// 原始像素方向。横拍照片的文字在像素层面是竖排的，识别框坐标完全错乱，
    /// 导致 parseBoxes 把轴刻度/持续时间等错配成体重（真机曾显示 30 kg）。
    ///
    /// 此测试用 sample-02（横图）直接跑 parseReport，验证 OCR 前已正确转正。
    func test_parseReport_landscapePhoto_extractsCorrectWeight() throws {
        let bundle = Bundle(for: type(of: self))
        guard let url = bundle.url(forResource: "inbody230-sample-02", withExtension: "png"),
              let data = try? Data(contentsOf: url),
              let image = UIImage(data: data) else {
            throw XCTSkip("inbody230-sample-02.png not found in test bundle")
        }

        let service = OCRService()
        let parsed = try service.parseReport(from: image)

        // 横图必须解析出 67.6（图上真实印刷值），不能是 30、68.1 或 nil。
        XCTAssertEqual(parsed.weight ?? .nan, 67.6, accuracy: 0.05,
                       "横拍报告体重识别错误（真机曾显示 30 kg）——OCR 前需转正图片方向")
    }
}
