import Foundation
import SwiftData
import SwiftUI
import Photos
import UIKit

@MainActor
@Observable
final class ScanViewModel {
    var isScanning = false
    var scanProgress: Double = 0
    var totalCount: Int = 0
    var processedCount: Int = 0
    var stageMessage: String = ""
    var scannedPhotos: [ScannedPhoto] = []
    var showConfirmation = false

    var currentParseIndex = 0
    var currentThumbnail: UIImage?
    var currentAsset: PHAsset?
    var isParsing = false
    var parseStageMessage: String = ""
    /// 用户请求跳过当前卡住的照片时置为 true。
    /// 跳过不会终止整个批次，而是继续下一张。
    var skipRequested = false

    /// 批量识别并保存完成后置为 true，View 据此关闭 sheet。
    var batchFinished = false
    /// 批量导入完成时的统计
    var savedCount = 0
    var skippedCount = 0
    /// 因已存在同一照片的记录而跳过的数量（幂等去重）
    var duplicateCount = 0
    /// 本次批量中因去重而被跳过的 PHAsset.localIdentifier 列表。
    /// 批量结束后 UI 据此询问用户是否要对这些已有记录重新跑一遍 OCR。
    var duplicateAssetIds: [String] = []

    /// 批量「重新识别」进度：当前正在处理第几条（1-based 由 UI 决定）。
    var reparseIndex: Int = 0
    /// 批量「重新识别」进度：总条数（即 `duplicateAssetIds.count` 启动快照）。
    var reparseTotal: Int = 0

    /// OCR 超时/失败时的诊断信息。非 nil 时 UI 显示错误界面（含可复制文本）。
    /// 置为 nil 可清除错误（用户点了「重试」或「跳过」）。
    var ocrTimeoutError: String?

    private let photoService = PhotoScanService()
    private let ocrService = OCRService()
    private var modelContext: ModelContext?
    private var progressObserver: Task<Void, Never>?
    /// 当前 parseNextPhoto 的 Task 引用，用于跳过时调用 .cancel()。
    /// 仅靠 skipRequested 标志无法中断 withTaskCancellationHandler 的 await，
    /// 必须真正 cancel Task 才能让 onCancel 立即触发。
    private var parseTask: Task<Void, Never>?
    /// 标记当前 `parseNextPhoto` 流程是否属于「相册批量扫描」上下文。
    /// 仅在该上下文下才把识别进度写入扫描断点（单张导入不属于任何扫描区间，
    /// 不应改动断点状态）。
    private var isBatchScanContext = false

    /// 手动选择导入：预加载的 PHAsset 列表。非空时跳过相册扫描。
    internal var preloadedAssets: [PHAsset] = []

    /// 是否为手动选择导入模式（用于 UI 区分显示）。
    var isManualImport: Bool {
        !preloadedAssets.isEmpty
    }

    func setup(context: ModelContext) {
        self.modelContext = context
    }

    func startScan() async {
        LoggerService.shared.log("[ScanViewModel.startScan] 被调用")
        // 重置上次跳过残留的状态，避免 skipRequested 等标志影响新一轮扫描
        skipRequested = false
        isParsing = false
        currentParseIndex = 0
        skippedCount = 0
        parseTask?.cancel()
        parseTask = nil

        isScanning = true
        isBatchScanContext = true
        scanProgress = 0
        totalCount = 0
        processedCount = 0
        stageMessage = ""
        scannedPhotos = []
        preloadedAssets = []

        // Mirror photoService counts into this view model
        progressObserver?.cancel()
        progressObserver = Task { [weak self] in
            while let self, !Task.isCancelled {
                self.totalCount = self.photoService.totalCount
                self.processedCount = self.photoService.processedCount
                self.scanProgress = self.photoService.scanProgress
                self.stageMessage = self.photoService.stageMessage
                try? await Task.sleep(nanoseconds: 100_000_000)  // 0.1s
            }
        }

        await photoService.scanPhotoLibrary()

        progressObserver?.cancel()
        scannedPhotos = photoService.scannedPhotos
        totalCount = photoService.totalCount
        processedCount = photoService.processedCount
        stageMessage = photoService.stageMessage
        scanProgress = 1.0
        isScanning = false

        // 过滤掉已经在之前的扫描中处理过的照片，避免它们在确认界面中出现。
        // iOS 不支持真正的"移动"（从 Library 移除），但我们可以从 UI 中隐藏它们。
        let alreadyProcessedCount = scannedPhotos.count
        scannedPhotos = filterAlreadyProcessed(scannedPhotos)
        let filteredOut = alreadyProcessedCount - scannedPhotos.count
        if filteredOut > 0 {
            LoggerService.shared.log("[ScanViewModel] 过滤了 \(filteredOut) 张已处理照片")
        }

        guard !scannedPhotos.isEmpty else { return }

        // 若本次是「识别阶段断点续传」（上次扫完但识别中断），直接跳过确认网格，
        // 自动从上次的识别进度继续。已保存的记录会被去重逻辑跳过。
        if photoService.resumedRecognition {
            currentParseIndex = 0
            isParsing = true
            startParsing()
        } else {
            showConfirmation = true
        }
    }

    /// 单张照片导入：将预加载的 PHAsset 放入 scannedPhotos，设置 showConfirmation = true，
    /// 让用户在确认网格中看到这张照片（默认选中），点击「开始识别」后进入解析流程。
    /// 这样单张导入和批量扫描走完全相同的 UI 和逻辑。
    func startManualImport(from assets: [PHAsset]) async {
        LoggerService.shared.log("[ScanViewModel.startManualImport] 被调用, asset count = \(assets.count)")
        reset()
        preloadedAssets = assets
        isBatchScanContext = false

        LoggerService.shared.log("[ScanViewModel.startManualImport] 开始加载缩略图")
        var photos: [ScannedPhoto] = []
        for asset in assets {
            let thumb = await photoService.loadFullImage(for: asset)
            var photo = ScannedPhoto(asset: asset, thumbnail: thumb)
            photo.isSelected = true
            photos.append(photo)
        }
        LoggerService.shared.log("[ScanViewModel.startManualImport] 缩略图加载完成, loaded count = \(photos.count)")
        scannedPhotos = photos
        totalCount = photos.count
        showConfirmation = true

        LoggerService.shared.log("[ScanViewModel.startManualImport] 完成, showConfirmation = \(showConfirmation), scannedPhotos.count = \(scannedPhotos.count)")
    }

