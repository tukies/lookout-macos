import AppKit
import LookoutCore
import ServiceManagement
import SwiftUI

@main
struct LookoutApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate

    var body: some Scene {
        MenuBarExtra {
            PanelView()
        } label: {
            MenuLabel()
        }
        .menuBarExtraStyle(.window)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    static var termSource: DispatchSourceSignal?

    func applicationDidFinishLaunching(_ n: Notification) {
        MainActor.assumeIsolated {
            if let dir = Snapshot.dir { Snapshot.run(into: dir); return }
            // One Lookout at a time: two would write the same history file, notify twice
            // and undo each other's fan settings. The one already running stays.
            if let id = Bundle.main.bundleIdentifier,
               NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: { $0.processIdentifier != getpid() }) {
                exit(0)
            }
            _ = Monitor.shared
            // pkill, logout or a shutdown script sends SIGTERM, which skips
            // applicationWillTerminate: fans must still go back to Auto.
            signal(SIGTERM, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
            source.setEventHandler { NSApp.terminate(nil) }
            source.resume()
            Self.termSource = source
            // Give the first sensor read a moment, then undo fans a crashed run left fixed.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                MainActor.assumeIsolated { FanControl.shared.restoreOnLaunch(Monitor.shared.fans) }
            }
        }
    }

    func applicationWillTerminate(_ n: Notification) {
        MainActor.assumeIsolated {
            FanControl.shared.restoreBeforeQuit()
            Monitor.shared.history?.flush()
        }
    }
}

/// The menu bar: a gauge and the whole Mac's CPU. A warning mark when something needs a look.
struct MenuLabel: View {
    @State private var monitor = Monitor.shared

    var body: some View {
        let attention = !monitor.orphans.isEmpty || !monitor.alerts.isEmpty
        HStack(spacing: 3) {
            Image(systemName: attention ? "exclamationmark.triangle.fill" : "gauge.with.dots.needle.33percent")
            Text("\(Int(monitor.cpu.rounded()))%").monospacedDigit()
        }
    }
}

enum LoginItem {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) {
        if on { try? SMAppService.mainApp.register() } else { try? SMAppService.mainApp.unregister() }
    }
}
