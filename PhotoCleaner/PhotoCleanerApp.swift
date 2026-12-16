import SwiftUI
import os
import UserNotifications
import UIKit

/// Diagnostics contain timings and aggregate work counts, never photo identifiers or metadata.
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
@MainActor
struct PhotoCleanerApp: App {
    @AppStorage(AppLanguage.preferenceKey) private var appLanguage = AppLanguage.system.rawValue
    @UIApplicationDelegateAdaptor(RewindNotificationDelegate.self) private var notificationDelegate
    @StateObject private var reminders = RewindReminderModel.shared
    @Environment(\.scenePhase) private var scenePhase

    init() { LaunchDiagnostics.mark("App initialized") }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(\.locale, AppLanguage.resolve(appLanguage).locale)
                .environmentObject(reminders)
                .task {
                    if UIApplication.shared.applicationState == .active { reminders.recordOpen() }
                    else { reminders.refresh() }
                }
                .onChange(of: appLanguage) { _, _ in reminders.refresh() }
                .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
                    if UIApplication.shared.applicationState == .active { reminders.recordOpen() }
                }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
                    if UIApplication.shared.applicationState == .active { reminders.recordOpen() }
                }
        }
            .onChange(of: scenePhase, initial: true) { _, phase in
#if DEBUG
                MainThreadProbe.shared.setActive(phase == .active)
#endif
                if phase == .active { reminders.recordOpen() }
                LaunchDiagnostics.mark("Scene phase: \(String(describing: phase))")
            }
    }
}

/// Local notification routing is retained until the photo UI is ready, so cold
/// launches cannot lose a tap before ContentView mounts.
private final class RewindNotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UtilityBackgroundWork.register()
        UNUserNotificationCenter.current().delegate = self
        return true
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([]) // Never interrupt someone already using Keepora.
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completionHandler: @escaping () -> Void) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier,
           response.notification.request.identifier.hasPrefix(RewindReminderPolicy.prefix),
           let raw = response.notification.request.content.userInfo["rewindRoute"] as? String,
           let route = RewindReminderRoute(rawValue: raw) {
            Task { @MainActor in RewindReminderModel.shared.open(route) }
        }
        completionHandler()
    }
}

private actor RewindNotificationScheduler {
    private let center = UNUserNotificationCenter.current()
    private var occupied = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private func acquire() async {
        if occupied { await withCheckedContinuation { waiters.append($0) } }
        else { occupied = true }
    }
    private func release() {
        if waiters.isEmpty { occupied = false } else { waiters.removeFirst().resume() }
    }
    func cancelOwned() async {
        await acquire(); defer { release() }
        guard !Task.isCancelled else { return }
        let pending = await center.pendingNotificationRequests()
        let delivered = await center.deliveredNotifications()
        guard !Task.isCancelled else { return }
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(RewindReminderPolicy.prefix) })
        center.removeDeliveredNotifications(withIdentifiers: delivered.map { $0.request.identifier }.filter { $0.hasPrefix(RewindReminderPolicy.prefix) })
    }
    func recordVisit(_ id: String) async {
        await acquire(); defer { release() }
        center.removePendingNotificationRequests(withIdentifiers: [id])
        let delivered = await center.deliveredNotifications()
        center.removeDeliveredNotifications(withIdentifiers: delivered.map { $0.request.identifier }.filter { $0.hasPrefix(RewindReminderPolicy.prefix) })
    }
    func replace(_ plans: [RewindReminderPlan], dateTitle: String, dateBody: String, weekTitle: String, weekBody: String) async throws {
        await acquire(); defer { release() }
        try Task.checkCancellation()
        let pending = await center.pendingNotificationRequests()
        try Task.checkCancellation()
        center.removePendingNotificationRequests(withIdentifiers: pending.map(\.identifier).filter { $0.hasPrefix(RewindReminderPolicy.prefix) })
        for plan in plans {
            try Task.checkCancellation()
            let content = UNMutableNotificationContent()
            content.title = plan.route == .week ? weekTitle : dateTitle
            content.body = plan.route == .week ? weekBody : dateBody
            content.sound = nil; content.badge = nil
            content.interruptionLevel = .active // Ordinary silent alert; respects Focus and system delivery choices.
            content.userInfo = ["rewindRoute": plan.route.rawValue]
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .current
            var parts = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: plan.fireDate)
            parts.calendar = calendar
            let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
            try await center.add(UNNotificationRequest(identifier: plan.id, content: content, trigger: trigger))
        }
    }
}