    func toggleSelection(for photo: ScannedPhoto) {
        if let idx = scannedPhotos.firstIndex(where: { $0.id == photo.id }) {
            scannedPhotos[idx].isSelected.toggle()
        }
    }

    var selectedPhotos: [ScannedPhoto] {
        scannedPhotos.filter { $0.isSelected }
    }

    /// 用户请求跳过当前卡住的那张照片，继续识别下一张。
    /// 与取消不同，跳过不会终止整个批次，只是放弃当前这张未完成的识别。
    func skipCurrentPhoto() {
        LoggerService.shared.log("[ScanViewModel.skipCurrentPhoto] 被调用")
        skipRequested = true
        parseTask?.cancel()
    }

    /// 超时后用户点击「跳过此照片」时调用。
    /// 与 skipCurrentPhoto 不同：超时时 parseNextPhoto 可能已经 return 了
    /// （continuation 被 GCD 定时器 resume），parseTask 可能已经结束，
    /// 所以不能靠 cancel parseTask 来跳过。而是直接推进索引并启动新 Task。
    func skipAfterTimeout() {
        LoggerService.shared.log("[ScanViewModel.skipAfterTimeout] 被调用, currentParseIndex=\(currentParseIndex)")
        ocrTimeoutError = nil
        skippedCount += 1
        currentParseIndex += 1
        parseStageMessage = ""
        if currentParseIndex < selectedPhotos.count {
            startParsing()
        } else {
            finishBatch()
        }
    }

    /// 仅关闭超时错误浮层，不推进任何状态。
    /// 用于批量「重新识别」场景：超时后 reparse 循环已自行继续/结束，
    /// 浮层只需关闭，不能调 `skipAfterTimeout`（那会污染单张导入的索引状态）。
    func dismissOCRTimeoutError() {
        ocrTimeoutError = nil
    }

    /// 主线程看门狗：检测主线程是否被同步阻塞。
    /// 在后台 GCD 线程上每 2 秒向主队列派发一个空 block，如果 1 秒内没执行，
    /// 说明主线程被卡死，打印线程栈到 stderr（Xcode Console 可见）。
    /// 这是纯 GCD 实现，不依赖 Swift concurrency，主线程卡死时仍能工作。
    private final class MainThreadWatchdog {
        private var timer: DispatchSourceTimer?
        private let queue = DispatchQueue(label: "com.mybody.watchdog", qos: .utility)

        func start() {
            stop()
            let t = DispatchSource.makeTimerSource(queue: queue)
            t.schedule(deadline: .now(), repeating: 2.0)
            t.setEventHandler { [weak self] in
                self?.checkMainThread()
            }
            t.resume()
            timer = t
        }

        func stop() {
            timer?.cancel()
            timer = nil
        }

        private func checkMainThread() {
            var executed = false
            let sema = DispatchSemaphore(value: 0)
            DispatchQueue.main.async {
                executed = true
                sema.signal()
            }
            let result = sema.wait(timeout: .now() + 1.0)
            if result == .timedOut && !executed {
                // 主线程被阻塞超过 1 秒！
                print("[Watchdog] ⚠️ 主线程被阻塞超过 1 秒！")
                print("[Watchdog] 当前时间: \(Date())")
                // 打印主线程栈（通过 signal 方式太复杂，这里用简单提示）
                print("[Watchdog] 请立即在 Xcode 中点击 Debug > Pause，查看主线程栈！")
            }
        }

        deinit { stop() }
    }

    private var watchdog: MainThreadWatchdog?

    /// 启动 parseNextPhoto 并存储 Task 引用，供 skipCurrentPhoto 使用。
    func startParsing() {
        LoggerService.shared.log("[ScanViewModel.startParsing] 被调用")
        parseTask?.cancel()
        // 启动主线程看门狗
        watchdog = MainThreadWatchdog()
        watchdog?.start()
        // 使用 Task { @MainActor in ... } 确保 parseNextPhoto 在主 actor 上运行，
        // 这样 withTaskCancellationHandler 的 onCancel 才能正确触发。
        parseTask = Task { @MainActor [weak self] in
            await self?.parseNextPhoto()
        }
    }

