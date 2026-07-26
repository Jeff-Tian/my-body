import SwiftUI
import SwiftData
import Photos

struct PhotoScanView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.dismiss) private var dismiss
    @State private var viewModel = ScanViewModel()

    /// 预加载的 PHAsset 列表（手动选择照片导入时使用）。非空时跳过相册扫描。
    /// 用普通属性接收，在 onAppear 中设置到 viewModel 中。
    fileprivate let preloadedAssets: [PHAsset]

    /// 初始化器：传入预加载的 PHAsset 时，跳过相册扫描，进入确认网格。
    init(preloadedAssets: [PHAsset] = []) {
        self.preloadedAssets = preloadedAssets
        LoggerService.shared.log("[PhotoScanView.init] preloadedAssets = \(!preloadedAssets.isEmpty) \(preloadedAssets.map({ $0.localIdentifier }).joined(separator: ","))")
    }

    // MARK: - 批量「重新识别」交互状态
    /// 批量结束后，若 `duplicateAssetIds.count > 0`，弹出确认 alert。
    @State private var showReparseDuplicatesConfirm = false
    /// reparse 期间显示全屏 overlay；同时屏蔽返回按钮。
    @State private var isReparsing = false
    /// 批量「重新识别」的 Task 引用，供 reparse 期间「取消」按钮中断循环。
    @State private var reparseTask: Task<Void, Never>?
    /// 完成后展示的汇总文案（成功/失败条数）；非 nil 时显示顶部 banner。
    @State private var reparseSummary: ReparseSummary?

    fileprivate struct ReparseSummary {
        let succeeded: Int
        let failed: Int
        var hasFailures: Bool { failed > 0 }
    }

    // MARK: - 移动到「身记」相册状态

    /// 扫描完成后，弹出「是否将检测到的报告照片移动到「身记」相册」的确认对话框。
    @State private var showMoveToShenjiAlert = false
    /// 正在执行移动操作。
    @State private var isMovingToShenji = false

    /// 超时错误界面中「已复制」toast 的显示状态。
    @State private var showCopiedToast = false

    // MARK: - Body

    var body: some View {
        NavigationStack {
            Group {
                if viewModel.showConfirmation {
                    ScanConfirmView(viewModel: viewModel) {
                        viewModel.showConfirmation = false
                        viewModel.currentParseIndex = 0
                        viewModel.isParsing = true   // 立即显示 loading，避免等 Task 调度时闪白
                        viewModel.startParsing()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                } else if viewModel.batchFinished {
                    // 批量完成后，不显示 scanningView 的兜底加载态，
                    // 让 alert 独占屏幕，避免用户困惑。
                    Color.clear
                } else {
                    scanningView
                }
            }
            .overlay {
                if isReparsing {
                    reparsingOverlay
                }
            }
            .overlay {
                if viewModel.ocrTimeoutError != nil {
                    ocrTimeoutErrorOverlay
                }
            }
            .onAppear {
                LoggerService.shared.log("[PhotoScanView.onAppear] preloadedAssets count = \(preloadedAssets.count)")
                viewModel.setup(context: modelContext)
                if !preloadedAssets.isEmpty {
                    LoggerService.shared.log("[PhotoScanView.onAppear] 手动选择导入模式，assets = \(preloadedAssets.map({ $0.localIdentifier }).joined(separator: ","))")
                    Task { await viewModel.startManualImport(from: preloadedAssets) }
                } else {
                    LoggerService.shared.log("[PhotoScanView.onAppear] 批量扫描模式")
                    Task { await viewModel.startScan() }
                }
            }
            .onChange(of: viewModel.batchFinished) { _, finished in
                LoggerService.shared.log("[PhotoScanView.onChange batchFinished] finished = \(finished), duplicateAssetIds.count = \(viewModel.duplicateAssetIds.count)")
                guard finished else { return }
                // 优先处理「重新识别」弹窗（有重复照片时）
                if viewModel.duplicateAssetIds.isEmpty {
                    // 没有重复照片：直接弹出「移动到身记相册」确认
                    LoggerService.shared.log("[PhotoScanView.onChange batchFinished] 没有重复照片, 弹出身记相册确认")
                    showMoveToShenjiAlert = true
                } else {
                    LoggerService.shared.log("[PhotoScanView.onChange batchFinished] 有重复照片, 弹出重新识别确认")
                    showReparseDuplicatesConfirm = true
                }
            }
            .alert("移动到「身记」相册？", isPresented: $showMoveToShenjiAlert) {
                Button("取消", role: .cancel) {
                    dismiss()
                }
                Button("移动并退出") {
                    // 点击非 cancel 按钮后，SwiftUI 会自动把 isPresented 置回 false，
                    // 这里把移动 + 关闭流程交给 viewModel 持有的 Task，
                    // 即使视图重新求值（@State 已用 .id 固定）也不会丢失。
                    Task { @MainActor in
                        LoggerService.shared.log("[PhotoScanView] 移动并退出, scannedPhotos.count = \(viewModel.scannedPhotos.count)")
                        isMovingToShenji = true
                        let count = await viewModel.moveDetectedPhotosToShenjiAlbum()
                        LoggerService.shared.log("[PhotoScanView] 移动返回 count = \(count)")
                        isMovingToShenji = false
                        // 直接关闭整个导入 sheet（不再弹成功提示，避免与 dismiss 竞争）。
                        dismiss()
                    }
                }
            } message: {
                Text("本次扫描发现 \(viewModel.scannedPhotos.count) 张报告照片。是否将它们全部移动到「身记」相册中方便管理？如果该相册不存在，将自动创建。")
            }
            .alert("重新识别已有报告？", isPresented: $showReparseDuplicatesConfirm) {
                Button("跳过", role: .cancel) {
                    // 跳过重新识别后，仍然应该弹出身记相册移动确认
                    showReparseDuplicatesConfirm = false
                    showMoveToShenjiAlert = true
                }
                Button("重新识别") {
                    showReparseDuplicatesConfirm = false
                    reparseTask = Task { await runBatchReparse() }
                }
            } message: {
                Text("本次扫描发现 \(viewModel.duplicateAssetIds.count) 张报告之前已经导入过。是否用最新版本的识别引擎重新读取并覆盖这些报告的数值？\n\n（原始照片仍保留，只替换识别出的数值。）")
            }
            .overlay(alignment: .top) {
                if let summary = reparseSummary {
                    BatchReparseBanner(summary: summary)
                        .padding(.top, 8)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .navigationTitle("导入报告")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("取消") {
                        if isReparsing {
                            // 中断批量重新识别：取消外层 Task，reparseDuplicateRecords
                            // 循环内的 Task.isCancelled 检查会在下一条前退出；
                            // 当前这条若正在 OCR，withCancellableDetached 的
                            // cancellation handler 会立即 resume（最坏等本条超时）。
                            reparseTask?.cancel()
                            return
                        }
                        // 简化取消逻辑：直接 reset + dismiss，不尝试中断 OCR。
                        // OCR 在后台 detached task 里跑完，结果被丢弃。
                        // 这避免了 withTaskCancellationHandler 的竞态和状态残留问题。
                        viewModel.reset()
                        dismiss()
                    }
                    .disabled(isMovingToShenji)
                }
            }
        }
    }

    // MARK: - 批量「重新识别」overlay & action

    private var reparsingOverlay: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 12) {
                ProgressView()
                    .progressViewStyle(.circular)
                    .tint(.white)
                    .scaleEffect(1.2)
                Text(reparseProgressText)
                    .font(.subheadline)
                    .foregroundColor(.white)
                    .multilineTextAlignment(.center)
            }
            .padding(24)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        }
        .transition(.opacity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("正在重新识别已有报告")
    }

    // MARK: - OCR 超时错误界面

    /// 超时/死锁时显示的全屏错误 overlay：展示诊断信息 + 可复制 + 重试/跳过。
    private var ocrTimeoutErrorOverlay: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 40))
                    .foregroundColor(.appOrange)

                Text("识别超时")
                    .font(.headline)
                    .foregroundColor(.white)

                Text("这张照片识别超过 10 秒仍未完成，可能是图片过大、格式异常或系统资源紧张。")
                    .font(.caption)
                    .foregroundColor(.white.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)

                // 可滚动的诊断文本框
                ScrollView {
                    Text(viewModel.ocrTimeoutError ?? "")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundColor(.white.opacity(0.9))
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
                .frame(maxHeight: 200)
                .padding(12)
                .background(Color.black.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))

                if showCopiedToast {
                    Label("已复制到剪贴板", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundColor(.appGreen)
                        .transition(.opacity)
                }

                HStack(spacing: 12) {
                    Button {
                        copyDiagnosticText()
                    } label: {
                        Label("复制诊断信息", systemImage: "doc.on.doc")
                            .font(.subheadline)
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.white.opacity(0.2), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        if isReparsing {
                            // 批量重新识别场景：循环已自行继续/结束，仅关闭浮层。
                            viewModel.dismissOCRTimeoutError()
                        } else {
                            viewModel.skipAfterTimeout()
                        }
                    } label: {
                        Label(isReparsing ? "关闭" : "跳过此照片",
                              systemImage: isReparsing ? "xmark.circle" : "forward.fill")
                            .font(.subheadline)
                            .foregroundColor(.white)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 10)
                            .background(Color.appOrange.opacity(0.8), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 20))
            .padding(.horizontal, 24)
        }
        .transition(.opacity)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("OCR 识别超时")
    }

    private func copyDiagnosticText() {
        let text = viewModel.ocrTimeoutError ?? ""
        UIPasteboard.general.string = text
        LoggerService.shared.log("[PhotoScanView] 用户复制了超时诊断信息 (\(text.count) 字符)")
        withAnimation { showCopiedToast = true }
        Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await MainActor.run {
                withAnimation { showCopiedToast = false }
            }
        }
    }

    /// 文案优先使用 ViewModel 暴露的索引；为 0 时退化为「重新识别中…」。
    private var reparseProgressText: String {
        let total = viewModel.reparseTotal
        let idx = viewModel.reparseIndex
        if total > 0 && idx > 0 {
            return "重新识别中 \(min(idx, total))/\(total)…"
        }
        return "重新识别中…"
    }

    private func runBatchReparse() async {
        isReparsing = true
        defer {
            isReparsing = false
            reparseTask = nil
        }

        let result = await viewModel.reparseDuplicateRecords()

        // 取消后不弹汇总和后续确认，直接收尾（用户主动放弃）。
        if Task.isCancelled {
            return
        }

        let summary = ReparseSummary(succeeded: result.succeeded, failed: result.failed)
        withAnimation { reparseSummary = summary }

        try? await Task.sleep(nanoseconds: 2_500_000_000)
        withAnimation { reparseSummary = nil }

        // 重新识别完成后，也弹出「移动到身记相册」确认
        showMoveToShenjiAlert = true
    }

    private var scanningView: some View {
        VStack(spacing: 24) {
            Spacer()

            if viewModel.isScanning {
                VStack(spacing: 12) {
                    Text("正在扫描相册...")
                        .font(.headline)

                    if viewModel.totalCount > 0 {
                        Text("共 \(viewModel.totalCount) 张照片")
                            .font(.subheadline)
                            .foregroundColor(.secondary)

                        ProgressView(value: viewModel.scanProgress)
                            .progressViewStyle(.linear)
                            .padding(.horizontal, 40)

                        HStack(spacing: 4) {
                            Text("\(viewModel.processedCount) / \(viewModel.totalCount)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text("·")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Text("\(Int(viewModel.scanProgress * 100))%")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        if !viewModel.stageMessage.isEmpty {
                            Text(viewModel.stageMessage)
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.top, 4)
                                .padding(.horizontal, 40)
                        }
                    } else {
                        ProgressView()
                            .scaleEffect(1.2)
                        Text(viewModel.stageMessage.isEmpty ? "正在准备..." : viewModel.stageMessage)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            } else if viewModel.scannedPhotos.isEmpty {
                if viewModel.isManualImport {
                    // 手动选择导入：正在等待 startManualImport 加载照片
                    ProgressView()
                        .scaleEffect(1.2)
                    Text("正在加载照片…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Image(systemName: "photo.on.rectangle.angled")
                        .font(.system(size: 60))
                        .foregroundColor(.gray.opacity(0.4))
                    Text("未在相册中找到 InBody 报告")
                        .foregroundColor(.secondary)

                    Button {
                        Task { await viewModel.startScan() }
                    } label: {
                        Label("重新扫描", systemImage: "arrow.clockwise")
                            .font(.headline)
                            .foregroundColor(.white)
                            .padding(.horizontal, 24)
                            .padding(.vertical, 12)
                            .background(Color.appGreen)
                            .clipShape(Capsule())
                    }
                }
            }

            if viewModel.isParsing {
                parsingView
            } else if !viewModel.isScanning && !viewModel.scannedPhotos.isEmpty {
                // 兜底：不扫描、有照片、又没在 parse（状态过渡或错误）—— 至少显示一个加载态
                VStack(spacing: 12) {
                    ProgressView()
                        .scaleEffect(1.2)
                    Text("正在准备识别…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()
        }
    }

    private var parsingView: some View {
        let total = viewModel.selectedPhotos.count
        let current = min(viewModel.currentParseIndex + 1, max(total, 1))
        let progress = total > 0 ? Double(viewModel.currentParseIndex) / Double(total) : 0

        return VStack(spacing: 16) {
            // Thumbnail preview of the photo currently being OCR'd
            ZStack {
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.gray.opacity(0.1))
                    .frame(width: 180, height: 240)

                if let thumb = viewModel.currentThumbnail {
                    Image(uiImage: thumb)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: 180, height: 240)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .stroke(Color.appGreen.opacity(0.6), lineWidth: 2)
                        )
                }

                // Shimmer / activity indicator overlay
                RoundedRectangle(cornerRadius: 14)
                    .fill(Color.black.opacity(0.25))
                    .frame(width: 180, height: 240)

                VStack(spacing: 8) {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                        .scaleEffect(1.3)
                    Text("识别中")
                        .font(.caption)
                        .foregroundColor(.white)
                }
            }

            Text("正在识别第 \(current) / \(total) 张")
                .font(.headline)

            ProgressView(value: progress)
                .progressViewStyle(.linear)
                .tint(.appGreen)
                .padding(.horizontal, 40)

            Text("\(Int(progress * 100))%")
                .font(.caption)
                .foregroundColor(.secondary)

            if !viewModel.parseStageMessage.isEmpty {
                Label(viewModel.parseStageMessage, systemImage: "waveform")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            // 跳过按钮：当某张照片识别卡住时，用户可以跳过它继续识别后面的照片
            Button {
                viewModel.skipCurrentPhoto()
            } label: {
                Label("跳过当前照片", systemImage: "forward.fill")
                    .font(.subheadline)
                    .foregroundColor(.appOrange)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(Color.appOrange.opacity(0.12), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

// MARK: - 批量「重新识别」结果 banner

private struct BatchReparseBanner: View {
    let summary: PhotoScanView.ReparseSummary

    private var text: String {
        if summary.hasFailures {
            return "已更新 \(summary.succeeded) 条，\(summary.failed) 条失败"
        } else {
            return "已更新 \(summary.succeeded) 条"
        }
    }

    private var background: Color {
        summary.hasFailures ? .appOrange : .appGreen
    }

    private var icon: String {
        summary.hasFailures ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
            Text(text)
                .fontWeight(.medium)
        }
        .font(.subheadline)
        .foregroundColor(.white)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(background, in: Capsule())
        .shadow(color: .black.opacity(0.15), radius: 6, y: 2)
        .accessibilityLabel(text)
    }
}
