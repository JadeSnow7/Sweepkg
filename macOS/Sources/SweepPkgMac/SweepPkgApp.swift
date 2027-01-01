import AppKit
import SwiftUI

@main
struct SweepPkgApp: App {
    @NSApplicationDelegateAdaptor(DesktopDelegate.self) private var delegate

    var body: some Scene {
        Window("SweepPkg", id: "workspace") {
            DesktopRootView(model: delegate.model)
                .frame(minWidth: 1_030, minHeight: 640)
                .onAppear {
                    #if SWEEPPKG_WINDOW_TEST
                    if CommandLine.arguments.contains("--live") { delegate.model.start() }
                    else if delegate.model.data == nil && !delegate.model.locked { delegate.model.load() }
                    WindowTest.start(model: delegate.model)
                    #else
                    delegate.model.start()
                    #endif
                }
        }
        .defaultSize(width: 1_220, height: 750)
        .windowResizability(.contentMinSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("选择文件夹…") { delegate.model.pickFolder() }
                    .keyboardShortcut("o")
                    .disabled(delegate.model.locked || delegate.model.panel != nil)
            }
        }
    }
}

@MainActor
final class DesktopDelegate: NSObject, NSApplicationDelegate {
    let model = WorkspaceModel()

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model.review?.canDismiss == false {
            Task {
                await model.waitForRequest()
                sender.reply(toApplicationShouldTerminate: true)
            }
            return .terminateLater
        }
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        model.cancel()
        model.data?.source.example?.releaseGeneratedFiles()
    }
}

extension WorkspaceModel {
    func pickFolder() {
        guard !locked, panel == nil else { return }
        let picker = NSOpenPanel()
        picker.title = "选择开发目录"
        picker.prompt = "只读分析"
        picker.directoryURL = scope.workspace
        picker.message = "请选择 ~/workspace 下的项目目录。读取目录项、项目标记与卷统计，不查询运行进程。"
        picker.canChooseDirectories = true
        picker.canChooseFiles = false
        picker.canCreateDirectories = false
        picker.allowsMultipleSelection = false
        guard let window = NSApp.keyWindow else { return }
        picker.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = picker.url else { return }
            self?.choose(folder: url)
        }
    }
}
