import AppKit
import ClearMicCore
import Combine
import Foundation

/// What the level bars show, rounded so that an unchanged picture is not redrawn.
struct Levels: Equatable {
    var inputDb: Double = -60
    var outputDb: Double = -60

    init() {}
    init(_ m: EngineMetrics) {
        func step(_ db: Double) -> Double { db.isFinite ? max(-60, min(0, db.rounded())) : -60 }
        inputDb = step(m.inputRmsDb)
        outputDb = step(m.outputRmsDb)
    }
}

/// Polls the running engine for levels (lock-free atomics only) while a window is on screen.
/// Observed only by the meter view, so a tick never redraws the rest of the interface.
@MainActor
final class MeterStore: ObservableObject {
    @Published private(set) var levels = Levels()

    /// Replaced by the offscreen render harness. The menu bar item's own window is not `.normal`.
    var isOnScreen: () -> Bool = {
        NSApp.windows.contains { $0.level == .normal && $0.occlusionState.contains(.visible) }
    }

    private var task: Task<Void, Never>?
    private var engine: (() -> RunningEngine?)?

    func start(engine: @escaping () -> RunningEngine?) {
        stop()
        self.engine = engine
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let visible = self.isOnScreen()
                if visible { self.tick() }
                try? await Task.sleep(nanoseconds: visible ? 66_000_000 : 500_000_000)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func tick() {
        let next = engine?().map { Levels($0.metrics()) } ?? Levels()
        if next != levels { levels = next }
    }
}
