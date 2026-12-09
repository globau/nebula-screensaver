import AppKit
import ImageIO
import Metal
import UniformTypeIdentifiers

struct Options {
    var snapshot: String?
    var profile: String?
    var timings: String?
    var duration: Double = 60
    var warmup: Double = 30
    var time: Double = 20
    var width = 2880
    var height = 1800
    var scale: Float = 2
    // fixed by default so successive snapshots show the same view
    var seed: UInt64 = 1
    // offscreen modes default to the original palette; the window keeps to this one when given
    var palette: Int?

    init(_ args: [String]) {
        var it = args.makeIterator()
        while let arg = it.next() {
            switch arg {
            case "--snapshot": snapshot = it.next()
            case "--profile": profile = it.next()
            case "--timings": timings = it.next()
            case "--duration": duration = it.next().flatMap(Double.init) ?? .nan
            case "--warmup": warmup = it.next().flatMap(Double.init) ?? .nan
            case "--time": time = it.next().flatMap(Double.init) ?? time
            case "--scale": scale = it.next().flatMap(Float.init) ?? scale
            case "--seed": seed = it.next().flatMap { UInt64($0) } ?? seed
            case "--palette": palette = it.next().flatMap { Int($0) }.flatMap { Palette.all.indices.contains($0) ? $0 : nil }
            case "--size":
                let parts = (it.next() ?? "").split(separator: "x").compactMap { Int($0) }
                if parts.count == 2 { (width, height) = (parts[0], parts[1]) }
            default: break
            }
        }
    }
}

func writeSnapshot(_ options: Options, to path: String) throws {
    guard let context = MetalContext.shared else { throw SetupError("metal unavailable") }
    let renderer = Renderer(context: context, seed: options.seed, palette: options.palette ?? 0)
    renderer.resize(width: options.width, height: options.height, pixelScale: options.scale)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: Tuning.colourFormat, width: options.width, height: options.height, mipmapped: false)
    descriptor.usage = [.renderTarget]
    descriptor.storageMode = .shared
    guard let target = context.device.makeTexture(descriptor: descriptor) else { throw SetupError("snapshot setup failed") }

    // the last frames are rendered so the nebula's temporal history has converged
    let step = 1.0 / Double(Tuning.frameRate)
    let frames = Int(options.time / step)
    let warmup = min(frames, 60)
    for _ in 0..<(frames - warmup) { renderer.advance(by: step) }
    var last: MTLCommandBuffer?
    for _ in 0..<warmup {
        renderer.advance(by: step)
        guard let buffer = context.queue.makeCommandBuffer() else { throw SetupError("snapshot setup failed") }
        renderer.encode(into: buffer, target: target)
        buffer.commit()
        last = buffer
    }
    last?.waitUntilCompleted()
    let bytesPerRow = options.width * 4
    var pixels = [UInt8](repeating: 0, count: bytesPerRow * options.height)
    target.getBytes(&pixels, bytesPerRow: bytesPerRow,
                    from: MTLRegionMake2D(0, 0, options.width, options.height), mipmapLevel: 0)
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let image = CGImage(width: options.width, height: options.height, bitsPerComponent: 8, bitsPerPixel: 32,
                              bytesPerRow: bytesPerRow, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                              bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: false,
                              intent: .defaultIntent),
          let destination = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL,
                                                            UTType.png.identifier as CFString, 1, nil) else {
        throw SetupError("png encoding failed")
    }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw SetupError("png write failed") }
    reportGPUTime(renderer: renderer, context: context, target: target)
}

