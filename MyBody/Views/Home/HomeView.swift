import SwiftUI
import SwiftData
import PhotosUI

struct HomeView: View {
    @Environment(\.modelContext) private var modelContext
    @State private var viewModel = HomeViewModel()
    @State private var showPhotoPicker = false
    @State private var pickedItems: [PhotosPickerItem] = []
    @State private var showImportSheet = false  // 控制 fullScreenCover 显示
    @State private var selectedPhotoItems: SelectedPhotoItems?  // 手动选择照片导入的 PHAsset

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottomTrailing) {
                ScrollView {
                    VStack(spacing: 16) {
                        // Score Ring
                        ScoreRingView(
                            score: viewModel.latestRecord?.inbodyScore,
                            size: 200
                        )
                        .padding(.top, 8)

                        if let record = viewModel.latestRecord {
                            Text("最近测量: \(record.formattedDate)")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }

                        // Body Composition
                        BodyCompositionCard(items: viewModel.bodyCompositionItems)

                        // Obesity Analysis
                        ObesityAnalysisCard(items: viewModel.obesityItems)

                        // Segmental Diagram
                        SegmentalDiagramView(record: viewModel.latestRecord)

                        // Risk Indicators
                        RiskIndicatorCard(items: viewModel.riskItems)

                        DisclaimerFooter()
                    }
                    .padding()
                }
                .background(Color.appBackground)

                // FAB
                Menu {
                    Button {
                        showImportSheet = true
                    } label: {
                        Label("扫描相册", systemImage: "photo.on.rectangle.angled")
                    }
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("手动选择照片", systemImage: "photo")
                    }
                } label: {
                    Label("导入报告", systemImage: "plus")
                        .font(.headline)
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 14)
                        .background(Color.appGreen)
                        .clipShape(Capsule())
                        .shadow(color: .appGreen.opacity(0.4), radius: 8, x: 0, y: 4)
                }
                .padding(20)
            }
            .navigationTitle("身记")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(Color.appGreen, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .onAppear {
                viewModel.setup(context: modelContext)
            }
            .photosPicker(
                isPresented: $showPhotoPicker,
                selection: $pickedItems,
                matching: .images,
                photoLibrary: .shared()
            )
            .onChange(of: pickedItems) { _, newItems in
                LoggerService.shared.log("[HomeView.onChange] pickedItems changed")
                guard !newItems.isEmpty else {
                    LoggerService.shared.log("[HomeView.onChange] pickedItems is empty, ignoring")
                    return
                }
                let ids = newItems.compactMap { $0.itemIdentifier }
                guard !ids.isEmpty else {
                    LoggerService.shared.log("[HomeView.onChange] pickedItems has no identifiers, ignoring")
                    return
                }
                let fetch = PHAsset.fetchAssets(withLocalIdentifiers: ids, options: nil)
                var fetchedAssetsById: [String: PHAsset] = [:]
                for index in 0..<fetch.count {
                    let asset = fetch.object(at: index)
                    fetchedAssetsById[asset.localIdentifier] = asset
                }
                let assets = ids.compactMap { fetchedAssetsById[$0] }
                guard !assets.isEmpty else {
                    LoggerService.shared.log("[HomeView.onChange] no PHAsset found for picked items")
                    return
                }
                LoggerService.shared.log("[HomeView.onChange] selectedPhotoItems set to \(assets.map({ $0.localIdentifier }).joined(separator: ",")), opening manual photo import")
                selectedPhotoItems = SelectedPhotoItems(assets: assets)
            }
            .fullScreenCover(item: $selectedPhotoItems) { item in
                // 注意：cover 内容必须是单一根视图。之前在 PhotoScanView 旁边放了一个
                // OnAppearBlock 兄弟视图，导致 HomeView 因 SwiftData 变更重渲染时，
                // ViewBuilder 的 TupleView 子节点被重新识别，从而把 PhotoScanView 连同
                // 它的 @State viewModel 一起重建（batchFinished 被重置为 false），
                // 表现为「重新识别」后弹窗被关闭、照片未移动。这里改为单一根视图，
                // 并把 fetchRecords 放到关闭时（onDisappear）执行。
                PhotoScanView(preloadedAssets: item.assets)
                    // 用稳定的 asset id 固定视图身份，避免 HomeView body 重新求值时
                    // SwiftUI 丢失 PhotoScanView 的 @State（包括 viewModel、弹窗布尔值），
                    // 否则「移动并退出」后弹窗不消失、scannedPhotos 被重置导致相册为空。
                    .id(item.id)
                    .onDisappear {
                        viewModel.fetchRecords()
                        selectedPhotoItems = nil
                        Task {
                            try? await Task.sleep(nanoseconds: 100_000_000) // 0.1 秒
                            pickedItems = []
                        }
                    }
            }
            .fullScreenCover(isPresented: $showImportSheet) {
                PhotoScanView()
                    .onDisappear {
                        viewModel.fetchRecords()
                    }
            }
        }
    }
}

// MARK: - Helpers

/// 包装手动选择导入的 PHAsset 列表为 Identifiable，用于驱动 `fullScreenCover(item:)`。
/// 保证打开 cover 时 assets 一定非 nil（避免落入全相册扫描分支）。
private struct SelectedPhotoItems: Identifiable {
    let assets: [PHAsset]
    var id: String { assets.map(\.localIdentifier).joined(separator: "|") }
}