    func parseNextPhoto() async {
        LoggerService.shared.log("[ScanViewModel.parseNextPhoto] 被调用, selectedPhotos.count = \(selectedPhotos.count), currentParseIndex = \(currentParseIndex)")

        // 批量解析（OCR + 写库）可能持续数分钟。
        // 保持屏幕常亮，避免锁屏后系统挂起/终止 app 导致整批前功尽弃。
        // 该方法会递归调用自己，每层 defer 独立保存/恢复原值，因此嵌套安全。
        let previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        // 后台宽限：即使切到后台（来电/切 app/锁屏），争取 30s 把当前照片跑完。
        BackgroundActivityManager.beginBackgroundTask(name: "ParsePhoto")
        defer {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
            BackgroundActivityManager.endBackgroundTask()
        }

        let selected = selectedPhotos
        guard currentParseIndex < selected.count else {
            LoggerService.shared.log("[ScanViewModel.parseNextPhoto] 没有更多照片需要处理, 调用 finishBatch")
            finishBatch()
            return
        }

        // 清除上一次的超时错误（开始处理新的一张）
        ocrTimeoutError = nil

        // 检查用户是否已请求跳过当前照片
        // （取消按钮不再 cancel Task，所以这里只处理跳过场景）
        guard !Task.isCancelled else {
            // 用户点了"跳过"：不终止整个批次，而是放弃当前照片继续下一张。
            // 必须启动一个新的 Task 来跑下一张，因为当前 Task 已被 cancel，
            // 在被取消的 Task 里递归调用 parseNextPhoto() 会立即命中
            // Task.isCancelled 检查而误判为取消。
            if skipRequested {
                skipRequested = false
                skippedCount += 1
                currentParseIndex += 1
                parseStageMessage = ""
                startParsing()
                return
            }
            // 非 skip 的 cancel（理论上现在不会走到这里，因为取消按钮不再 cancel Task，
            // 但保留兜底以防外部调用）：直接结束解析。
            isParsing = false
            return
        }

        isParsing = true
        let photo = selected[currentParseIndex]
        currentAsset = photo.asset
        currentThumbnail = photo.thumbnail
        parseStageMessage = "正在加载图片…"

        // 幂等：若已导入过同一张相册照片，直接跳过，避免重复记录。
        let assetId = photo.asset.localIdentifier
        if let context = modelContext, recordExists(forAssetId: assetId, in: context) {
            duplicateCount += 1
            duplicateAssetIds.append(assetId)
            // 该照片已识别（之前已导入），记入识别进度断点。
            if isBatchScanContext {
                photoService.recordRecognized(assetIdentifier: assetId)
            }
            currentParseIndex += 1
            parseStageMessage = ""
            // 检查跳过（取消按钮不再 cancel Task，这里只处理跳过）
            guard !Task.isCancelled else {
                isParsing = false
                return
            }
            if currentParseIndex < selected.count {
                await parseNextPhoto()
            } else {
                finishBatch()
            }
            return
        }

        let imageResult = await withCancellableDetached { [photoService] in
            await photoService.loadFullImage(for: photo.asset)
        } onCancelled: {
            nil
        } onTimeout: {
            nil
        } diagnosticContext: { [assetId] in
            """
            阶段: 加载原图
            Asset ID: \(assetId)
            Asset 创建时间: \(photo.asset.creationDate.map { ISO8601DateFormatter().string(from: $0) } ?? "未知")
            像素尺寸: \(photo.asset.pixelWidth)×\(photo.asset.pixelHeight)
            """
        }
        let image = imageResult.value

        // 图片加载超时：直接跳过这张照片，不继续 OCR
        if imageResult.timedOut {
            LoggerService.shared.log("[ScanViewModel.parseNextPhoto] 图片加载超时，跳过 assetId=\(assetId)")
            skippedCount += 1
            currentParseIndex += 1
            parseStageMessage = ""
            // 超时后不递归调用 parseNextPhoto（可能仍处于不良状态），
            // 而是启动新 Task 处理下一张
            if currentParseIndex < selected.count {
                startParsing()
            } else {
                finishBatch()
            }
            return
        }

        // 检查用户是否已请求跳过当前照片
        guard !Task.isCancelled else {
            // 用户点了"跳过"：不终止整个批次，而是放弃当前照片继续下一张。
            // 必须启动一个新的 Task，因为当前 Task 已被 cancel。
            if skipRequested {
                skipRequested = false
                skippedCount += 1
                currentParseIndex += 1
                parseStageMessage = ""
                startParsing()
                return
            }
            isParsing = false
            return
        }

        var finalReport: OCRService.ParsedReport
        if let image {
            parseStageMessage = "正在识别文字…"
            let ocr = ocrService
            // 先把所有已登记的纠正读进内存快照，避免在后台线程触碰 SwiftData。
            let snapshot: [String: [String: Double]] = {
                guard let context = modelContext else { return [:] }
                let all = (try? context.fetch(FetchDescriptor<OCRCorrection>())) ?? []
                var dict: [String: [String: Double]] = [:]
                for row in all {
                    dict[row.fieldName, default: [:]][row.rawText] = row.correctedValue
                }
                return dict
            }()
            let lookup: (String, String) -> Double? = { field, raw in
                snapshot[field]?[OCRCorrection.normalize(raw)]
            }
            // 关键修复：OCR 的 handler.perform([request]) 是同步阻塞调用，
            // 无法被 Task 取消中断。若用 .value 等待，主 actor 会被卡住
            // 直到 OCR 跑完（模拟器上单张可能数十秒），用户点取消无反应。
            //
            // 方案：用 continuation 把 OCR 放到 detached task 里跑，主 actor
            // 只 await continuation。取消时立即 resume continuation 返回失败
            // 报告，不再等待 OCR。detached task 仍会在后台跑完（Vision perform
            // 不可中断），但其结果被丢弃。
            let ocrResult = await withCancellableDetached {
                do {
                    return try ocr.parseReport(from: image, corrections: lookup)
                } catch {
                    var failed = OCRService.ParsedReport()
                    failed.failedFields = Set(["all"])
                    return failed
                }
            } onCancelled: {
                var failed = OCRService.ParsedReport()
                failed.failedFields = Set(["all"])
                return failed
            } onTimeout: {
                var failed = OCRService.ParsedReport()
                failed.failedFields = Set(["all"])
                return failed
            } diagnosticContext: { [assetId] in
                let imgSize = image.size
                let imgScale = image.scale
                return """
                阶段: OCR 文字识别 (Vision handler.perform)
                Asset ID: \(assetId)
                图片尺寸(pt): \(Int(imgSize.width))×\(Int(imgSize.height)) @\(imgScale)x
                图片像素: \(Int(imgSize.width * imgScale))×\(Int(imgSize.height * imgScale))
                OCR 纠正项数: \(snapshot.count)
                """
            }
            let result = ocrResult.value

            // OCR 超时：跳过这张照片，不继续保存/写库
            if ocrResult.timedOut {
                LoggerService.shared.log("[ScanViewModel.parseNextPhoto] OCR 超时，跳过 assetId=\(assetId)")
                skippedCount += 1
                currentParseIndex += 1
                parseStageMessage = ""
                // 超时后启动新 Task 处理下一张（当前 Task 可能处于不良状态）
                if currentParseIndex < selected.count {
                    startParsing()
                } else {
                    finishBatch()
                }
                return
            }

            // 若因取消提前返回（result 为默认空报告），交给后续检查处理。
            if Task.isCancelled {
                // 用户点了"跳过"：放弃当前照片继续下一张。
                // 必须启动一个新的 Task，因为当前 Task 已被 cancel。
                if skipRequested {
                    skipRequested = false
                    skippedCount += 1
                    currentParseIndex += 1
                    parseStageMessage = ""
                    startParsing()
                    return
                }
                isParsing = false
                return
            }
            // 回到主 actor 后再把 useCount 累加上去
            if let context = modelContext {
                for (field, raw) in result.rawTexts {
                    let key = OCRCorrection.normalize(raw)
                    if snapshot[field]?[key] != nil {
                        var desc = FetchDescriptor<OCRCorrection>(
                            predicate: #Predicate { $0.fieldName == field && $0.rawText == key }
                        )
                        desc.fetchLimit = 1
                        if let row = (try? context.fetch(desc))?.first {
                            row.useCount += 1
                            row.updatedAt = Date()
                        }
                    }
                }
                try? context.save()
            }
            finalReport = result
        } else {
            // 图片加载失败（Mac "Designed for iPhone" 或 iCloud 原图未下载）：
            // 仍然创建一条空记录，用户稍后手动补录。
            var fallback = OCRService.ParsedReport()
            fallback.failedFields = Set(["all"])
            finalReport = fallback
            skippedCount += 1
        }

        if finalReport.scanDate == nil {
            finalReport.scanDate = photo.asset.creationDate
        }

        // 自动保存：把照片数据一起存下来，以便日后核对。
        if let context = modelContext {
            let photoData = image?.jpegData(compressionQuality: 0.7)
            // 修复 0x8BADF00D 死锁：exifCaptureDate 内部用 DispatchSemaphore.wait()
            // 同步等 PHImageManager 回调，在 MainActor 上调用会死锁（主线程栈：
            // semaphore_wait_trap → PHAsset.exifCaptureDate.getter）。
            // 必须在后台线程取值。
            let captureDate = await fetchExifCaptureDateOffMain(
                localIdentifier: photo.asset.localIdentifier
            )
            let record = finalReport.toRecord(
                photoData: photoData,
                assetIdentifier: photo.asset.localIdentifier,
                photoCaptureDate: captureDate
            )
            context.insert(record)
            try? context.save()
            savedCount += 1

                // Pre-generate thumbnail asynchronously and attach to the saved record
                Task.detached {
                    guard let data = photoData, let img = UIImage(data: data) else { return }
                    let targetSize = CGSize(width: 200, height: 200)
                    let renderer = UIGraphicsImageRenderer(size: targetSize)
                    let thumb = renderer.image { _ in img.draw(in: CGRect(origin: .zero, size: targetSize)) }
                    if let png = thumb.pngData() {
                        await MainActor.run {
                            record.thumbnailData = png
                            try? context.save()
                        }
                    }
                }

            // 可选：把体重写入系统「健康」App。失败时静默忽略，避免阻塞批量导入。
            // 带 SyncIdentifier(record.id)，重复扫描同一张相册照片不会产生重复 HK 样本。
            if UserDefaults.standard.bool(forKey: "syncWeightToHealth"),
               let weight = record.weight {
                let date = record.dateTimeForHealthKit
                let recordID = record.id
                Task.detached {
                    try? await HealthKitService.shared.saveWeight(weight, date: date, recordID: recordID)
                }
            }
        }

        // 该照片识别 + 保存完成，记入识别进度断点，用于中断后续传。
        if isBatchScanContext {
            photoService.recordRecognized(assetIdentifier: photo.asset.localIdentifier)
        }

        currentParseIndex += 1
        parseStageMessage = ""

        // 检查跳过（取消按钮不再 cancel Task）
        guard !Task.isCancelled else {
            isParsing = false
            return
        }

        // 继续下一张，直到全部处理完。
        if currentParseIndex < selected.count {
            await parseNextPhoto()
        } else {
            finishBatch()
        }
    }

