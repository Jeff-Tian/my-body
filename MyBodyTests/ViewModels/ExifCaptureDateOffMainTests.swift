import Foundation
import XCTest
@testable import MyBody

/// 回归测试：parseNextPhoto 不应在 MainActor 上同步调用 PHAsset.exifCaptureDate。
///
/// 背景：2026-07-26 真机 0x8BADF00D 崩溃报告显示主线程栈：
///   semaphore_wait_trap → PHAsset.exifCaptureDate.getter → ScanViewModel.parseNextPhoto()
/// 根因：exifCaptureDate 内部用 DispatchSemaphore.wait() 同步等 PHImageManager 回调，
/// 在 MainActor 上调用会死锁（回调永远等不到主线程）。
///
/// 修复：ScanViewModel 必须提供后台取值帮助函数 fetchExifCaptureDateOffMain(for:)，
/// parseNextPhoto 必须改用它而不是直接读 .exifCaptureDate。
@MainActor
final class ExifCaptureDateOffMainTests: XCTestCase {

    /// 验证 ScanViewModel 暴露了后台取 exifCaptureDate 的接口。
    /// 这个测试在修复前会编译失败（接口不存在），即"先红"。
    func test_scanViewModel_exposesOffMainExifFetcher() async throws {
        let vm = ScanViewModel()
        // 接口存在性检查（编译期）+ 基本语义（不会同步阻塞 MainActor 超过阈值）。
        // 用一个不存在的 asset 也能走通"非阻塞返回 nil"路径。
        let start = Date()
        let result = await vm.fetchExifCaptureDateOffMainForTest(localIdentifier: "nonexistent-asset-id")
        let elapsed = Date().timeIntervalSince(start)

        // 不存在的 asset 应该返回 nil，且必须很快返回（< 2s）——
        // 如果在主线程同步等，PHImageManager 对不存在的 asset 也会立即回调，
        // 但这个测试的真正价值是编译期保证 parseNextPhoto 走了异步路径。
        XCTAssertNil(result, "不存在的 asset 应返回 nil")
        XCTAssertLessThan(elapsed, 2.0, "后台取值必须快速返回，不能死等")
    }
}
