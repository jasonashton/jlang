import Foundation
import Observation

@Observable @MainActor
public final class LearningRecorder {
    public private(set) var enabled: Bool
    public private(set) var dropped = 0
    public private(set) var clearing = false
    public private(set) var salt: UUID
    public var cutoff = StudyDayEnd.midnight
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let journal: LearningJournal
    @ObservationIgnored private let build: String
    @ObservationIgnored private var session = UUID()
    @ObservationIgnored private var sequence = 0
    @ObservationIgnored private var start = ProcessInfo.processInfo.systemUptime
    @ObservationIgnored private var unreportedLoss = 0
    @ObservationIgnored private var pending: [LearningEvent] = []
    @ObservationIgnored private var writer: Task<Void, Never>?
    @ObservationIgnored private var timer: Task<Void, Never>?

    public init(directory: URL, defaults: UserDefaults = .standard, build: String) {
        journal = LearningJournal(directory: directory)
        self.defaults = defaults
        self.build = build
        enabled = !defaults.bool(forKey: "learningPaused")
        let key = defaults.string(forKey: "learningSalt").flatMap(UUID.init(uuidString:)) ?? UUID()
        salt = key
        defaults.set(key.uuidString, forKey: "learningSalt")
    }

    public func setEnabled(_ value: Bool) {
        guard !clearing, enabled != value else { return }
        if !value { record(.collection(enabled: false)) }
        enabled = value
        defaults.set(!value, forKey: "learningPaused")
        if value { record(.collection(enabled: true)) }
        commit()
    }

    public func record(_ action: LearningAction, visit: UUID? = nil) {
        guard enabled, !clearing else { return }
        guard pending.count < 1024 else {
            dropped += 1
            unreportedLoss += 1
            return
        }
        if unreportedLoss > 0 && pending.count < 1023 {
            append(.loss(count: unreportedLoss), visit: nil)
            unreportedLoss = 0
        }
        append(action, visit: visit)
    }

    private func append(_ action: LearningAction, visit: UUID?) {
        sequence += 1
        pending.append(LearningEvent(session: session, sequence: sequence, date: .now,
                                     elapsed: ProcessInfo.processInfo.systemUptime - start, build: build,
                                     cutoff: cutoff, visit: visit, action: action))
        if pending.count >= 32 { commit() }
        else if timer == nil && writer == nil {
            timer = Task {
                do { try await Task.sleep(for: .milliseconds(500)) } catch { return }
                commit()
            }
        }
    }

    public func commit() {
        timer?.cancel()
        timer = nil
        guard writer == nil, !pending.isEmpty else { return }
        writer = Task {
            while !pending.isEmpty {
                let batch = pending
                pending = []
                do { try await journal.append(batch) }
                catch {
                    do { try await journal.append(batch) }
                    catch {
                        for event in batch {
                            if case .loss(let count) = event.action { unreportedLoss += count }
                            else { dropped += 1; unreportedLoss += 1 }
                        }
                    }
                }
            }
            writer = nil
        }
    }

    public func flush() async {
        commit()
        await writer?.value
    }

    public func statistics() async throws -> LearningJournal.Statistics {
        await flush()
        return try await journal.statistics()
    }

    @discardableResult
    public func export(to url: URL) async throws -> Int {
        await flush()
        return try await journal.export(to: url)
    }

    public func clear() async throws {
        guard !clearing else { return }
        clearing = true
        defer { clearing = false }
        pending = []
        timer?.cancel()
        timer = nil
        await writer?.value
        try await journal.clear()
        dropped = 0
        unreportedLoss = 0
        session = UUID()
        sequence = 0
        start = ProcessInfo.processInfo.systemUptime
        salt = UUID()
        defaults.set(salt.uuidString, forKey: "learningSalt")
    }
}
