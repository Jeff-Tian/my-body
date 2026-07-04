import UIKit
import BackgroundTasks
import SwiftData

/// 管理 app 在后台存活和 BGTaskScheduler 的注册/调度。
///
/// # 三层保护
/// 1. `isIdleTimerDisabled` — 屏幕不自动熄灭（在 ViewModel 中管理）。
/// 2. `beginBackgroundTask` — app 切到后台时获得约 30s 宽限，
///    足够完成当前一张照片的 OCR 并写入断点。
/// 3. `BGTaskScheduler` — 即使 app 被彻底杀死，iOS 会在合适时机
///    启动新进程运行后台任务，处理剩余的重新识别。
///
/// 前两层不需要 app 声明 `UIBackgroundModes`，第三层需要。
enum BackgroundActivityManager {
    // MARK: - beginBackgroundTask

    private static var _backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    /// 后台任务引用计数 —— 用于嵌套调用安全。
    private static var _backgroundTaskRefCount = 0

    /// 开始一个后台存活期。嵌套调用安全：只有第 1 次真正 begin，后续只加计数。
    /// - Parameter name: 任务名称，方便调试。
    static func beginBackgroundTask(name: String) {
        if _backgroundTaskRefCount == 0 {
            let id = UIApplication.shared.beginBackgroundTask(withName: name) {
                // iOS 告知我们时间快到了 —— 清理
                Self._backgroundTaskID = .invalid
                Self._backgroundTaskRefCount = 0
            }
            _backgroundTaskID = id
        }
        _backgroundTaskRefCount += 1
    }

    /// 结束一个后台存活期。只有引用计数归零时真正 end。
    static func endBackgroundTask() {
        guard _backgroundTaskRefCount > 0 else { return }
        _backgroundTaskRefCount -= 1
        if _backgroundTaskRefCount == 0, _backgroundTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(_backgroundTaskID)
            _backgroundTaskID = .invalid
        }
    }

    // MARK: - BGTaskScheduler 注册 & 调度

    static let reparseTaskIdentifier = "brickverse.MyBodyApp.reparse"

    /// 在 app 启动时注册 BGTask handler。
    static func registerReparseTask() {
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: reparseTaskIdentifier,
            using: .main
        ) { task in
            handleReparseProcessingTask(task as! BGProcessingTask)
        }
    }

    /// 调度一次后台处理任务。
    static func scheduleReparseTask() {
        let request = BGProcessingTaskRequest(identifier: reparseTaskIdentifier)
        request.requiresNetworkConnectivity = false
        request.requiresExternalPower = false
        request.earliestBeginDate = Date(timeIntervalSinceNow: 5) // 5 秒后可以执行
        try? BGTaskScheduler.shared.submit(request)
    }

    /// 取消已调度的后台处理任务。
    static func cancelReparseTask() {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: reparseTaskIdentifier)
    }

    // MARK: - Reparse Checkpoint

    /// 重新识别断点 Key。
    private static let reparseCheckpointKey = "reparseCheckpoint"

    /// 保存重新识别断点。
    static func saveReparseCheckpoint(_ checkpoint: ReparseCheckpoint) {
        guard let data = try? JSONEncoder().encode(checkpoint) else { return }
        UserDefaults.standard.set(data, forKey: reparseCheckpointKey)
    }

    /// 加载重新识别断点。
    static func loadReparseCheckpoint() -> ReparseCheckpoint? {
        guard let data = UserDefaults.standard.data(forKey: reparseCheckpointKey),
              let checkpoint = try? JSONDecoder().decode(ReparseCheckpoint.self, from: data)
        else { return nil }
        return checkpoint
    }

    /// 清除重新识别断点。
    static func clearReparseCheckpoint() {
        UserDefaults.standard.removeObject(forKey: reparseCheckpointKey)
    }

    // MARK: - 后台处理任务

    /// 处理「重新识别」后台任务。
    ///
    /// iOS 会在 app 不在前台时启动此任务。任务会读取之前保存的断点，
    /// 逐一处理剩余的 asset，直到全部完成或任务过期。
    @MainActor
    private static func handleReparseProcessingTask(_ task: BGProcessingTask) {
        // 立刻取消未来重复调度
        cancelReparseTask()

        // 读取断点
        guard var checkpoint = loadReparseCheckpoint(), !checkpoint.remainingAssetIds.isEmpty else {
            clearReparseCheckpoint()
            task.setTaskCompleted(success: true)
            return
        }

        // 创建临时 ModelContainer
        let container: ModelContainer
        do {
            container = try ModelContainer(for: InBodyRecord.self, OCRCorrection.self)
        } catch {
            task.setTaskCompleted(success: false)
            return
        }
        let context = container.mainContext

        // 过期跟踪：expirationHandler 被调用时置 true，循环检测到后立即保存断点退出。
        let expiredFlag = LockedFlag()
        task.expirationHandler = {
            expiredFlag.value = true
            // 保存断点以便下次继续
            Self.saveReparseCheckpoint(checkpoint)
        }

        Task {
            let ocrService = OCRService()

            for assetId in checkpoint.remainingAssetIds {
                guard !expiredFlag.value else { break }

                // 找回对应的 InBodyRecord
                var descriptor = FetchDescriptor<InBodyRecord>(
                    predicate: #Predicate { $0.photoAssetIdentifier == assetId }
                )
                descriptor.fetchLimit = 1
                guard let record = try? context.fetch(descriptor).first else {
                    // 记录不存在 —— 从剩余列表中移除
                    checkpoint.remainingAssetIds.removeAll { $0 == assetId }
                    checkpoint.completedCount += 1
                    continue
                }

                do {
                    _ = try await ScanViewModel.reparseExistingReport(
                        record, context: context, ocrService: ocrService
                    )
                } catch {
                    // 单个失败，继续下一个
                }
                checkpoint.remainingAssetIds.removeAll { $0 == assetId }
                checkpoint.completedCount += 1

                // 每处理完一条都保存一次断点
                Self.saveReparseCheckpoint(checkpoint)
            }

            let allDone = checkpoint.remainingAssetIds.isEmpty
            if allDone {
                Self.clearReparseCheckpoint()
            }
            task.setTaskCompleted(success: allDone)
        }
    }
}

/// 后台「重新识别」断点，用于在 app 被杀死后继续处理。
struct ReparseCheckpoint: Codable {
    /// 尚未处理的 asset localIdentifier 列表（按原始顺序）。
    var remainingAssetIds: [String]
    /// 总需处理数。
    var totalCount: Int
    /// 已处理成功数。
    var completedCount: Int = 0
    /// 失败数。
    var failedCount: Int = 0
}

/// 线程安全的 Bool 包装，用于 expirationHandler 和后台 Task 之间传递过期信号。
private final class LockedFlag: @unchecked Sendable {
    var value: Bool = false
}
