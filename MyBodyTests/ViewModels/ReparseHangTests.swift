import Foundation
import SwiftData
import UIKit
import XCTest
@testable import MyBody

/// 回归测试：批量「重新识别」在 OCR 死锁（永远不返回）时不能无限卡住。
///
/// 事故：真机上点「重新识别」后卡在「重新识别中 1/1…」10 分钟无反应，
/// 取消按钮也被禁用。根因是 reparse 路径的 OCR 调用没有任何超时保护
/// （正常导入路径有 10 秒超时 + `ocrTimeoutError` 错误浮层）。
@MainActor
final class ReparseHangTests: XCTestCase {

    private func makeContainer() throws -> ModelContainer {
        let schema = Schema([InBodyRecord.self, OCRCorrection.self])
        let config = ModelConfiguration(isStoredInMemoryOnly: true)
        return try ModelContainer(for: schema, configurations: [config])
    }

    /// 一个永远不会 resume 的「OCR 执行」闭包，模拟 Vision 死锁。
    private func hangingOCR() async -> OCRService.ParsedReport? {
        await withCheckedContinuation { (_: CheckedContinuation<OCRService.ParsedReport?, Never>) in
            // 永不返回 —— 模拟 OCR 死锁
        }
    }

    /// 生成一张合法的 1x1 PNG 图片数据，避免 `UIImage(data:)` 返回 nil
    /// 而误入「从相册重新抓取」分支。
    private func makeTinyImageData() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4))
        let image = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
        }
        return image.pngData() ?? Data()
    }

    /// OCR 挂起时，reparse 应在超时后返回（而不是永远卡住），
    /// 且该记录计入失败，循环继续走到结束。
    func test_reparse_whenOCRHangs_timesOutAndReturns() async throws {
        let container = try makeContainer()
        let context = container.mainContext

        // 造一条带 photoData 的记录（避免走相册取图分支）。
        let record = InBodyRecord(
            photoData: makeTinyImageData(),
            photoAssetIdentifier: "asset-hang-1",
            photoCaptureDate: Date()
        )
        context.insert(record)
        try context.save()

        let vm = ScanViewModel()
        vm.setup(context: context)
        vm.duplicateAssetIds = ["asset-hang-1"]

        let start = Date()
        let result = await vm.reparseDuplicateRecords(
            ocrTimeoutSeconds: 2,
            performOCR: { _ in await self.hangingOCR() }
        )
        let elapsed = Date().timeIntervalSince(start)

        XCTAssertEqual(result.succeeded, 0, "OCR 挂起时不应成功")
        XCTAssertEqual(result.failed, 1, "OCR 挂起超时应计为失败")
        XCTAssertLessThan(elapsed, 5.0, "必须在超时后返回，不能无限卡住，实际耗时 \(elapsed)s")
    }

    /// 超时后应把可复制的诊断信息写进 `ocrTimeoutError`，
    /// 供 PhotoScanView 的错误浮层展示（含 assetId、阶段）。
    func test_reparse_whenOCRHangs_setsDiagnosticError() async throws {
        let container = try makeContainer()
        let context = container.mainContext

        let record = InBodyRecord(
            photoData: makeTinyImageData(),
            photoAssetIdentifier: "asset-hang-2",
            photoCaptureDate: Date()
        )
        context.insert(record)
        try context.save()

        let vm = ScanViewModel()
        vm.setup(context: context)
        vm.duplicateAssetIds = ["asset-hang-2"]

        _ = await vm.reparseDuplicateRecords(
            ocrTimeoutSeconds: 1.5,
            performOCR: { _ in await self.hangingOCR() }
        )

        let diagnostic = vm.ocrTimeoutError ?? ""
        XCTAssertFalse(diagnostic.isEmpty, "超时后必须写入诊断信息供报错框展示")
        XCTAssertTrue(diagnostic.contains("asset-hang-2"),
                      "诊断信息应包含 assetId 以便定位，实际: \(diagnostic)")
    }

    /// 正常（不挂起）的 OCR 在超时保护下仍应成功——超时机制不能误伤正常路径。
    func test_reparse_whenOCRReturnsNormally_succeeds() async throws {
        let container = try makeContainer()
        let context = container.mainContext

        let record = InBodyRecord(
            photoData: makeTinyImageData(),
            photoAssetIdentifier: "asset-ok-1",
            photoCaptureDate: Date()
        )
        context.insert(record)
        try context.save()

        let vm = ScanViewModel()
        vm.setup(context: context)
        vm.duplicateAssetIds = ["asset-ok-1"]

        let result = await vm.reparseDuplicateRecords(
            ocrTimeoutSeconds: 5,
            performOCR: { _ in
                var report = OCRService.ParsedReport()
                report.weight = 67.6
                return report
            }
        )

        XCTAssertEqual(result.succeeded, 1, "正常 OCR 应成功，实际 errors=\(result.errors)")
        XCTAssertEqual(result.failed, 0)
        XCTAssertNil(vm.ocrTimeoutError, "正常路径不应触发超时错误")
    }

    /// 取消应能中断 reparse 循环（取消按钮可用的配套行为）。
    func test_reparse_canBeCancelled() async throws {
        let container = try makeContainer()
        let context = container.mainContext

        let record = InBodyRecord(
            photoData: makeTinyImageData(),
            photoAssetIdentifier: "asset-cancel-1",
            photoCaptureDate: Date()
        )
        context.insert(record)
        try context.save()

        let vm = ScanViewModel()
        vm.setup(context: context)
        vm.duplicateAssetIds = ["asset-cancel-1"]

        let task = Task { @MainActor in
            await vm.reparseDuplicateRecords(
                ocrTimeoutSeconds: 30,
                performOCR: { _ in await self.hangingOCR() }
            )
        }
        task.cancel()
        let result = await task.value

        // 取消后循环应立即退出（不必等到 30 秒超时）
        XCTAssertEqual(result.succeeded, 0, "取消后不应成功")
    }
}
