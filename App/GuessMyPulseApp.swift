import SwiftUI

@main
struct GuessMyPulseApp: App {
    @StateObject private var model = PulseViewModel()

    var body: some Scene {
        WindowGroup {
            PulseView(model: model).preferredColorScheme(.dark)
        }
    }
}

enum AppInfo {
    /// The name comes from APP_DISPLAY_NAME in project.yml, the only place to change it.
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? ""
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
}