    /// 批量识别全部完成时调用：标记整条流水线（扫描→识别→保存）完成，
    /// 这样下次进入不会再续传，而是从头开始一次全新扫描。
    private func finishBatch() {
        LoggerService.shared.log("[ScanViewModel.finishBatch] 被调用, isBatchScanContext = \(isBatchScanContext)")
        watchdog?.stop()
        watchdog = nil
        if isBatchScanContext {
            photoService.recordRecognitionCompleted()
        }
        // 批量完全结束，清理可能残留的重新识别断点。
        BackgroundActivityManager.clearReparseCheckpoint()
        batchFinished = true
        isParsing = false
        parseTask = nil
        LoggerService.shared.log("[ScanViewModel.finishBatch] 完成, batchFinished = \(batchFinished)")
    }

    func reset() {
        parseTask?.cancel()
        parseTask = nil
        watchdog?.stop()
        watchdog = nil
        currentParseIndex = 0
        currentThumbnail = nil
        currentAsset = nil
        isParsing = false
        skipRequested = false
        showConfirmation = false
        scannedPhotos = []
        parseStageMessage = ""
        batchFinished = false
        savedCount = 0
        skippedCount = 0
        duplicateCount = 0
        duplicateAssetIds = []
        reparseIndex = 0
        reparseTotal = 0
        ocrTimeoutError = nil
        isBatchScanContext = false
        preloadedAssets = []
        // 用户手动复位，丢弃可能残留的重新识别断点。
        BackgroundActivityManager.clearReparseCheckpoint()
    }

    /// 判断相册 assetId 是否已存在对应的 InBodyRecord，用于批量导入去重。
    private func recordExists(forAssetId assetId: String, in context: ModelContext) -> Bool {
        var descriptor = FetchDescriptor<InBodyRecord>(
            predicate: #Predicate { $0.photoAssetIdentifier == assetId }
        )
        descriptor.fetchLimit = 1
        let count = (try? context.fetchCount(descriptor)) ?? 0
        return count > 0
    }

    /// 过滤掉之前已经处理过的照片（已有对应 InBodyRecord）。
    ///
    /// iOS Photos 框架不支持真正的"移动"照片（从 Library 中移除仅保留在自定义相册），
    /// 所以已处理过的照片每次扫描仍会被 PHAsset.fetchAssets 返回。
    /// 此方法在结果显示前过滤它们，避免用户看到已处理的照片出现在确认网格中。
    private func filterAlreadyProcessed(_ photos: [ScannedPhoto]) -> [ScannedPhoto] {
        guard let context = modelContext else { return photos }
        return photos.filter { photo in
            !recordExists(forAssetId: photo.asset.localIdentifier, in: context)
        }
    }

    // MARK: - Re-parse existing report

    enum ReparseError: LocalizedError {
        case noOriginalPhoto
        case photoNotInAlbum
        case imageLoadFailed
        case ocrFailed

        var errorDescription: String? {
            switch self {
            case .noOriginalPhoto:
                return "该记录没有关联的原始照片，无法重新识别。"
            case .photoNotInAlbum:
                return "原始照片已不在相册中（可能已被删除），无法重新识别。"
            case .imageLoadFailed:
                return "无法加载原图（可能 iCloud 原图尚未下载），请稍后再试。"
            case .ocrFailed:
                return "OCR 识别失败，请稍后再试。"
            }
        }
    }

