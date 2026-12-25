import SwiftUI
import AppKit

@MainActor
final class FlowdownAppDelegate: NSObject, NSApplicationDelegate {
    var onTerminate: (() async -> Void)?
    var onSystemWake: (@MainActor () -> Void)?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleWakeNotification(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    func applicationWillTerminate(_ notification: Notification) {
        NSWorkspace.shared.notificationCenter.removeObserver(
            self,
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
    }

    @objc private func handleWakeNotification(_ notification: Notification) {
        onSystemWake?()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let onTerminate else { return .terminateNow }
        Task {
            await onTerminate()
            await MainActor.run {
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }
}

@main
struct FlowdownApp: App {
    @NSApplicationDelegateAdaptor(FlowdownAppDelegate.self) private var appDelegate
    @State private var appState = AppState()

    var body: some Scene {
        WindowGroup("Flowdown") {
            ContentView()
                .environment(appState)
                .preferredColorScheme(appState.appearance.colorScheme)
                .frame(minWidth: 880, minHeight: 600)
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    appState.handleActivation()
                }
                .onAppear {
                    appDelegate.onTerminate = { [appState] in
                        await appState.shutdown()
                    }
                    appDelegate.onSystemWake = { [appState] in
                        appState.handleSystemWake()
                    }
                    appState.start()
                }
        }
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新建下载…") {
                    appState.showNewDownloadSheet = true
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandGroup(after: .textEditing) {
                Button("搜索下载") {
                    appState.isSearchPresented = true
                }
                .keyboardShortcut("f", modifiers: .command)
            }
            CommandMenu("任务") {
                Button(appState.activeDownloadCount > 0 ? "全部暂停" : "全部继续") {
                    appState.toggleAll()
                }
                .keyboardShortcut("p", modifiers: [.command, .shift])

                Divider()

                Button(appState.showInspector ? "隐藏详情面板" : "显示详情面板") {
                    appState.showInspector.toggle()
                }
                .keyboardShortcut("i", modifiers: .command)
            }
        }

        Settings {
            SettingsView()
                .environment(appState)
                .preferredColorScheme(appState.appearance.colorScheme)
        }

        MenuBarExtra {
            VStack(alignment: .leading, spacing: 6) {
                Text("Flowdown")
                    .font(.headline)
                Text("\(appState.activeDownloadCount) 项下载中 · \(ByteFormatting.formatSpeed(appState.totalSpeedBytesPerSec))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Divider()
                Button("新建下载…") {
                    NSApp.activate(ignoringOtherApps: true)
                    appState.showNewDownloadSheet = true
                }
                Button(appState.activeDownloadCount > 0 ? "全部暂停" : "全部继续") {
                    appState.toggleAll()
                }
                Divider()
                Button("打开主窗口") {
                    NSApp.activate(ignoringOtherApps: true)
                }
                Button("退出 Flowdown") {
                    NSApp.terminate(nil)
                }
            }
            .padding(8)
        } label: {
            HStack(spacing: 4) {
                Image(systemName: appState.activeDownloadCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle")
                if appState.activeDownloadCount > 0 {
                    Text(ByteFormatting.formatSpeed(appState.totalSpeedBytesPerSec))
                        .monospacedDigit()
                }
            }
        }
    }
}
