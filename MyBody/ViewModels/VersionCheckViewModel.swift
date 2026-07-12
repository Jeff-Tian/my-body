import Foundation
import SwiftUI

enum VersionCheckState: Equatable {
    case idle
    case checking
    case upToDate(latestVersion: String)
    case updateAvailable(info: AppStoreVersionInfo)
    case failed(String)
}

@MainActor
final class VersionCheckViewModel: ObservableObject {
    @Published var state: VersionCheckState = .idle

    var service: VersionCheckServiceProtocol
    var currentVersion: String

    var updateURL: URL? {
        if case .updateAvailable(let info) = state {
            return info.storeURL
        }
        return nil
    }

    init(currentVersion: String, service: VersionCheckServiceProtocol) {
        self.currentVersion = currentVersion
        self.service = service
    }

    func checkForUpdates() async {
        state = .checking
        do {
            let info = try await service.fetchLatestVersion()
            if VersionCheckService.isVersion(info.latestVersion, newerThan: currentVersion) {
                state = .updateAvailable(info: info)
            } else {
                state = .upToDate(latestVersion: info.latestVersion)
            }
        } catch {
            state = .failed(error.localizedDescription)
        }
    }
}
