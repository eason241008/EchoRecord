import SwiftUI

@main
struct MacSMSLedgerApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        MenuBarExtra {
            MenuBarView(model: model)
        } label: {
            Label("短信账本", systemImage: model.pendingCount > 0 ? "creditcard.fill" : "creditcard")
        }
        .menuBarExtraStyle(.window)
    }
}
