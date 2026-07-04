import SwiftUI
import SwiftData

// MARK: - Environment key for record selection

private struct SelectedRecordKey: EnvironmentKey {
    static var defaultValue: Binding<InBodyRecord?>? = nil
}

extension EnvironmentValues {
    private struct SelectedRecordKey: EnvironmentKey {
        static var defaultValue: Binding<InBodyRecord?>? = nil
    }

    var selectedRecord: Binding<InBodyRecord?>? {
        get { self[SelectedRecordKey.self] }
        set { self[SelectedRecordKey.self] = newValue }
    }
}

struct HistoryListView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.selectedRecord) private var selectedRecord
    let records: [InBodyRecord]
    /// 记录被删除后通知父视图刷新列表
    var onDelete: (() -> Void)? = nil

    @State private var pendingDelete: InBodyRecord?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("历史记录")
                .font(.headline)
                .padding(.horizontal)

            if records.isEmpty {
                Text("暂无记录")
                    .foregroundColor(.secondary)
                    .font(.subheadline)
                    .padding(.horizontal)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(records.enumerated()), id: \.element.id) { index, record in
                        NavigationLink(destination: buildDestination(record: record, index: index)) {
                            HistoryRow(record: record)
                                .contentShape(Rectangle())
                                .accessibilityIdentifier("history-row-\(index)")
                                .accessibilityAddTraits(.isButton)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                pendingDelete = record
                            } label: {
                                Label("删除", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 0)
            }
        }
        .alert(
            "确认删除",
            isPresented: Binding(
                get: { pendingDelete != nil },
                set: { if !$0 { pendingDelete = nil } }
            ),
            presenting: pendingDelete
        ) { record in
            Button("取消", role: .cancel) { pendingDelete = nil }
            Button("删除", role: .destructive) {
                modelContext.delete(record)
                try? modelContext.save()
                pendingDelete = nil
                onDelete?()
            }
        } message: { _ in
            Text("删除后无法恢复，确定要删除这条记录吗？")
        }
    }

    @ViewBuilder
    private func buildDestination(record: InBodyRecord, index: Int) -> some View {
        if let idx = records.firstIndex(where: { $0.id == record.id }) {
            DetailView(record: record, records: records, recordIndex: idx)
                .environment(\.navigateToRecord) { newRecord in
                    selectedRecord?.wrappedValue = newRecord
                }
        } else {
            DetailView(record: record, records: nil, recordIndex: 0)
        }
    }
}

struct HistoryRow: View {
    let record: InBodyRecord

    // Loads UIImage from Data off the main thread to avoid blocking UI.
    private class ImageLoader: ObservableObject {
        @Published var image: UIImage? = nil

        init(id: UUID, data: Data?) {
            Task.detached { [weak self] in
                // Prefer record.thumbnailData if present (fast)
                if let tdata = data, let timg = UIImage(data: tdata) {
                    await MainActor.run { self?.image = timg }
                    return
                }

                let fm = FileManager.default
                let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
                let dir = caches.appendingPathComponent("mybody_thumbnails", isDirectory: true)
                try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
                let fileURL = dir.appendingPathComponent("\(id.uuidString).png")

                if fm.fileExists(atPath: fileURL.path), let img = UIImage(contentsOfFile: fileURL.path) {
                    await MainActor.run { self?.image = img }
                    return
                }

                guard let data = data, let src = UIImage(data: data) else { return }
                let targetSize = CGSize(width: 200, height: 200)
                let renderer = UIGraphicsImageRenderer(size: targetSize)
                let thumb = renderer.image { _ in src.draw(in: CGRect(origin: .zero, size: targetSize)) }
                if let png = thumb.pngData() {
                    try? png.write(to: fileURL, options: .atomic)
                }
                await MainActor.run { self?.image = thumb }
            }
        }
    }

    @StateObject private var loader: ImageLoader

    init(record: InBodyRecord) {
        self.record = record
        _loader = StateObject(wrappedValue: ImageLoader(id: record.id, data: record.photoData))
    }

    var body: some View {
        HStack(spacing: 12) {
            // Thumbnail (decoded off-main-thread)
            if let uiImage = loader.image {
                Image(uiImage: uiImage)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 50, height: 50)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                RoundedRectangle(cornerRadius: 8)
                    .fill(Color.appGreen.opacity(0.1))
                    .frame(width: 50, height: 50)
                    .overlay {
                        Image(systemName: "doc.text")
                            .foregroundColor(.appGreen)
                    }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(record.formattedDate)
                    .font(.subheadline)
                    .fontWeight(.medium)
                if let weight = record.weight {
                    Text("体重 \(weight.formatted1) kg")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }

            Spacer()

            if let score = record.inbodyScore {
                VStack(spacing: 2) {
                    Text("\(score)")
                        .font(.title3)
                        .fontWeight(.bold)
                        .foregroundColor(scoreColor(score))
                    Text("分")
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }
            }

            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal)
        .padding(.vertical, 8)
    }

    private func scoreColor(_ score: Int) -> Color {
        if score >= 80 { return .appGreen }
        if score >= 60 { return .appOrange }
        return .appRed
    }
}
