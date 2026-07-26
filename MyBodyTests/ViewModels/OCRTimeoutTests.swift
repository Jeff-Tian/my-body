import Foundation
import XCTest
@testable import MyBody

/// Tests that withCancellableDetached times out after 10 seconds when the underlying
/// task never completes (e.g. Vision OCR hangs on a pathological image).
@MainActor
final class OCRTimeoutTests: XCTestCase {

    /// A task that never completes, simulating a hung Vision OCR call.
    private func hangingTask() async -> String {
        // Park forever — this simulates handler.perform() never returning.
        await withCheckedContinuation { (_: CheckedContinuation<String, Never>) in
            // Never resume — simulates a deadlock/hang.
        }
    }

    func test_withCancellableDetached_timesOutAfter10Seconds() async throws {
        let vm = ScanViewModel()
        let start = Date()

        let result = await vm.withCancellableDetachedForTest(
            task: { await self.hangingTask() },
            onCancelled: { "cancelled" },
            onTimeout: { "timeout" },
            timeoutSeconds: 2 // 用 2 秒加速测试
        )

        let elapsed = Date().timeIntervalSince(start)
        XCTAssertEqual(result.value, "timeout", "Should return timeout marker")
        XCTAssertTrue(result.timedOut, "Should report timedOut=true")
        XCTAssertGreaterThanOrEqual(elapsed, 1.5, "Should wait at least ~2 seconds")
        XCTAssertLessThan(elapsed, 3.0, "Should not wait much longer than 2 seconds")
    }

    func test_withCancellableDetached_completesBeforeTimeout() async throws {
        let vm = ScanViewModel()

        let result = await vm.withCancellableDetachedForTest(
            task: { "completed" },
            onCancelled: { "cancelled" },
            onTimeout: { "timeout" },
            timeoutSeconds: 10
        )

        XCTAssertEqual(result.value, "completed", "Should return actual result when task completes quickly")
        XCTAssertFalse(result.timedOut, "Should not report timedOut when task completed normally")
    }

    func test_withCancellableDetached_cancellationStillWorks() async throws {
        let vm = ScanViewModel()
        let task = Task { @MainActor in
            await vm.withCancellableDetachedForTest(
                task: { await self.hangingTask() },
                onCancelled: { "cancelled" },
                onTimeout: { "timeout" },
                timeoutSeconds: 10
            )
        }

        // Cancel immediately
        task.cancel()
        let result = await task.value
        XCTAssertEqual(result.value, "cancelled", "Should return cancelled value on immediate cancellation")
        XCTAssertFalse(result.timedOut, "Should not report timedOut when cancelled")
    }

    // MARK: - 超时后 ViewModel 应进入错误状态（可复制诊断信息）

    /// 模拟一个永远挂起的 OCR 任务，验证超时后 ViewModel 设置了
    /// `ocrTimeoutError`（非 nil），且其中包含可复制的诊断文本。
    func test_parseTimeout_setsErrorStateWithDiagnosticText() async throws {
        let vm = ScanViewModel()
        // 用一个极短的内部超时来加速测试（通过 test hook 注入挂起任务 + 短超时）
        let diagnostic = await vm.simulateTimeoutForTest(timeoutSeconds: 1.5)

        XCTAssertFalse(diagnostic.isEmpty, "超时后应生成非空诊断文本")
        XCTAssertTrue(diagnostic.contains("超时") || diagnostic.contains("timeout"),
                      "诊断文本应包含超时关键字，实际: \(diagnostic)")
        // 诊断文本应包含有助于排查的信息（图片尺寸 / assetId / 阶段）
        XCTAssertTrue(diagnostic.contains("asset") || diagnostic.contains("Asset") || diagnostic.contains("照片"),
                      "诊断文本应包含 asset 相关信息，实际: \(diagnostic)")
    }
}