    /// 对已有记录的原始照片重新跑一次 OCR，并就地覆盖数值字段。
    ///
    /// - 复用 `parseNextPhoto()` 的 OCR + 纠正快照 + useCount 累加管道。
    /// - 不改动去重逻辑：本函数是用户显式触发的"重新识别"路径，
    ///   绕过 PHAsset 去重并直接写回同一条记录。
    /// - 不读写 `wasManuallyEdited` 之类的手工编辑标记（模型当前未提供该字段，
    ///   由调用方在 UI 上做确认即可，后续可作为增强）。
    /// - Returns: 新解析出的 `ParsedReport`，调用方可用来展示前后对比。
    /// - Throws: `ReparseError` —— 见各 case 说明。
    @MainActor
    /// - Parameter performOCR: 可注入的 OCR 执行闭包（主要用于测试，注入挂起/桩实现）。
    ///   传 nil 时走真实 `OCRService.parseReport`。
    static func reparseExistingReport(
        _ record: InBodyRecord,
        context: ModelContext,
        ocrService: OCRService = OCRService(),
        performOCR: (@Sendable (UIImage) async -> OCRService.ParsedReport?)? = nil
    ) async throws -> OCRService.ParsedReport {
        // 解析原图来源：优先用随记录持久化的 `photoData`（始终本地、不依赖相册/权限/iCloud），
        // 仅当没有 photoData 时才回退到通过 `photoAssetIdentifier` 重新从相册抓取 PHAsset。
        // 这样在"受限相册访问/单张 Data 导入"（assetIdentifier 为 nil）等场景下也能重新识别。
        let image: UIImage
        var resolvedAsset: PHAsset?

        if let data = record.photoData, let stored = UIImage(data: data) {
            image = stored
        } else if let assetId = record.photoAssetIdentifier, !assetId.isEmpty {
            let fetch = PHAsset.fetchAssets(withLocalIdentifiers: [assetId], options: nil)
            guard let asset = fetch.firstObject else {
                throw ReparseError.photoNotInAlbum
            }
            let photoService = PhotoScanService()
            guard let loaded = await photoService.loadFullImage(for: asset) else {
                throw ReparseError.imageLoadFailed
            }
            image = loaded
            resolvedAsset = asset
        } else {
            throw ReparseError.noOriginalPhoto
        }

        // 把已登记的 OCR 纠正读进内存快照，避免在后台线程触碰 SwiftData。
        let snapshot: [String: [String: Double]] = {
            let all = (try? context.fetch(FetchDescriptor<OCRCorrection>())) ?? []
            var dict: [String: [String: Double]] = [:]
            for row in all {
                dict[row.fieldName, default: [:]][row.rawText] = row.correctedValue
            }
            return dict
        }()
        let lookup: (String, String) -> Double? = { field, raw in
            snapshot[field]?[OCRCorrection.normalize(raw)]
        }

        let ocr = ocrService
        let result: OCRService.ParsedReport?
        if let performOCR {
            // 测试注入路径：超时保护由调用方（reparseDuplicateRecords）负责。
            result = await performOCR(image)
        } else {
            result = await Task.detached(priority: .userInitiated) {
                try? ocr.parseReport(from: image, corrections: lookup)
            }.value
        }

        guard var parsed = result else {
            throw ReparseError.ocrFailed
        }

        // 累加命中的纠正项使用次数（与 parseNextPhoto 保持一致）。
        for (field, raw) in parsed.rawTexts {
            let key = OCRCorrection.normalize(raw)
            if snapshot[field]?[key] != nil {
                var desc = FetchDescriptor<OCRCorrection>(
                    predicate: #Predicate { $0.fieldName == field && $0.rawText == key }
                )
                desc.fetchLimit = 1
                if let row = (try? context.fetch(desc))?.first {
                    row.useCount += 1
                    row.updatedAt = Date()
                }
            }
        }

        // scanDate 若解析未拿到，回退到 PHAsset.creationDate（仅当走了相册抓取路径）；再不行保留原值。
        if parsed.scanDate == nil {
            parsed.scanDate = resolvedAsset?.creationDate ?? record.scanDate
        }

        // 就地覆盖记录的数值字段 + OCR 原始文本溯源。
        record.scanDate = parsed.scanDate ?? record.scanDate
        record.scanTime = parsed.scanTime ?? record.scanTime
        record.weight = parsed.weight
        record.skeletalMuscle = parsed.skeletalMuscle
        record.bodyFatMass = parsed.bodyFatMass
        record.totalBodyWater = parsed.totalBodyWater
        record.leanBodyMass = parsed.leanBodyMass
        record.bmi = parsed.bmi
        record.bodyFatPercent = parsed.bodyFatPercent
        record.whr = parsed.whr
        record.bmr = parsed.bmr
        record.inbodyScore = parsed.inbodyScore
        record.visceralFatLevel = parsed.visceralFatLevel
        record.dailyCalorie = parsed.dailyCalorie
        record.segMuscleLeftArm = parsed.segMuscleLeftArm
        record.segMuscleRightArm = parsed.segMuscleRightArm
        record.segMuscleTrunk = parsed.segMuscleTrunk
        record.segMuscleLeftLeg = parsed.segMuscleLeftLeg
        record.segMuscleRightLeg = parsed.segMuscleRightLeg
        record.segFatLeftArm = parsed.segFatLeftArm
        record.segFatRightArm = parsed.segFatRightArm
        record.segFatTrunk = parsed.segFatTrunk
        record.segFatLeftLeg = parsed.segFatLeftLeg
        record.segFatRightLeg = parsed.segFatRightLeg
        record.ocrRawTexts = parsed.rawTexts

        try context.save()
        return parsed
    }

    // MARK: - Batch re-parse duplicates

