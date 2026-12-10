import SwiftUI
import os

/// Diagnostic messages contain timings only, never photo identifiers or metadata.
enum LaunchDiagnostics {
#if DEBUG
    private static let logger = Logger(subsystem: "com.hanminthant.photocleaner", category: "Startup")
    private static let started = ProcessInfo.processInfo.systemUptime
    static func mark(_ phase: String) {
        let elapsed = ProcessInfo.processInfo.systemUptime - started
        logger.notice("[PhotoCleaner Startup] +\(elapsed, format: .fixed(precision: 3))s \(phase, privacy: .public)")
    }
#else
    static func mark(_ phase: String) {}
#endif
}

#if DEBUG
/// One outstanding main-queue probe; a blocked UI cannot accumulate timer work.
/// This detects unresponsiveness, not its cause. Capture Thread 1 while paused.
private final class MainThreadProbe: @unchecked Sendable {
    static let shared = MainThreadProbe()
    private let queue = DispatchQueue(label: "PhotoCleaner.startup-probe", qos: .utility)
    private var timer: DispatchSourceTimer?
    private var waitingSince: TimeInterval?
    private var reported = false
    private var generation = 0

    func setActive(_ active: Bool) {
        queue.async { [self] in
            self.generation += 1
            self.timer?.cancel(); self.timer = nil
            self.waitingSince = nil; self.reported = false
            guard active else { return }
            let source = DispatchSource.makeTimerSource(queue: self.queue)
            source.schedule(deadline: .now(), repeating: 1, leeway: .milliseconds(200))
            source.setEventHandler { [weak self] in self?.tick() }
            self.timer = source
            source.resume()
        }
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        if let waitingSince {
            if now - waitingSince >= 2 && !reported {
                reported = true
                LaunchDiagnostics.mark("Main queue has not answered for 2s. Pause Xcode and capture Thread 1. Debugger pauses also trigger this message.")
            }
            return
        }
        waitingSince = now
        let token = generation
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.queue.async {
                guard token == self.generation else { return }
                if self.reported { LaunchDiagnostics.mark("Main queue responding again after \(ProcessInfo.processInfo.systemUptime - now)s") }
                self.waitingSince = nil; self.reported = false
            }
        }
    }
}
#endif

@main
struct PhotoCleanerApp: App {
    @AppStorage(AppLanguage.preferenceKey) private var appLanguage = AppLanguage.system.rawValue
    @Environment(\.scenePhase) private var scenePhase

    init() { LaunchDiagnostics.mark("App initialized") }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.locale, AppLanguage.resolve(appLanguage).locale)
        }
            .onChange(of: scenePhase, initial: true) { _, phase in
#if DEBUG
                MainThreadProbe.shared.setActive(phase == .active)
#endif
                LaunchDiagnostics.mark("Scene phase: \(String(describing: phase))")
            }
    }
}