func reportGPUTime(renderer: Renderer, context: MetalContext, target: MTLTexture) {
    let frames = 60
    var total = 0.0
    for _ in 0..<frames {
        guard let buffer = context.queue.makeCommandBuffer() else { return }
        renderer.advance(by: 1.0 / Double(Tuning.frameRate))
        renderer.encode(into: buffer, target: target)
        buffer.commit()
        buffer.waitUntilCompleted()
        total += buffer.gpuEndTime - buffer.gpuStartTime
    }
    print(String(format: "gpu time: %.2f ms/frame (%dx%d)", total / Double(frames) * 1000, target.width, target.height))
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuItemValidation, NSOpenSavePanelDelegate {
    private var window: NSWindow?
    private var seed = randomSeed()
    private var recording = RecordSettings(seed: 0, duration: 60, width: 2880, height: 1800, scale: 2)
    private var recordFields: (seed: NSTextField, duration: NSTextField, width: NSTextField, height: NSTextField)?
    private var isRecording = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = makeMenu()
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1280, height: 720),
                              styleMask: [.titled, .closable, .resizable, .miniaturizable],
                              backing: .buffered, defer: false)
        window.center()
        self.window = window
        startFlight()
        window.makeKeyAndOrderFront(nil)
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 53, event.window === self.window, self.window?.attachedSheet == nil { NSApp.terminate(nil) }
            return event
        }
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { !isRecording }

    private func makeMenu() -> NSMenu {
        func submenu(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
            let menu = NSMenu(title: title)
            items.forEach(menu.addItem)
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.submenu = menu
            return item
        }
        func item(_ title: String, _ action: Selector, _ key: String) -> NSMenuItem {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = self
            return item
        }
        let main = NSMenu()
        main.addItem(submenu("Nebula", [
            NSMenuItem(title: "Quit Nebula", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ]))
        main.addItem(submenu("Flight", [
            item("New Flight", #selector(newFlight(_:)), "n"),
            item("Restart Flight", #selector(restartFlight(_:)), "r"),
        ]))
        main.addItem(submenu("Record", [item("Render Video...", #selector(renderVideo(_:)), "e")]))
        return main
    }

    private func startFlight() {
        guard let window else { return }
        (window.contentView as? NebulaView)?.stopAnimation()
        guard let view = NebulaView(frame: window.contentLayoutRect, isPreview: false) else { NSApp.terminate(nil); return }
        view.seed = seed
        view.rendersOnAllScreens = true
        window.contentView = view
        window.title = "Nebula"
        view.startAnimation()
        print("seed: \(seed), palette: \(Palette.index(seed: seed))")
    }

    @objc private func newFlight(_ sender: Any?) {
        seed = randomSeed()
        startFlight()
    }

    @objc private func restartFlight(_ sender: Any?) {
        startFlight()
    }

    // a save panel with the recording settings as its accessory, checked before it closes
    @objc private func renderVideo(_ sender: Any?) {
        guard let window else { return }
        func field(_ value: String, width: CGFloat) -> NSTextField {
            let field = NSTextField(string: value)
            field.widthAnchor.constraint(equalToConstant: width).isActive = true
            return field
        }
        let fields = (seed: field(String(seed), width: 190), duration: field(String(format: "%g", recording.duration), width: 70),
                      width: field(String(recording.width), width: 70), height: field(String(recording.height), width: 70))
        let size = NSStackView(views: [fields.width, NSTextField(labelWithString: "x"), fields.height])
        let grid = NSGridView(views: [
            [NSTextField(labelWithString: "Seed:"), fields.seed],
            [NSTextField(labelWithString: "Duration (seconds):"), fields.duration],
            [NSTextField(labelWithString: "Size (pixels, at 2x):"), size],
        ])
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .firstBaseline
        grid.translatesAutoresizingMaskIntoConstraints = false
        let accessory = NSView()
        accessory.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: accessory.topAnchor, constant: 12),
            grid.bottomAnchor.constraint(equalTo: accessory.bottomAnchor, constant: -12),
            grid.centerXAnchor.constraint(equalTo: accessory.centerXAnchor),
            grid.leadingAnchor.constraint(greaterThanOrEqualTo: accessory.leadingAnchor, constant: 20),
        ])
        recordFields = fields

        let panel = NSSavePanel()
        panel.title = "Render Video"
        panel.prompt = "Render"
        panel.allowedContentTypes = [.quickTimeMovie, .mpeg4Movie]
        panel.nameFieldStringValue = "nebula-\(seed).mov"
        panel.accessoryView = accessory
        panel.delegate = self
        panel.beginSheetModal(for: window) { response in
            self.recordFields = nil
            guard response == .OK, let url = panel.url else { return }
            self.record(to: url)
        }
    }

    func panel(_ sender: Any, validate url: URL) throws {
        guard let fields = recordFields else { return }
        func value<T: LosslessStringConvertible>(_ field: NSTextField) -> T? {
            T(field.stringValue.trimmingCharacters(in: .whitespaces))
        }
        guard let seed: UInt64 = value(fields.seed), let duration: Double = value(fields.duration),
              let width: Int = value(fields.width), let height: Int = value(fields.height),
              duration.isFinite, duration >= 1, width > 0, height > 0, width.isMultiple(of: 2), height.isMultiple(of: 2) else {
            throw NSError(domain: NSCocoaErrorDomain, code: NSFormattingError, userInfo: [
                NSLocalizedDescriptionKey: "The seed must be a whole number, the duration at least one second, "
                    + "and the width and height positive even numbers.",
            ])
        }
        recording = RecordSettings(seed: seed, duration: duration, width: width, height: height, scale: 2)
    }

    // the window's flight is paused while rendering so the two do not compete for the gpu
    private func record(to url: URL) {
        let settings = recording
        let view = window?.contentView as? NebulaView
        view?.stopAnimation()
        isRecording = true
        print("rendering seed \(settings.seed), \(String(format: "%g", settings.duration)) s at \(settings.width)x\(settings.height), to \(url.path)")
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result {
                try recordVideo(settings, to: url) { percent in
                    DispatchQueue.main.async { self.window?.title = "Nebula - rendering \(percent)%" }
                }
            }
            DispatchQueue.main.async {
                self.isRecording = false
                self.window?.title = "Nebula"
                switch result {
                case .success: print("wrote \(url.path)")
                case .failure(let error): FileHandle.standardError.write(Data("recording failed: \(error)\n".utf8))
                }
                view?.startAnimation()
            }
        }
    }
}

let options = Options(Array(CommandLine.arguments.dropFirst()))

func randomSeed() -> UInt64 {
    while true {
        let seed = UInt64.random(in: .min ... .max)
        if options.palette.map({ Palette.index(seed: seed) == $0 }) ?? true { return seed }
    }
}
if let path = options.snapshot {
    do {
        try writeSnapshot(options, to: path)
    } catch {
        FileHandle.standardError.write(Data("snapshot failed: \(error)\n".utf8))
        exit(1)
    }
    exit(0)
}
if let path = options.profile ?? options.timings {
    do {
        try runProfile(options, directory: URL(fileURLWithPath: path))
    } catch {
        FileHandle.standardError.write(Data("profile failed: \(error)\n".utf8))
        exit(1)
    }
    exit(0)
}

setvbuf(stdout, nil, _IOLBF, 0)
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