    /// 对本次批量中所有「因去重而跳过」的记录重新跑 OCR，并就地覆盖数值字段。
    ///
    /// - 来源：`duplicateAssetIds`（在 `parseNextPhoto` 的去重分支累积）。
    /// - 进度：通过 `reparseIndex` / `reparseTotal` 暴露给 UI，文案见 `parseStageMessage`。
    /// - 行为：单条失败不中断，记入 `errors` 继续下一条（best-effort）。
    /// - 超时保护：每条 OCR 在 `ocrTimeoutSeconds` 内未返回则视为该条失败，
    ///   并写入 `ocrTimeoutError`（可复制诊断信息，PhotoScanView 错误浮层展示）。
    ///   防止 OCR 死锁导致「重新识别中 N/M…」无限卡住（真机曾卡 10 分钟）。
    /// - 取消：`Task.isCancelled` 时每条之间检查并提前退出。
    /// - 完成后保留 `duplicateAssetIds` 不变，便于 UI 显示「X / Y 已更新」汇总。
    ///
    /// - Parameters:
    ///   - ocrTimeoutSeconds: 单条 OCR 超时秒数，默认 10（与正常导入路径一致）。
    ///   - performOCR: 可注入的 OCR 执行闭包（主要用于测试），nil 走真实 OCR。
    @MainActor
    func reparseDuplicateRecords(
        ocrTimeoutSeconds: TimeInterval = 10,
        performOCR: (@Sendable (UIImage) async -> OCRService.ParsedReport?)? = nil
    ) async -> (succeeded: Int, failed: Int, errors: [(assetId: String, error: Error)]) {
        LoggerService.shared.log("[ScanViewModel.reparseDuplicateRecords] 被调用, duplicateAssetIds.count = \(duplicateAssetIds.count)")

        // 批量「重新识别」会逐张重新跑 OCR，可能持续数分钟。
        // 保持屏幕常亮 + 后台宽限 + 断点，避免 app 被杀后全部重来。
        let previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        BackgroundActivityManager.beginBackgroundTask(name: "ReparseLoop")
        defer {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
            BackgroundActivityManager.endBackgroundTask()
        }

        guard let context = modelContext else {
            LoggerService.shared.log("[ScanViewModel.reparseDuplicateRecords] modelContext 为 nil")
            return (0, 0, [])
        }

        let ids = duplicateAssetIds
        reparseTotal = ids.count
        reparseIndex = 0

        // 写入初始断点：如果 app 在循环中途被杀死，BGTaskScheduler 可从断点继续。
        if !ids.isEmpty {
            var checkpoint = ReparseCheckpoint(
                remainingAssetIds: ids,
                totalCount: ids.count,
                completedCount: 0,
                failedCount: 0
            )
            BackgroundActivityManager.saveReparseCheckpoint(checkpoint)
        }

        LoggerService.shared.log("[ScanViewModel.reparseDuplicateRecords] ids = \(ids)")

        var succeeded = 0
        var failed = 0
        var errors: [(assetId: String, error: Error)] = []

        for assetId in ids {
            // 取消检查：用户点「取消」时每条之间退出（OCR 内部由 withCancellableDetached 的
            // cancellation handler 立即 resume，不会卡在单条 OCR 上）。
            if Task.isCancelled {
                LoggerService.shared.log("[ScanViewModel.reparseDuplicateRecords] 已取消，退出循环")
                break
            }

            reparseIndex += 1
            parseStageMessage = "正在重新识别 \(reparseIndex)/\(reparseTotal)…"

            // 找回对应的 InBodyRecord。罕见竞态：记录可能已被删除。
            var descriptor = FetchDescriptor<InBodyRecord>(
                predicate: #Predicate { $0.photoAssetIdentifier == assetId }
            )
            descriptor.fetchLimit = 1
            let record: InBodyRecord?
            do {
                record = try context.fetch(descriptor).first
            } catch {
                failed += 1
                errors.append((assetId, error))
                continue
            }

            guard let target = record else {
                failed += 1
                errors.append((assetId, ReparseError.photoNotInAlbum))
                continue
            }

            // 单条 reparse 套超时保护：OCR 死锁时（如真机曾卡 10 分钟）按失败处理
            // 并继续下一条，而不是让整个批量无限卡住。超时诊断写入 `ocrTimeoutError`，
            // PhotoScanView 的 `ocrTimeoutErrorOverlay` 会展示可复制的报错框。
            let capturedAssetId = assetId
            let ocrService = self.ocrService
            let ocrResult: (value: Result<OCRService.ParsedReport, Error>, timedOut: Bool) =
                await withCancellableDetached(
                    {
                        do {
                            let parsed = try await Self.reparseExistingReport(
                                target, context: context, ocrService: ocrService,
                                performOCR: performOCR
                            )
                            return .success(parsed)
                        } catch {
                            return .failure(error)
                        }
                    },
                    onCancelled: { .failure(CancellationError()) },
                    timeoutSeconds: ocrTimeoutSeconds,
                    onTimeout: { .failure(ReparseError.ocrFailed) },
                    diagnosticContext: {
                        "Asset ID: \(capturedAssetId)\n阶段: 重新识别（批量）\n超时阈值: \(ocrTimeoutSeconds) 秒"
                    }
                )

            switch ocrResult.value {
            case .success:
                succeeded += 1
            case .failure(let error):
                failed += 1
                errors.append((assetId, error))
            }

            // 每处理完一条，更新断点（增量保存，被杀时丢失最少进度）。
            if var checkpoint = BackgroundActivityManager.loadReparseCheckpoint() {
                checkpoint.remainingAssetIds.removeAll { $0 == assetId }
                checkpoint.completedCount = succeeded
                checkpoint.failedCount = failed
                BackgroundActivityManager.saveReparseCheckpoint(checkpoint)
            }
        }

        parseStageMessage = ""
        // 全部完成或循环退出 → 清除断点。
        BackgroundActivityManager.clearReparseCheckpoint()
        return (succeeded, failed, errors)
    }

    // MARK: - 移动照片到「身记」相册

    /// 将本次扫描检测到的报告照片移动到「身记」相册。
    /// 如果相册不存在则自动创建。
    /// - Returns: 成功移动的照片数量（0 表示没有可移动的照片）。
    @discardableResult
    func moveDetectedPhotosToShenjiAlbum() async -> Int {
        // 移动照片到「身记」相册需要 Photos 写入权限和 iCloud 同步，
        // 大批量时也可能持续较久。保持屏幕常亮 + 后台宽限，避免中途锁屏导致失败。
        let previousIdleTimerDisabled = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        BackgroundActivityManager.beginBackgroundTask(name: "MoveToShenjiAlbum")
        defer {
            UIApplication.shared.isIdleTimerDisabled = previousIdleTimerDisabled
            BackgroundActivityManager.endBackgroundTask()
        }

        guard !scannedPhotos.isEmpty else {
            LoggerService.shared.log("[身记相册] 没有可移动的照片")
            return 0
        }

        let assets = scannedPhotos.map { $0.asset }
        guard !assets.isEmpty else {
            LoggerService.shared.log("[身记相册] 没有可移动的 PHAsset")
            return 0
        }

        LoggerService.shared.log("[身记相册] 准备移动 \(assets.count) 张照片: \(assets.prefix(5).map { $0.localIdentifier })")

        let albumName = "身记"

        // 1) 确保「身记」相册存在，拿到 PHAssetCollection
        guard let collection = await ensureShenjiAlbum(named: albumName) else {
            LoggerService.shared.log("[身记相册] 无法获取相册")
            return 0
        }

        let photoFetch = PHAsset.fetchAssets(in: collection, options: nil)
        LoggerService.shared.log("[身记相册] 找到相册: \(collection.localizedTitle ?? "unknown"), 原有照片数: \(photoFetch.count)")

        // 2) 将检测到的照片加入相册（必须传 PHAsset，不能传 localIdentifier 字符串）
        do {
            try await PHPhotoLibrary.shared().performChanges {
                let request = PHAssetCollectionChangeRequest(for: collection)
                request?.addAssets(assets as NSFastEnumeration)
            }
            LoggerService.shared.log("[身记相册] 成功移动 \(assets.count) 张照片")
            
            // 验证：等待相册更新后检查照片数
            try? await Task.sleep(nanoseconds: 500_000_000) // 500ms
            let freshFetch = PHAssetCollection.fetchAssetCollections(
                with: .album,
                subtype: .any,
                options: nil
            )
            for i in 0..<freshFetch.count {
                let c = freshFetch.object(at: i) as PHAssetCollection
                if c.localizedTitle == albumName {
                    let newPhotoFetch = PHAsset.fetchAssets(in: c, options: nil)
                    LoggerService.shared.log("[身记相册] 验证: 相册现在有 \(newPhotoFetch.count) 张照片")
                    break
                }
            }
            
            return assets.count
        } catch {
            LoggerService.shared.log("[身记相册] 移动照片失败: \(error.localizedDescription)")
            return 0
        }
    }

