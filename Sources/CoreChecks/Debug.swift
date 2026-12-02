import Foundation
import TuningCore
func debugSweep() {
    let sweep = LogSweep(sampleRate: 48_000, startHz: 20, durationSeconds: 1.0, levelDBFS: -12, tailSeconds: 0.3)
    let inv = sweep.inverseFilter()
    let probe = FFT.convolve(Array(sweep.samples().prefix(sweep.sweepSampleCount)), inv)
    let spec = FFT.forward(real: probe)
    for f in [100.0, 1000, 5000] {
        let bin = Int(f / 48000 * Double(spec.count))
        print("probe", f, spec[bin].dB)
    }
    let rec = VirtualRoom.syntheticRecording(sweep: sweep, delayMs: 7.5, inverted: true)
    let r = SweepAnalyzer.analyze(recording: rec, sweep: sweep)
    print("ir peak", r.impulse.map { abs($0) }.max()!, "len", r.impulse.count, "pre", r.preRollSamples)
    for f in [100.0, 1000, 5000] { print("resp", f, r.response.magnitude(at: f)) }
}
func debugFit() {
    let grid = FrequencyResponse.logGrid(pointsPerOctave: 48)
    let bands: [PEQBand] = [PEQBand(frequencyHz: 266, gainDB: 5, bandwidthOct: 0.4), PEQBand(frequencyHz: 525, gainDB: 4, bandwidthOct: 0.3),
                            PEQBand(frequencyHz: 90, gainDB: -14, bandwidthOct: 0.12), PEQBand(frequencyHz: 3000, gainDB: -3, bandwidthOct: 1)]
    let measured = FrequencyResponse(frequencies: grid, magnitudeDB: grid.map { 80 + PEQFitter.eqCurveDB(bands, at: $0) })
    var o = FitOptions(); o.bandCount = 10
    let fit = PEQFitter.fit(measured: measured, options: o)
    print("nulls", fit.nulls)
    for b in fit.bands { print(String(format: "%.0f Hz %+.1f dB %.2f oct", b.frequencyHz, b.gainDB, b.bandwidthOct)) }
    for s in fit.steps { print(s.index, s.reason, s.rmsErrorAfterDB) }
    print(fit.rmsErrorBeforeDB, fit.rmsErrorAfterDB, "target", fit.target.magnitudeDB.first!)
}
func debugPipe() {
    let room = VirtualRoom()
    var meas: [String: SpeakerMeasurement] = [:]
    for sp in room.layout.speakers(for: .atmos) { meas[sp.name] = room.measure(sp, mics: MicSlot.defaults) }
    for (k, m) in meas.sorted(by: { $0.value.arrivalMs > $1.value.arrivalMs }) { print(k, String(format: "%.2f", m.arrivalMs)) }
    let out = TuningPipeline.run(layout: room.layout, workingMode: .atmos, measurements: meas, previous: [:], options: .init(mode: .simple, farthest: "Lrs"))
    for (k, s) in out.settings.sorted(by: { $0.key < $1.key }) { print(k, String(format: "delay %.2f gain %.1f pol %d phase %.0f bells %d", s.delayMs, s.gainDB, s.polarityInverted ? 1 : 0, s.phaseDeg, s.peq.count)) }
    out.summary.forEach { print("•", $0) }
}
func debugScore() {
    let room = VirtualRoom()
    var meas: [String: SpeakerMeasurement] = [:]
    for sp in room.layout.speakers(for: .atmos) { meas[sp.name] = room.measure(sp, mics: MicSlot.defaults) }
    let out = TuningPipeline.run(layout: room.layout, workingMode: .atmos, measurements: meas, previous: [:], options: .init(mode: .fullAuto, farthest: "Lrs"))
    let pb = Scorer.passbands(out.settings, layout: room.layout)
    let sc = Scorer.score(layout: room.layout, corrected: out.predicted, perMic: out.predictedPerMic, passbands: pb)
    print("overall", sc.overall, "flat", sc.flatness, "match", sc.matching, "cons", sc.consistency)
    if let l = out.predicted["L"], let r = out.predicted["R"], let s = out.predicted["LFE"] {
        print("L mid", l.averageLevel(from: 200, to: 2000), "R mid", r.averageLevel(from: 200, to: 2000), "sub", s.averageLevel(from: pb["LFE"]!.lowerBound, to: pb["LFE"]!.upperBound), pb["LFE"]!)
    }
}
