import SwiftUI
import TuningCore

enum FastTunePhase: Equatable {
    case idle
    case working(String)
    case done
    case failed(String)
}

/// Fast Tune: L, R and the front Sub only. EQ (16 bands per main, 10 on the sub), crossover, delay, polarity and
/// phase in about three minutes of sweeps, attended. Two fit passes plus a final check measurement.
extension AppModel {
    var fastSpeakers: [Speaker] { rig.layout.speakers(for: .mainsLRS) }
    func fastBells(_ sp: Speaker) -> Int { sp.isSub ? 10 : 16 }
    var fastRunning: Bool { if case .working = fastPhase { return true }; return false }

    /// Rough length: 5 sweeps per speaker (2 + 2 + 1 check).
    var fastEstimateSeconds: Double {
        Double(fastSpeakers.count * 5) * (runSettings.sweepSeconds + runSettings.tailSeconds + 1.2) + 10
    }

    func startFastTune() {
        guard !fastRunning, ensureStore() != nil else { return }
        cancelRequested = false
        fastBefore = [:]; fastAfter = [:]; fastTuningNumber = nil; fastProgress = 0
        runTask = Task { await fastTune() }
    }

    func stopFastTune() {
        cancelRequested = true
        runTask?.cancel()
        audio.setProgram(.silence, immediate: true)
        audio.allowSleep()
        fastPhase = .failed("Stopped by you.")
    }

    private func fastTune() async {
        let sps = fastSpeakers
        guard !sps.isEmpty else { fastPhase = .failed("No L, R or Sub in this layout."); return }
        audio.preventSleep(reason: "\(AppInfo.name) Fast Tune")
        defer { audio.allowSleep() }
        addLog(.runStart, "Fast Tune started: \(sps.map(\.name).joined(separator: ", "))")
        let totalSweeps = Double(sps.count * 5)
        var sweepsDone = 0.0
        let opts = TuningPipeline.Options(mode: .fullAuto,
                                          bellCounts: Dictionary(uniqueKeysWithValues: sps.map { ($0.name, fastBells($0)) }),
                                          farthest: nil, dspFor: session.dspAssignments, dspTimings: session.dspTimings,
                                          fit: eqFitOptions, targetLevelSPL: session.splWalk?.matchedLevelSPL ?? SafetyLimits.baseSPL)
        let layout = rig.layout

        func sweeps(_ sp: Speaker, count: Int, settings: [String: SpeakerSettings], label: String, tag: String) async throws -> SpeakerMeasurement {
            var reps: [SpeakerMeasurement] = []
            for k in 1...count {
                if cancelRequested { throw SafetyStop(reason: "Stopped by you.") }
                fastPhase = .working("\(label): \(sp.displayName) (sweep \(k) of \(count))")
                let m = try await measure([sp], settings: settings, pass: 900 + k, tag: "\(tag)-\(sp.name)-\(k)")
                reps.append(m)
                sweepsDone += 1
                fastProgress = sweepsDone / totalSweeps
            }
            return average(reps)
        }
        func fit(_ raw: [String: SpeakerMeasurement], previous: [String: SpeakerSettings]) async -> TuningPipeline.Output {
            await Task.detached(priority: .userInitiated) {
                TuningPipeline.run(layout: layout, workingMode: .mainsLRS, measurements: raw, previous: previous, options: opts)
            }.value
        }
        func score(_ m: [String: SpeakerMeasurement], _ s: [String: SpeakerSettings]) -> TuningScore {
            Scorer.score(layout: layout, corrected: m.mapValues(\.response), perMic: m.mapValues { Array($0.perMic.values) },
                         passbands: Scorer.passbands(s, layout: layout))
        }
        func save(_ out: TuningPipeline.Output, label: String, basedOn: Int?) -> Tuning {
            let sc = Scorer.score(layout: layout, corrected: out.predicted, perMic: out.predictedPerMic, passbands: Scorer.passbands(out.settings, layout: layout))
            let t = Tuning(number: session.nextTuningNumber, label: label, settings: out.settings, score: sc, predicted: out.predicted,
                           summary: TuningPipeline.plainChanges(from: [:], to: out.settings).prefix(12) + out.summary, basedOn: basedOn)
            session.tunings.append(t)
            try? store?.saveTuning(t)
            return t
        }

        do {
            // Pass 1: raw measurements, nothing in the path
            var raw1: [String: SpeakerMeasurement] = [:]
            for sp in sps {
                let m = try await sweeps(sp, count: 2, settings: [:], label: "Measuring", tag: "fast1")
                raw1[sp.name] = m
                measurements[sp.name] = m
                fastBefore[sp.name] = m.response
                try? store?.saveMeasurement(m, tag: "fast-before")
            }
            fastPhase = .working("Fitting EQ, crossover, delay and phase")
            let out1 = await fit(raw1, previous: [:])
            let t1 = save(out1, label: "Fast Tune pass 1", basedOn: nil)
            addLog(.change, "Fast Tune pass 1 saved as tuning \(t1.number)")

            // Pass 2: measure through pass-1 settings, refine
            var meas2: [String: SpeakerMeasurement] = [:], raw2: [String: SpeakerMeasurement] = [:]
            for sp in sps {
                let m = try await sweeps(sp, count: 2, settings: out1.settings, label: "Checking and refining", tag: "fast2")
                meas2[sp.name] = m
                raw2[sp.name] = m.removingProcessing(out1.settings[sp.name] ?? SpeakerSettings())
            }
            if let i = session.tunings.firstIndex(where: { $0.number == t1.number }) { session.tunings[i].measuredScore = score(meas2, out1.settings) }
            fastPhase = .working("Refining the fit")
            let out2 = await fit(raw2, previous: out1.settings)
            let t2 = save(out2, label: "Fast Tune pass 2", basedOn: t1.number)
            for a in out2.alerts { banner(.alert, a) }

            // Final check: one sweep each through the final settings
            var meas3: [String: SpeakerMeasurement] = [:]
            for sp in sps {
                meas3[sp.name] = try await sweeps(sp, count: 1, settings: out2.settings, label: "Final check", tag: "fast3")
            }
            if let i = session.tunings.firstIndex(where: { $0.number == t2.number }) { session.tunings[i].measuredScore = score(meas3, out2.settings) }

            // Keep whichever measured better
            let s1 = session.tunings.first { $0.number == t1.number }?.measuredScore?.overall ?? 0
            let s2 = session.tunings.first { $0.number == t2.number }?.measuredScore?.overall ?? 0
            let best = s2 >= s1 ? t2.number : t1.number
            fastAfter = (best == t2.number ? meas3 : meas2).mapValues(\.response)
            fastTuningNumber = best
            selectedTuning = best
            session.recommendedTuning = best
            fastProgress = 1
            fastPhase = .done
            saveSession()
            addLog(.runEnd, String(format: "Fast Tune done: tuning %d (measured %.0f vs %.0f)", best, max(s1, s2), min(s1, s2)))
            banner(.success, "Fast Tune done", "Tuning \(best) is ready. Type it into the Nexia from the table, or use Send to DSP (it asks first).")
        } catch {
            audio.setProgram(.silence, immediate: true)
            fastPhase = .failed(error.localizedDescription)
            addLog(.error, "Fast Tune stopped: \(error.localizedDescription)")
            if !(error is CancellationError), !cancelRequested { banner(.alert, "Fast Tune stopped", error.localizedDescription) }
        }
    }
}
