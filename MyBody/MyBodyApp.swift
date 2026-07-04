import SwiftUI
import SwiftData
import BackgroundTasks

@main
struct MyBodyApp: App {
    @Environment(\.scenePhase) private var scenePhase

    let sharedContainer: ModelContainer = {
        do {
            let container = try ModelContainer(for: InBodyRecord.self, OCRCorrection.self)
            ScreenshotSampleData.seedIfNeeded(container: container)
            return container
        } catch {
            fatalError("Failed to create ModelContainer: \(error)")
        }
    }()

    var body: some Scene {
        WindowGroup {
            ContentView()
        }
        .modelContainer(sharedContainer)
        .onChange(of: scenePhase) { phase in
            switch phase {
            case .background:
                // App 进入后台时，检查是否有残留的重新识别任务并调度后台处理。
                BackgroundActivityManager.scheduleReparseTask()
            case .active:
                // 回到前台，取消系统后台任务（不需要了）。
                BackgroundActivityManager.cancelReparseTask()
            default:
                break
            }
        }
    }

    init() {
        // 注册 BGTaskScheduler 处理器（仅需一次，在 app 启动时）。
        BackgroundActivityManager.registerReparseTask()
    }
}
