import SwiftUI

@main
struct EchoRecordApp: App {
    @Environment(\.scenePhase) private var phase
    @StateObject private var store = makeStore()

    @MainActor
    private static func makeStore() -> MobileStore {
        #if DEBUG && targetEnvironment(simulator)
            if let run = ProcessInfo.processInfo.environment["ECHO_UI_TEST"], let id = UUID(uuidString: run) {
                return MobileStore(file: URL.temporaryDirectory.appendingPathComponent(id.uuidString + ".json"))
            }
        #endif
        return MobileStore()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(store)
                .environment(\.locale, Locale(identifier: "zh_CN"))
                .task(id: phase) {
                    guard phase == .active else { return }
                    while !Task.isCancelled {
                        await store.refreshIfPaired()
                        do { try await Task.sleep(for: .seconds(60)) } catch { break }
                    }
                }
        }
    }
}