struct RewindReminderOpen: Identifiable {
    let id = UUID()
    let route: RewindReminderRoute
}

@MainActor
final class RewindReminderModel: ObservableObject {
    static let shared = RewindReminderModel()
    private enum Key {
        static let enabled = "Keepora.reminders.enabled.v1"
        static let hour = "Keepora.reminders.hour.v1", minute = "Keepora.reminders.minute.v1"
        static let week = "Keepora.reminders.week.v1", weekday = "Keepora.reminders.weekday.v1"
        static let visit = "Keepora.reminders.lastVisit.v1"
    }
    @Published private(set) var enabled: Bool
    @Published private(set) var hour: Int
    @Published private(set) var minute: Int
    @Published private(set) var includeWeek: Bool
    @Published private(set) var weekday: Int
    @Published private(set) var authorization: UNAuthorizationStatus = .notDetermined
    @Published private(set) var busy = false
    @Published private(set) var nextReminder: Date?
    @Published var error: String?
    @Published private(set) var pendingOpen: RewindReminderOpen?
    private let scheduler = RewindNotificationScheduler()
    private var scheduling: Task<Void, Never>?
    private var signature: String?
    private var revision = 0
    private init() {
        let defaults = UserDefaults.standard
        enabled = defaults.bool(forKey: Key.enabled)
        hour = min(23, max(0, defaults.object(forKey: Key.hour) as? Int ?? 19))
        minute = min(59, max(0, defaults.object(forKey: Key.minute) as? Int ?? 0))
        includeWeek = defaults.object(forKey: Key.week) as? Bool ?? true
        let savedDay = defaults.object(forKey: Key.weekday) as? Int ?? 1
        weekday = (1...7).contains(savedDay) ? savedDay : 1
    }
    var permitted: Bool { authorization == .authorized || authorization == .provisional || authorization == .ephemeral }
    func open(_ route: RewindReminderRoute) { pendingOpen = RewindReminderOpen(route: route) }
    func consume(_ id: UUID) { if pendingOpen?.id == id { pendingOpen = nil } }
    func recordOpen() {
        let now = Date()
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Key.visit)
        var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .current
        let id = RewindReminderPolicy.prefix + RewindReminderPolicy.dayID(now, calendar: calendar)
        Task { await scheduler.recordVisit(id) }
        refresh()
    }
    func refresh() {
        revision += 1
        let token = revision
        scheduling?.cancel()
        scheduling = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            guard let self else { return }
            let settings = await UNUserNotificationCenter.current().notificationSettings()
            guard !Task.isCancelled, token == self.revision else { return }
            self.authorization = settings.authorizationStatus
            guard self.enabled, self.permitted else {
                self.signature = nil; self.nextReminder = nil
                await self.scheduler.cancelOwned(); return
            }
            let now = Date()
            var calendar = Calendar(identifier: .gregorian); calendar.timeZone = .current
            let last = UserDefaults.standard.object(forKey: Key.visit) as? Double
            let plans = RewindReminderPolicy.plans(now: now, lastOpened: last.map { Date(timeIntervalSince1970: $0) },
                hour: self.hour, minute: self.minute, includeWeek: self.includeWeek, weekday: self.weekday, calendar: calendar)
            self.nextReminder = plans.first?.fireDate
            let signature = "\(RewindReminderPolicy.dayID(now, calendar: calendar))-\(self.hour):\(self.minute)-\(self.includeWeek)-\(self.weekday)-\(L10n.locale.identifier)-\(TimeZone.current.identifier)-\(self.authorization.rawValue)"
            guard self.signature != signature else { return }
            do {
                try await self.scheduler.replace(plans, dateTitle: L10n.text("A little rewind?"),
                    dateBody: L10n.text("Take a moment to revisit this date in Keepora."),
                    weekTitle: L10n.text("Your weekly rewind"), weekBody: L10n.text("Look back over the past seven days in Keepora."))
                guard !Task.isCancelled, token == self.revision else { return }
                self.signature = signature; self.error = nil
            } catch is CancellationError { }
            catch { self.signature = nil; self.nextReminder = nil; self.error = L10n.text("Couldn’t save reminders. Try again.") }
        }
    }
    func setEnabled(_ value: Bool) async {
        guard !busy else { return }; busy = true; error = nil
        defer { busy = false }
        if value {
            let center = UNUserNotificationCenter.current()
            var status = await center.notificationSettings().authorizationStatus
            if status == .notDetermined {
                do { _ = try await center.requestAuthorization(options: [.alert]) }
                catch { self.error = L10n.text("Couldn’t enable notifications. Try again.") }
                status = await center.notificationSettings().authorizationStatus
            }
            authorization = status
            guard permitted else { enabled = false; UserDefaults.standard.set(false, forKey: Key.enabled); refresh(); return }
        }
        enabled = value
        UserDefaults.standard.set(value, forKey: Key.enabled)
        signature = nil; refresh()
    }
    func setTime(_ date: Date) {
        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
        hour = parts.hour ?? 19; minute = parts.minute ?? 0
        UserDefaults.standard.set(hour, forKey: Key.hour); UserDefaults.standard.set(minute, forKey: Key.minute)
        signature = nil; refresh()
    }
    func setWeek(_ value: Bool) {
        includeWeek = value; UserDefaults.standard.set(value, forKey: Key.week); signature = nil; refresh()
    }
    func setWeekday(_ value: Int) {
        weekday = (1...7).contains(value) ? value : 1
        UserDefaults.standard.set(weekday, forKey: Key.weekday); signature = nil; refresh()
    }
}