    /// 确保名为 `albumName` 的相册存在，返回 `PHAssetCollection`。
    /// 如果不存在则在用户相册中创建。
    private func ensureShenjiAlbum(named albumName: String) async -> PHAssetCollection? {
        // 在用户相册中查找
        let userFetch = PHAssetCollection.fetchAssetCollections(
            with: .album,
            subtype: .any,
            options: nil
        )
        for i in 0..<userFetch.count {
            let collection = userFetch.object(at: i) as PHAssetCollection
            if collection.localizedTitle == albumName {
                LoggerService.shared.log("[身记相册] 找到已有相册: \(albumName)")
                return collection
            }
        }

        // 在智能相册中查找（以防万一）
        let smartFetch = PHAssetCollection.fetchAssetCollections(
            with: .smartAlbum,
            subtype: .any,
            options: nil
        )
        for i in 0..<smartFetch.count {
            let collection = smartFetch.object(at: i) as PHAssetCollection
            if collection.localizedTitle == albumName {
                LoggerService.shared.log("[身记相册] 在智能相册中找到: \(albumName)")
                return collection
            }
        }

        // 创建新相册
        LoggerService.shared.log("[身记相册] 创建新相册: \(albumName)")
        do {
            try await PHPhotoLibrary.shared().performChanges {
                _ = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(
                    withTitle: albumName
                )
            }

            // 创建后等待一下再查找（确保相册已持久化）
            try? await Task.sleep(nanoseconds: 500_000_000) // 500ms

            // 重新查找（确保拿到刚创建的）
            let freshFetch = PHAssetCollection.fetchAssetCollections(
                with: .album,
                subtype: .any,
                options: nil
            )
            for i in 0..<freshFetch.count {
                let collection = freshFetch.object(at: i) as PHAssetCollection
                if collection.localizedTitle == albumName {
                    LoggerService.shared.log("[身记相册] 成功创建并找到: \(albumName)")
                    return collection
                }
            }
        } catch {
            LoggerService.shared.log("[身记相册] 创建相册失败: \(error)")
        }

        return nil
    }

    // MARK: - Cancellable Detached Task Helper

    /// 运行一个 detached task，但允许父 Task 取消时立即返回默认值，
    /// 不再等待同步阻塞的底层调用（如 Vision handler.perform）。
    ///
    /// 原理：用 continuation 桥接 detached task 与主 actor。取消时立即
    /// resume continuation 返回 T()，detached task 仍在后台跑完但结果被丢弃。
    ///
    /// 超时机制使用 GCD `DispatchSourceTimer`（而非 Swift concurrency 的
    /// `Task.sleep`），因为 `handler.perform()` 可能阻塞 Swift 协作线程池，
    /// 导致 `Task.detached` + `Task.sleep` 永远无法被调度执行。
    /// GCD 定时器运行在独立的 GCD 线程上，不受协作线程池状态影响。
    /// 超时后通过 `DispatchQueue.main.async`（GCD）而非 `MainActor.run`
    /// （Swift concurrency）设置错误状态，避免依赖可能被阻塞的 Swift 运行时。
    ///
    /// - Parameters:
    ///   - task: 要在后台执行的任务
    ///   - onCancelled: 取消时返回的默认值
    ///   - timeoutSeconds: 超时时间（秒），默认 10。超时后返回 onTimeout 并打印诊断日志。
    ///   - onTimeout: 超时返回的默认值
    ///   - diagnosticContext: 超时时写入 `ocrTimeoutError` 的上下文信息（assetId、
    ///     图片尺寸、阶段等），帮助用户排查。传 nil 则使用默认诊断文案。
    /// - Returns: 元组 `(value: T, timedOut: Bool)`，timedOut 为 true 表示超时触发。
    private func withCancellableDetached<T: Sendable>(
        _ task: @escaping @Sendable () async -> T,
        onCancelled: @escaping () -> T,
        timeoutSeconds: TimeInterval = 10,
        onTimeout: @escaping () -> T,
        diagnosticContext: @escaping @Sendable () -> String = { "" }
    ) async -> (value: T, timedOut: Bool) {
        let box = ContinuationBox<T>()
        // weak self 供超时 GCD 回调在后台线程安全地回到主线程设置错误状态。
        // ScanViewModel 是 @MainActor isolated，不能直接被 detached task 捕获。
        weak var weakSelf = self

        // 在 withTaskCancellationHandler 外部先启动 GCD 定时器，
        // 确保即使协作线程池被阻塞，定时器仍能在 GCD 线程上正常触发。
        let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        timer.schedule(deadline: .now() + timeoutSeconds)
        timer.setEventHandler { [weak box] in
            guard let box = box else { return }
            // 先标记超时，防止 detached task 完成后重复 resume
            let alreadyDone = box.markTimedOut()
            guard alreadyDone else { return }

            let ctx = diagnosticContext()
            let diagnostic = """
                [OCR 超时] \(timeoutSeconds) 秒内未返回，可能原因：
                1. Vision handler.perform 卡死（图片过大/格式异常/模型问题）
                2. 设备性能不足或系统资源紧张
                3. 并发死锁（如 actor 违规导致 dispatch_sync 到主队列）

                —— 诊断上下文 ——
                \(ctx.isEmpty ? "（无）" : ctx)

                建议：检查设备日志 [withCancellableDetached] 相关条目，
                或尝试缩小图片尺寸后重试。
                """

            // 用 print 而非 LoggerService.shared.log()，因为 LoggerService 是
            // @MainActor isolated，如果主线程被阻塞则无法调用。
            // print 直接输出到 stdout，不依赖任何 actor。
            print("[OCRTimeout] \(diagnostic)")

            // 用 DispatchQueue.main.async（GCD）而非 MainActor.run（Swift concurrency），
            // 因为 Swift concurrency 的 MainActor.run 依赖协作线程池调度，
            // 如果协作线程池被阻塞则永远无法执行。
            // GCD 的 DispatchQueue.main.async 直接向主队列派发 block，
            // 不经过 Swift concurrency 调度器。
            DispatchQueue.main.async {
                weakSelf?.ocrTimeoutError = diagnostic
            }

            box.resume(returning: onTimeout())
        }
        timer.resume()

        let result: T = await withTaskCancellationHandler {
            await withCheckedContinuation { cont in
                box.setCont(cont)

                // 启动后台任务
                Task.detached(priority: .userInitiated) {
                    let result = await task()
                    // 任务正常完成，取消 GCD 定时器
                    timer.cancel()
                    box.resume(returning: result)
                }
            }
        } onCancel: {
            // onCancel 在非主 actor 上下文运行，取消 GCD 定时器
            timer.cancel()
            // 用 print 而非 LoggerService（@MainActor isolated）
            print("[OCRTimeout] onCancel 触发，立即 resume continuation")
            box.resume(returning: onCancelled())
        }

        let timedOut = box.isTimedOut
        return (result, timedOut)
    }

