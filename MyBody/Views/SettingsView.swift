import SwiftUI

struct SettingsView: View {
    @AppStorage("iCloudPhotoDownload") private var iCloudPhotoDownload = false
    @AppStorage("scanRange") private var scanRange: String = ScanRange.last90Days.rawValue
    @AppStorage("syncWeightToHealth") private var syncWeightToHealth = false
    @State private var showingPrivacy = false
    @State private var showingWebsite = false
    @State private var showingLogs = false
    @State private var healthAuthError: String?

    private var appVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-"
    }

    private var buildNumber: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "-"
    }

    private var gitCommitHash: String {
        Bundle.main.infoDictionary?["GitCommitHash"] as? String ?? "-"
    }

    @StateObject private var versionVM: VersionCheckViewModel

    init() {
        _versionVM = StateObject(wrappedValue: VersionCheckViewModel(currentVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "-", service: VersionCheckService()))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("扫描范围", selection: $scanRange) {
                        ForEach(ScanRange.allCases) { range in
                            Text(range.label).tag(range.rawValue)
                        }
                    }
                    Toggle("扫描时下载 iCloud 照片", isOn: $iCloudPhotoDownload)
                } header: {
                    Text("相册扫描")
                } footer: {
                    Text("扫描范围越小，速度越快。默认仅扫描本地已缓存的照片；开启此项会在扫描阶段对仅存于 iCloud 的照片也触发下载，可能较慢且消耗流量。导入识别（确认导入后的解析阶段）始终会自动下载所需照片，确保记录里有图。")
                }

                Section {
                    Toggle("同步体重到「健康」", isOn: $syncWeightToHealth)
                        .onChange(of: syncWeightToHealth) { _, enabled in
                            guard enabled else { return }
                            Task {
                                do {
                                    try await HealthKitService.shared.requestAuthorization()
                                } catch {
                                    syncWeightToHealth = false
                                    healthAuthError = error.localizedDescription
                                }
                            }
                        }
                } header: {
                    Text("健康")
                } footer: {
                    Text("开启后，每次识别或编辑保存时，会把体重数据写入系统「健康」App。其他指标暂不同步。")
                }

                Section {
                    HStack {
                        Text("版本")
                        Spacer()
                        Text("\(appVersion) (\(buildNumber))")
                            .foregroundStyle(.secondary)
                    }
                    // App Store version check row
                    HStack {
                        Text("检查更新")
                        Spacer()
                        switch versionVM.state {
                        case .idle:
                            Text("未知")
                                .foregroundStyle(.secondary)
                        case .checking:
                            ProgressView()
                        case .upToDate(let latestVersion):
                            Text("最新：\(latestVersion)")
                                .foregroundStyle(.secondary)
                        case .updateAvailable(let info):
                            Button("更新 (\(info.latestVersion))") {
                                Task {
                                    if let url = versionVM.updateURL {
                                        await MainActor.run {
                                            UIApplication.shared.open(url)
                                        }
                                    }
                                }
                            }
                            .buttonStyle(.borderedProminent)
                        case .failed(let message):
                            Text(message)
                                .foregroundStyle(.secondary)
                        }
                    }
                    HStack {
                        Text("提交")
                        Spacer()
                        Text(gitCommitHash)
                            .font(.system(.footnote, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                    }
                    .accessibilityIdentifier("aboutCommitHashRow")
                    Button {
                        showingPrivacy = true
                    } label: {
                        HStack {
                            Text("隐私政策")
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityIdentifier("openPrivacyButton")
                    .foregroundStyle(.primary)

                    Button {
                        showingWebsite = true
                    } label: {
                        HStack {
                            Text("访问官网")
                            Spacer()
                            Text("mybody.hardway.app")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityIdentifier("openWebsiteButton")
                    .foregroundStyle(.primary)

                    Button {
                        showingLogs = true
                    } label: {
                        HStack {
                            Text("运行日志")
                            Spacer()
                            Text("\(LoggerService.shared.count) 条")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            Image(systemName: "chevron.right")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityIdentifier("openLogsButton")
                    .foregroundStyle(.primary)
                } header: {
                    Text("关于")
                } footer: {
                    Text("身记不会上传任何健康数据，所有信息仅保存在你的设备上。")
                }
                .task {
                    await versionVM.checkForUpdates()
                }
            }
            .navigationTitle("设置")
            .toolbarColorScheme(.dark, for: .navigationBar)
            .toolbarBackground(Color.appGreen, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .sheet(isPresented: $showingPrivacy) {
                PrivacyView()
                    .ignoresSafeArea()
                    .accessibilityIdentifier("privacySheetRoot")
            }
            .sheet(isPresented: $showingWebsite) {
                PrivacyView(url: URL(string: PrivacyView.websiteURLString)!)
                    .ignoresSafeArea()
                    .accessibilityIdentifier("websiteSheetRoot")
            }
            .sheet(isPresented: $showingLogs) {
                LogView()
                    .ignoresSafeArea()
                    .accessibilityIdentifier("logsSheetRoot")
            }
            .alert("无法启用同步", isPresented: .init(
                get: { healthAuthError != nil },
                set: { if !$0 { healthAuthError = nil } }
            )) {
                Button("好的", role: .cancel) { healthAuthError = nil }
            } message: {
                Text(healthAuthError ?? "")
            }
        }
    }
}