@MainActor
struct RewindReminderSettings: View {
    @Environment(\.locale) private var appLanguageLocale
    @EnvironmentObject private var reminders: RewindReminderModel
    private var time: Date { Calendar.current.date(bySettingHour: reminders.hour, minute: reminders.minute, second: 0, of: Date()) ?? Date() }
    private var weekdays: [Int] { (0..<7).map { (Calendar.current.firstWeekday - 1 + $0) % 7 + 1 } }
    private func dayName(_ day: Int) -> String {
        let formatter = DateFormatter(); formatter.locale = L10n.locale
        return formatter.weekdaySymbols[day - 1]
    }
    private func nextLabel(_ date: Date) -> String {
        let formatter = DateFormatter(); formatter.locale = L10n.locale
        formatter.dateStyle = .medium; formatter.timeStyle = .short
        return formatter.string(from: date)
    }
    var body: some View {
        let _ = appLanguageLocale
        Form {
            Section {
                Toggle(L10n.text("Daily Reminder"), isOn: Binding(get: { reminders.enabled }, set: { value in Task { await reminders.setEnabled(value) } }))
                    .disabled(reminders.busy)
                DatePicker(L10n.text("Time"), selection: Binding(get: { time }, set: { reminders.setTime($0) }), displayedComponents: .hourAndMinute)
                    .disabled(!reminders.enabled || reminders.busy)
            } footer: { Text(L10n.text("One gentle reminder if you haven’t opened Keepora that day. Opening the app cancels today’s reminder.")) }
            Section {
                Toggle(L10n.text("Include Week Rewind"), isOn: Binding(get: { reminders.includeWeek }, set: { reminders.setWeek($0) }))
                if reminders.includeWeek {
                    Picker(L10n.text("Day"), selection: Binding(get: { reminders.weekday }, set: { reminders.setWeekday($0) })) {
                        ForEach(weekdays, id: \.self) { day in Text(dayName(day)).tag(day) }
                    }
                }
            } footer: { Text(L10n.text("Week Rewind replaces the daily reminder on your chosen day. No extra notifications.")) }
            .disabled(!reminders.enabled || reminders.busy)
            if reminders.authorization == .denied || (reminders.enabled && !reminders.permitted) {
                Section {
                    Text(L10n.text("Notifications are off in iOS Settings.")).foregroundStyle(.secondary)
                    Button(L10n.text("Open Settings")) {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }
            if reminders.enabled && reminders.permitted, let next = reminders.nextReminder {
                Section(L10n.text("Next Reminder")) { Text(nextLabel(next)).foregroundStyle(.secondary) }
            }
            Section {
                Label(L10n.text("Silent reminders. No sounds or badges."), systemImage: "bell.badge.slash")
                    .font(.footnote).foregroundStyle(.secondary)
                Text(L10n.text("Reminders are refreshed when you open Keepora. Focus and notification settings may delay delivery."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
            if let error = reminders.error {
                Section {
                    Text(error).foregroundStyle(.secondary)
                    Button(L10n.text("Try Again")) { reminders.refresh() }
                }
            }
        }
        .navigationTitle(L10n.text("Reminders")).navigationBarTitleDisplayMode(.inline)
        .tint(.mint).scrollContentBackground(.hidden)
        .background(Color(red: 0.035, green: 0.055, blue: 0.09).ignoresSafeArea())
        .onAppear { reminders.refresh() }
    }
}
