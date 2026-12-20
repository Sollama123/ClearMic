import ClearMicCore
import Combine
import Foundation

/// Polls the running engine for level metrics and scope waveforms on the main actor.
/// The audio path never touches Swift: this only reads lock-free atomics / copies the
/// scope ring. Polling stops whenever the engine is not running.
@MainActor
final class MeterStore: ObservableObject {
    @Published private(set) var metrics = EngineMetrics()
    @Published private(set) var inputScope: [Float] = []
    @Published private(set) var outputScope: [Float] = []

    /// True when recent output audio is present (drives subtle UI pulse, not a guarantee).
    var isActive: Bool { metrics.framesProcessed > 0 }

    private var task: Task<Void, Never>?
    private var engine: (() -> RunningEngine?)?
    private var intervalNs: () -> UInt64 = { 50_000_000 } // 20 Hz

    func start(engine: @escaping () -> RunningEngine?, interval: @escaping () -> UInt64) {
        stop()
        self.engine = engine
        self.intervalNs = interval
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.tick()
                let ns = self.intervalNs()
                try? await Task.sleep(nanoseconds: ns)
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
    }

    func tick() {
        guard let engine = engine?() else {
            if metrics != EngineMetrics() { metrics = EngineMetrics() }
            if !inputScope.isEmpty { inputScope = [] }
            if !outputScope.isEmpty { outputScope = [] }
            return
        }
        metrics = engine.metrics()
        inputScope = engine.scopeInput(maxFrames: 720)
        outputScope = engine.scopeOutput(maxFrames: 720)
    }
}
