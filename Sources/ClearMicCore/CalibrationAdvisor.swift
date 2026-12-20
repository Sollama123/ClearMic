import Foundation

/// One measurement from the calibration wizard.
public struct CalibrationSample: Equatable, Sendable {
    public var inputRmsDb: Double
    public var outputRmsDb: Double
    public var speechProbability: Double
    public var clippedSamples: UInt64

    public init(inputRmsDb: Double, outputRmsDb: Double, speechProbability: Double, clippedSamples: UInt64 = 0) {
        self.inputRmsDb = inputRmsDb
        self.outputRmsDb = outputRmsDb
        self.speechProbability = speechProbability
        self.clippedSamples = clippedSamples
    }
}

public struct CalibrationAdvice: Equatable, Sendable {
    public enum Step: Equatable, Sendable {
        case speakUp
        case moveCloser
        case tooLoud
        case lowerGain
        case speechNotDetected
        case good
    }
    /// Suggested additional output gain in dB (negative = lower). 0 when none needed.
    public let gainAdjustmentDb: Double
    public let step: Step
    public let headline: String
    public let detail: String

    public init(gainAdjustmentDb: Double, step: Step, headline: String, detail: String) {
        self.gainAdjustmentDb = gainAdjustmentDb
        self.step = step
        self.headline = headline
        self.detail = detail
    }
}

/// Pure rules for the calibration wizard: compares the measured microphone level and the
/// post-DSP output level to the leveler's target (-20 dBFS RMS) and suggests a single change.
public enum CalibrationAdvisor {
    public static let targetOutputRmsDb = -20.0

    public static func advise(sample: CalibrationSample, lowPowerMode: Bool = false) -> CalibrationAdvice {
        if sample.inputRmsDb < -52 || sample.speechProbability < 0.25 {
            return CalibrationAdvice(gainAdjustmentDb: 0, step: .speakUp,
                                     headline: "We didn't hear speech clearly",
                                     detail: "Say a full sentence at a normal volume, about a hand's width from the microphone.")
        }
        if sample.clippedSamples > 0 || sample.inputRmsDb > -3 {
            return CalibrationAdvice(gainAdjustmentDb: -6, step: .tooLoud,
                                     headline: "Your microphone is clipping",
                                     detail: "The input hit full scale. Lower the input level in System Settings > Sound, or move back slightly.")
        }
        if sample.inputRmsDb < -42 {
            return CalibrationAdvice(gainAdjustmentDb: 4, step: .moveCloser,
                                     headline: "Your voice is quiet",
                                     detail: "Move a little closer, or raise the microphone's input volume. \(lowPowerMode ? "Low Power mode is on; RNNoise only runs while it hears speech." : "")")
        }
        let delta = targetOutputRmsDb - sample.outputRmsDb
        if sample.outputRmsDb > -9 {
            return CalibrationAdvice(gainAdjustmentDb: max(-9, min(-3, delta)), step: .lowerGain,
                                     headline: "Your output is loud enough to distort calls",
                                     detail: "Lower the Output Gain slider or switch the leveler on to keep peaks controlled.")
        }
        if abs(delta) <= 4 {
            return CalibrationAdvice(gainAdjustmentDb: 0, step: .good,
                                     headline: "Levels look good",
                                     detail: "Your output sits near the leveler's target. Calls will hear you at a steady volume.")
        }
        let adj = max(-12, min(12, delta))
        return CalibrationAdvice(gainAdjustmentDb: (adj * 10).rounded() / 10, step: adj > 0 ? .moveCloser : .lowerGain,
                                 headline: adj > 0 ? "You can come up a little" : "Your output is a little loud",
                                 detail: "Adjust Output Gain by about \(String(format: "%+.1f", adj)) dB\(adj > 0 ? ", or move closer and repeat." : ".")")
    }
}
