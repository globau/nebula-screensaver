import simd

// linear emission colours; each flight picks one from its seed
struct Palette {
    var shellA: SIMD3<Float>
    var shellB: SIMD3<Float>
    var shellHighlight: SIMD3<Float>
    var filigreeA: SIMD3<Float>
    var filigreeB: SIMD3<Float>
    var filigreeHighlight: SIMD3<Float>
    var haze: SIMD3<Float>
    var backdropA: SIMD3<Float>
    var backdropB: SIMD3<Float>

    static let all: [Palette] = [
        // oxygen blue shells, gold and ember filigree, hydrogen red haze
        Palette(shellA: [0.22, 0.48, 1.00], shellB: [0.45, 0.80, 1.00], shellHighlight: [0.75, 0.88, 1.0],
                filigreeA: [1.00, 0.26, 0.07], filigreeB: [1.00, 0.62, 0.12], filigreeHighlight: [1.0, 0.8, 0.45],
                haze: [1.00, 0.10, 0.06], backdropA: [0.0012, 0.0010, 0.0025], backdropB: [0.004, 0.0006, 0.0008]),
        // narrowband: teal shells, gold filigree
        Palette(shellA: [0.10, 0.62, 0.70], shellB: [0.30, 0.85, 0.65], shellHighlight: [0.75, 1.0, 0.92],
                filigreeA: [1.00, 0.42, 0.08], filigreeB: [1.00, 0.75, 0.20], filigreeHighlight: [1.0, 0.9, 0.55],
                haze: [0.90, 0.35, 0.05], backdropA: [0.0008, 0.0016, 0.0018], backdropB: [0.004, 0.0018, 0.0004]),
        // hydrogen: crimson and rose shells, pale cyan filigree
        Palette(shellA: [1.00, 0.10, 0.18], shellB: [0.95, 0.25, 0.50], shellHighlight: [1.0, 0.75, 0.85],
                filigreeA: [0.20, 0.70, 1.00], filigreeB: [0.50, 0.95, 1.00], filigreeHighlight: [0.85, 1.0, 1.0],
                haze: [0.70, 0.05, 0.25], backdropA: [0.0020, 0.0006, 0.0014], backdropB: [0.004, 0.0004, 0.0010]),
        // the original inverted: amber shells, electric blue filigree and haze
        Palette(shellA: [1.00, 0.45, 0.10], shellB: [1.00, 0.68, 0.28], shellHighlight: [1.0, 0.9, 0.7],
                filigreeA: [0.08, 0.30, 1.00], filigreeB: [0.20, 0.70, 1.00], filigreeHighlight: [0.65, 0.88, 1.0],
                haze: [0.20, 0.25, 1.00], backdropA: [0.0018, 0.0010, 0.0008], backdropB: [0.0006, 0.0010, 0.004]),
        // green oxygen shells, magenta and red filigree
        Palette(shellA: [0.11, 0.64, 0.32], shellB: [0.26, 0.78, 0.55], shellHighlight: [0.70, 0.9, 0.75],
                filigreeA: [1.00, 0.10, 0.30], filigreeB: [1.00, 0.30, 0.80], filigreeHighlight: [1.0, 0.75, 0.90],
                haze: [0.85, 0.06, 0.20], backdropA: [0.0008, 0.0018, 0.0012], backdropB: [0.004, 0.0006, 0.0016]),
    ]

    // a separate stream from the camera's, so the palette does not depend on how the camera draws
    static func index(seed: UInt64) -> Int {
        var rng = SplitMix64(seed: seed ^ 0x5041_4c45_5454_4521)
        return Int(rng.next() % UInt64(all.count))
    }
}
