import AppKit
import SwiftUI
import TokenDietCompression
import TokenDietCore
import TokenDietInstaller
import TokenDietProxy
import TokenDietTelemetry
import TokenDietUI

@main
enum Main {
    @MainActor static func main() {
        let arguments = CommandLine.arguments
        if let flag = arguments.firstIndex(of: "--render-launch-kit"), arguments.indices.contains(flag + 1) {
            Headless.run(output: URL(fileURLWithPath: arguments[flag + 1], isDirectory: true))
        } else {
            TokenDietApp.main()
        }
    }
}

struct TokenDietApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var model: AppModel

    init() {
        do {
            let model = try makeModel()
            _model = State(initialValue: model)
            Task { await model.start() }
        } catch {
            let alert = NSAlert()
            alert.messageText = "Token Diet could not open its database"
            alert.informativeText = "\(TokenDietPaths.telemetry.path)\n\n\(error.localizedDescription)"
            alert.runModal()
            exit(1)
        }
    }

    var body: some Scene {
        Window("Token Diet", id: "dashboard") { DashboardView(model: model) }
        MenuBarExtra { MenuBarContent(model: model) } label: { MenuBarLabel(model: model) }
            .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    // The proxy has to outlive the window: CLIs are still routed through it.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@MainActor
func makeModel(port: UInt16 = TokenDiet.port, home: URL? = nil, defaults: UserDefaults = .standard) throws -> AppModel {
    let settings = SettingsBox(defaults: defaults)
    let telemetry = try TelemetryStore()
    let proxy = ProxyServer(
        port: port,
        compressor: CompressionEngine(),
        pricing: PricingEngine(),
        telemetry: telemetry,
        settings: { settings.value },
        upstreams: { (try? UpstreamConfig.load()) ?? UpstreamConfig() }
    )
    let installer = home.map { CLIInstaller(home: $0) } ?? CLIInstaller()
    return AppModel(telemetry: telemetry, installer: installer, proxy: proxy, defaults: defaults, settingsBox: settings)
}