    /// 测试专用接口：暴露带超时的 withCancellableDetached 供单元测试调用。
    /// 生产代码请使用 parseNextPhoto 等公开入口，不要直接调用此方法。
    public func withCancellableDetachedForTest<T: Sendable>(
        task: @escaping @Sendable () async -> T,
        onCancelled: @escaping () -> T,
        onTimeout: @escaping () -> T,
        timeoutSeconds: TimeInterval
    ) async -> (value: T, timedOut: Bool) {
        await withCancellableDetached(
            task,
            onCancelled: onCancelled,
            timeoutSeconds: timeoutSeconds,
            onTimeout: onTimeout
        )
    }

    /// 测试专用：模拟一次 OCR 超时，验证 `ocrTimeoutError` 被正确设置。
    /// 返回生成的诊断文本（即 `ocrTimeoutError` 的值）。
    @discardableResult
    public func simulateTimeoutForTest(timeoutSeconds: TimeInterval) async -> String {
        ocrTimeoutError = nil
        let _: (value: String, timedOut: Bool) = await withCancellableDetached(
            {
                // 永远挂起，模拟 Vision handler.perform 死锁
                await withCheckedContinuation { (_: CheckedContinuation<String, Never>) in }
            },
            onCancelled: { "cancelled" },
            timeoutSeconds: timeoutSeconds,
            onTimeout: { "timeout" },
            diagnosticContext: { "Asset ID: test-asset-123\n阶段: OCR 文字识别" }
        )
        return ocrTimeoutError ?? ""
    }

    /// 在后台线程异步获取 PHAsset 的 exifCaptureDate。
    ///
    /// 为什么必须挪到后台：PHAsset.exifCaptureDate 内部用 DispatchSemaphore.wait()
    /// 同步等 PHImageManager 回调；在 MainActor 上调用会死锁（回调等不到主线程），
    /// 2026-07-26 真机 0x8BADF00D 崩溃报告已证实（主线程栈顶是 semaphore_wait_trap）。
    ///
    /// - Parameter localIdentifier: PHAsset.localIdentifier
    /// - Returns: EXIF DateTimeOriginal；asset 不存在或无 EXIF 时返回 nil。
    public func fetchExifCaptureDateOffMain(localIdentifier: String) async -> Date? {
        await Task.detached(priority: .utility) {
            let assets = PHAsset.fetchAssets(
                withLocalIdentifiers: [localIdentifier],
                options: nil
            )
            guard let asset = assets.firstObject else { return nil }
            return asset.exifCaptureDate
        }.value
    }

    /// 测试专用接口：暴露 fetchExifCaptureDateOffMain 供单元测试调用。
    public func fetchExifCaptureDateOffMainForTest(localIdentifier: String) async -> Date? {
        await fetchExifCaptureDateOffMain(localIdentifier: localIdentifier)
    }

    /// 安全 resume continuation 一次（防止 OCR 完成和取消同时触发导致 double resume）。
    /// 线程安全：detached task 与 onCancel 可能从不同线程并发调用 resume。
    ///
    /// 关键修复：如果 `resume` 在 `cont` 被设置之前调用（竞态：onCancel 在
    /// withCheckedContinuation 的 closure 设置 cont 之前触发），需要缓存值，
    /// 等 `setCont` 被调用时立即 resume，否则 continuation 永远不会恢复导致死锁。
    private final class ContinuationBox<T> {
        private var cont: CheckedContinuation<T, Never>?
        private let lock = NSLock()
        private var resumed = false
        private var pendingValue: T?
        /// 超时标记，由 GCD 定时器设置。用于返回给调用方判断是否超时。
        private var timedOut = false

        /// GCD 定时器回调中调用，标记超时。返回 true 表示成功标记（之前未完成），
        /// false 表示已经被 resume（任务完成或取消），不应再触发超时逻辑。
        func markTimedOut() -> Bool {
            lock.lock()
            if resumed {
                lock.unlock()
                return false
            }
            timedOut = true
            lock.unlock()
            return true
        }

        /// 超时是否已触发（供调用方判断返回值来源）。
        var isTimedOut: Bool {
            lock.lock()
            let v = timedOut
            lock.unlock()
            return v
        }

        func setCont(_ cont: CheckedContinuation<T, Never>) {
            lock.lock()
            let valueToResume: T? = resumed ? pendingValue : nil
            if !resumed {
                self.cont = cont
            }
            lock.unlock()
            // 在锁外 resume，避免持锁时回调到主 actor
            if let value = valueToResume {
                cont.resume(returning: value)
            }
        }

        func resume(returning value: T) {
            lock.lock()
            guard !resumed else {
                lock.unlock()
                return
            }
            resumed = true
            let contToResume = cont
            if contToResume == nil {
                // cont 还没被设置，缓存值，等 setCont 时 resume
                pendingValue = value
            }
            lock.unlock()
            contToResume?.resume(returning: value)
        }
    }
}

