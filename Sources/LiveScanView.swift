import SwiftUI
import AVFoundation
import AudioToolbox

/// A card the camera is following from frame to frame
struct LiveTrack: Identifiable {
    let id = UUID()
    /// Where it is on screen: 0 to 1, top-left origin
    var corners: [CGPoint]
    var box: CGRect
    var card: CardInfo?
    var confidence: MatchConfidence = .none
    var lastSeen = Date()
    var lastRead = Date.distantPast
    var reads: [Int] = []
    var added = false
    var found: FoundCard?
    /// What earlier frames read off this card
    var read: CardText?
}

/// Runs the camera (or, on the test iPhone, slides across a test photo) and reads cards as they appear
final class LiveEngine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    enum Mode: String, CaseIterable {
        case table = "Table"
        case stack = "One by one"
    }

    @Published var mode = Mode.table {
        didSet { queue.async { self.state = []; self.stackLast = nil; self.stackSawEmpty = true } }
    }
    @Published private(set) var tracks: [LiveTrack] = []
    /// Upright frame size, for drawing boxes in the right places
    @Published private(set) var frameSize = CGSize(width: 9, height: 16)
    @Published private(set) var fakeFrame: UIImage?
    @Published private(set) var message: String?
    /// What to do about glare, blur, a finger in the way...
    @Published private(set) var tip: String?
    private var tipAt = Date.distantPast

    /// Called on the main thread for each card to add
    var onAdd: ((FoundCard) -> Void)?

    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "live-scan", qos: .userInitiated)
    /// Reading text is slow, so it happens on its own queue while the boxes keep following the cards
    private let readQueue = DispatchQueue(label: "live-read", qos: .userInitiated)
    private var reading = false
    private var index = CardIndex(cards: [], japaneseNames: [])
    private var state: [LiveTrack] = []
    private var busy = false
    /// How long a card may be out of sight and still be the same one. A slow phone sees fewer frames, so it waits longer.
    private var patience = 0.6
    private var lastFrame = Date.distantPast
    private var outlinesAt = Date.distantPast
    private var outlinesTook = 0.0
    /// Test iPhone: how long frames and reads take
    private var times: (frames: [Double], reads: [Double]) = ([], [])
    private var stackLast: Int?
    private var stackCandidate: Int?
    private var stackSawEmpty = true
    private var emptySince: Date?
    private var fakeTimer: Timer?

    func start(index: CardIndex) {
        self.index = index
        if let name = UserDefaults.standard.string(forKey: "fakeCamera") {
            startFake(name)
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { ok in
            guard ok else {
                DispatchQueue.main.async { self.message = "Lot Scanner needs the camera. Turn it on in Settings > Lot Scanner." }
                return
            }
            self.queue.async { self.configure() }
        }
    }

    func stop() {
        fakeTimer?.invalidate()
        fakeTimer = nil
        queue.async { if self.session.isRunning { self.session.stopRunning() } }
    }

    private func configure() {
        session.beginConfiguration()
        if session.canSetSessionPreset(.hd4K3840x2160) {
            session.sessionPreset = .hd4K3840x2160
        } else {
            session.sessionPreset = .hd1920x1080
        }
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device), session.canAddInput(input) else {
            session.commitConfiguration()
            DispatchQueue.main.async { self.message = "The camera isn't available." }
            return
        }
        session.addInput(input)
        let output = AVCaptureVideoDataOutput()
        output.alwaysDiscardsLateVideoFrames = true
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        output.setSampleBufferDelegate(self, queue: queue)
        if session.canAddOutput(output) { session.addOutput(output) }
        session.commitConfiguration()
        if (try? device.lockForConfiguration()) != nil {
            if device.isFocusModeSupported(.continuousAutoFocus) { device.focusMode = .continuousAutoFocus }
            if device.isAutoFocusRangeRestrictionSupported { device.autoFocusRangeRestriction = .near }
            device.unlockForConfiguration()
        }
        session.startRunning()
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        // 12 looks a second are plenty, and keep the phone cool
        guard Date().timeIntervalSince(lastFrame) > 0.08, let pixels = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        // the camera's pictures are sideways; turn them upright for a phone held straight
        let ci = CIImage(cvPixelBuffer: pixels).oriented(.right)
        let upright = ci.transformed(by: CGAffineTransform(translationX: -ci.extent.minX, y: -ci.extent.minY))
        process(upright)
    }

    // MARK: Test iPhone: slide across a test photo like a hand-held camera

    private func startFake(_ name: String) {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        guard let photo = UIImage(contentsOfFile: docs.appendingPathComponent("TestLots").appendingPathComponent(name).path),
              let cg = photo.cgImage else {
            message = "No test photo"
            return
        }
        let started = Date()
        let W = CGFloat(cg.width), H = CGFloat(cg.height)
        let winW = W * 0.62, winH = min(H, winW * 1.3)
        fakeTimer = Timer.scheduledTimer(withTimeInterval: 0.15, repeats: true) { [weak self] _ in
            // like the real camera: a frame that comes while the last one is still being looked at is skipped
            guard let self, !self.busy else { return }
            self.busy = true
            let t = min(1, Date().timeIntervalSince(started) / 24)
            let x = (W - winW) * t
            let y = (H - winH) * 0.5
            guard let piece = cg.cropping(to: CGRect(x: x, y: y, width: winW, height: winH)) else {
                self.busy = false
                return
            }
            let frame = UIImage(cgImage: piece)
            self.queue.async {
                DispatchQueue.main.async { self.fakeFrame = frame }
                self.process(CIImage(cgImage: piece))
                // (only the main thread touches "busy")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { self.busy = false }
            }
        }
    }

    // MARK: Reading frames (on the live-scan queue)

    private func process(_ ci: CIImage) {
        let now = Date()
        let size = ci.extent.size
        patience = max(0.6, min(4, now.timeIntervalSince(lastFrame) * 2.5))
        lastFrame = now
        // The second finder looks at most 4 times a second, and never uses more than a tenth of the time: reading cards
        // matters more, and Apple's finder is enough to keep following one.
        let fresh = now.timeIntervalSince(outlinesAt) > max(0.25, outlinesTook * 10)
        var quads = CardReader.findCards(ci, minimumSize: mode == .stack ? 0.3 : 0.1, both: fresh)
        if fresh {
            outlinesAt = Date()
            outlinesTook = outlinesAt.timeIntervalSince(now)
        }
        if mode == .stack {
            quads = Array(quads.sorted { $0.box.width * $0.box.height > $1.box.width * $1.box.height }.prefix(1))
            processStack(ci, quads.first, now: now)
        } else {
            for q in quads { follow(ci, q, now: now) }
            // forget cards gone for a while (added ones are kept a little longer, to spot them coming back)
            state.removeAll { now.timeIntervalSince($0.lastSeen) > ($0.added ? max(4, patience * 2) : patience * 2) }
        }
        let snapshot = state.filter { now.timeIntervalSince($0.lastSeen) < patience }
        note(frame: Date().timeIntervalSince(now))
        DispatchQueue.main.async {
            self.frameSize = size
            self.tracks = snapshot
        }
    }

    private func note(frame: Double? = nil, read: Double? = nil) {
        guard UserDefaults.standard.string(forKey: "fakeCamera") != nil else { return }
        if let frame { times.frames.append(frame) }
        if let read { times.reads.append(read) }
        func middle(_ v: [Double]) -> String { v.isEmpty ? "-" : String(format: "%.2f s", v.sorted()[v.count / 2]) }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        try? "\(times.frames.count) frames, \(middle(times.frames)) each; \(times.reads.count) cards read, \(middle(times.reads)) each\n\(Stopwatch.report)"
            .write(to: docs.appendingPathComponent("live-times.txt"), atomically: true, encoding: .utf8)
    }

    private func corners(_ q: CardReader.Quad) -> [CGPoint] {
        [q.topLeft, q.topRight, q.bottomRight, q.bottomLeft].map { CGPoint(x: $0.x, y: 1 - $0.y) }
    }

    /// Table mode: follow every card on every frame (fast), read one unread card at a time (slow, on the
    /// reading queue), and add each card once
    private func follow(_ ci: CIImage, _ q: CardReader.Quad, now: Date) {
        let box = q.screenBox
        var i = state.firstIndex { now.timeIntervalSince($0.lastSeen) < patience && CardReader.overlap($0.box, box) > 0.3 }
        if i == nil {
            state.append(LiveTrack(corners: corners(q), box: box))
            i = state.count - 1
        }
        guard let k = i else { return }
        state[k].corners = corners(q)
        state[k].box = box
        state[k].lastSeen = now
        let needsRead = !state[k].added && now.timeIntervalSince(state[k].lastRead) > 0.35
        guard needsRead, !reading else { return }
        reading = true
        state[k].lastRead = now
        let trackID = state[k].id
        let index = self.index, before = state[k].read
        readQueue.async {
            let started = Date()
            let found = CardReader.readCard(ci, q, index: index, before: before)
            let took = Date().timeIntervalSince(started)
            self.queue.async {
                self.reading = false
                self.note(read: took)
                if let found { self.apply(found, to: trackID) }
            }
        }
    }

    /// A card was read: decide whether to add it
    private func apply(_ found: FoundCard, to trackID: UUID) {
        guard let k = state.firstIndex(where: { $0.id == trackID }) else { return }
        let now = Date()
        state[k].found = found
        state[k].card = found.match.card
        state[k].confidence = found.match.confidence
        // glare moves when the card or phone moves, so remember what could be read before
        if state[k].read == nil || found.text.number != nil { state[k].read = found.text }
        show(found)
        guard let id = found.match.card?.id else { return }
        state[k].reads.append(id)
        // add when it's sure, or when two reads in a row agree
        let reads = state[k].reads
        let agreed = reads.count >= 2 && reads[reads.count - 1] == reads[reads.count - 2]
        // never add on the name alone: many cards share a name, so wait until the number is in view
        // (the picture and text together have to be sure, or say the same thing twice and be fairly sure)
        guard found.match.confidence == .sure || (agreed && found.match.chance >= 0.6) else { return }
        state[k].added = true
        // the camera lost a card for a moment and found it again: it's the same card, don't add it twice.
        // (Two copies side by side are both on screen at once, so they still count as two.)
        if let old = state.firstIndex(where: { $0.id != trackID && $0.added && $0.card?.id == id
                                               && now.timeIntervalSince($0.lastSeen) > 0.12
                                               && now.timeIntervalSince($0.lastSeen) < 4 }) {
            state.remove(at: old)
            return
        }
        add(found)
    }

    /// Only while a card isn't sure yet: a card that was read fine needs no advice
    private func show(_ found: FoundCard) {
        let now = Date()
        let new = found.match.confidence == .sure ? nil : found.problems?.tip
        // keep it up long enough to read
        guard new != nil || now.timeIntervalSince(tipAt) > 2.5 else { return }
        if new != nil { tipAt = now }
        DispatchQueue.main.async { if self.tip != new { self.tip = new } }
    }

    /// One-by-one mode: one card under the camera; add it when it's read the same twice,
    /// unless it's the same card as last time and the camera never saw an empty table in between
    private func processStack(_ ci: CIImage, _ q: CardReader.Quad?, now: Date) {
        guard let q else {
            if emptySince == nil { emptySince = now }
            if let e = emptySince, now.timeIntervalSince(e) > 0.3 { stackSawEmpty = true }
            state = []
            return
        }
        emptySince = nil
        var track = state.first ?? LiveTrack(corners: corners(q), box: q.screenBox)
        track.corners = corners(q)
        track.box = q.screenBox
        track.lastSeen = now
        if let found = CardReader.readCard(ci, q, index: index) {
            track.found = found
            track.card = found.match.card
            track.confidence = found.match.confidence
            show(found)
            let id = found.match.chance >= 0.6 ? found.match.card?.id : nil
            let stable = id != nil && id == stackCandidate
            stackCandidate = id
            if stable, let id, id != stackLast || stackSawEmpty {
                stackLast = id
                stackSawEmpty = false
                track.added = true
                add(found)
            } else if id != stackLast {
                track.added = false
            }
        }
        state = [track]
    }

    private func add(_ found: FoundCard) {
        DispatchQueue.main.async {
            AudioServicesPlaySystemSound(1057)
            UINotificationFeedbackGenerator().notificationOccurred(.success)
            self.onAdd?(found)
        }
    }
}

struct LiveScanView: View {
    @EnvironmentObject var lot: LotStore
    @ObservedObject private var prices = PriceList.shared
    @StateObject private var engine = LiveEngine()
    @Environment(\.dismiss) private var dismiss
    @State private var session: UUID?
    @State private var addedIDs: [UUID] = []
    @State private var lastName: String?

    private var addedValue: Double {
        addedIDs.compactMap { id in lot.cards.first(where: { $0.id == id }) }.reduce(0) { $0 + lot.value($1) }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { geo in
                let rect = fit(engine.frameSize, in: geo.size)
                ZStack(alignment: .topLeading) {
                    if let frame = engine.fakeFrame {
                        Image(uiImage: frame).resizable().scaledToFit()
                            .frame(width: geo.size.width, height: geo.size.height)
                    } else {
                        CameraPreview(session: engine.session)
                    }
                    ForEach(engine.tracks) { t in
                        TrackOutline(track: t, rect: rect)
                    }
                }
            }
            .ignoresSafeArea()

            VStack(spacing: 0) {
                HStack {
                    Button {
                        close()
                    } label: {
                        Text("Done").font(.system(size: 17, weight: .bold))
                            .padding(.horizontal, 16).padding(.vertical, 9)
                            .background(Capsule().fill(Color.black.opacity(0.6)))
                    }
                    Spacer()
                    Picker("Mode", selection: $engine.mode) {
                        ForEach(LiveEngine.Mode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 200)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                Spacer()
                bottomPanel
            }
            .foregroundStyle(Color.white)

            if let message = engine.message {
                Text(message)
                    .multilineTextAlignment(.center)
                    .padding(20)
                    .background(RoundedRectangle(cornerRadius: 16).fill(Theme.panel))
                    .padding(30)
            }
        }
        .preferredColorScheme(.dark)
        .task {
            var waited = 0
            while !prices.ready && waited < 60 {
                try? await Task.sleep(nanoseconds: 500_000_000)
                waited += 1
            }
            session = lot.startLiveSession()
            engine.onAdd = { found in
                guard let session else { return }
                let card = lot.keep(found, photo: session, append: true)
                addedIDs.append(card.id)
                lastName = found.match.card?.name
            }
            engine.start(index: prices.index)
        }
        .onDisappear { engine.stop() }
    }

    private var bottomPanel: some View {
        VStack(spacing: 10) {
            Group {
                if let tip = engine.tip {
                    Label(tip, systemImage: "exclamationmark.triangle.fill").foregroundStyle(Theme.warn)
                } else {
                    Text(engine.mode == .table
                         ? "Move slowly over the cards. Each one is added once, with a beep."
                         : "Hold still over one card at a time and swap cards. It beeps as each is added.")
                        .foregroundStyle(Color.white.opacity(0.85))
                }
            }
            .font(.system(size: 13))
            .multilineTextAlignment(.center)
            .frame(minHeight: 34)
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(addedIDs.count) added · \(money(addedValue))")
                        .font(.system(size: 20, weight: .heavy))
                        .monospacedDigit()
                    Text(lastName.map { "Last: \($0)" } ?? "Nothing added yet")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.soft)
                        .lineLimit(1)
                }
                Spacer()
                Button {
                    if let last = addedIDs.popLast() {
                        lot.remove(last)
                        lastName = addedIDs.last.flatMap { id in lot.cards.first(where: { $0.id == id }) }.flatMap { lot.info($0)?.name }
                    }
                } label: {
                    Label("Undo", systemImage: "arrow.uturn.backward")
                        .font(.system(size: 15, weight: .bold))
                        .padding(.horizontal, 14).padding(.vertical, 10)
                        .background(Capsule().fill(Color.white.opacity(0.15)))
                }
                .disabled(addedIDs.isEmpty)
            }
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 20).fill(Color.black.opacity(0.7)))
        .padding(.horizontal, 12)
        .padding(.bottom, 8)
    }

    private func close() {
        engine.stop()
        if let session { lot.endLiveSession(session) }
        dismiss()
    }

    /// Where the frame sits on screen when fitted (no cropping)
    private func fit(_ frame: CGSize, in box: CGSize) -> CGRect {
        guard frame.width > 0, frame.height > 0 else { return CGRect(origin: .zero, size: box) }
        let scale = min(box.width / frame.width, box.height / frame.height)
        let w = frame.width * scale, h = frame.height * scale
        return CGRect(x: (box.width - w) / 2, y: (box.height - h) / 2, width: w, height: h)
    }
}

private struct TrackOutline: View {
    let track: LiveTrack
    let rect: CGRect

    private var color: Color {
        if track.added { return Theme.value }
        if track.card != nil { return Theme.warn }
        return Color.white
    }

    var body: some View {
        let pts = track.corners.map { CGPoint(x: rect.minX + $0.x * rect.width, y: rect.minY + $0.y * rect.height) }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        ZStack(alignment: .topLeading) {
            Path { p in
                guard let first = pts.first else { return }
                p.move(to: first)
                for pt in pts.dropFirst() { p.addLine(to: pt) }
                p.closeSubpath()
            }
            .stroke(color, lineWidth: 3)
            VStack(spacing: 1) {
                if let card = track.card {
                    Text(card.name).font(.system(size: 11, weight: .bold)).lineLimit(1)
                    Text(card.price(nil).map { money($0.price) } ?? "–").font(.system(size: 13, weight: .heavy))
                } else {
                    Text(track.found?.problems?.short ?? "Reading…").font(.system(size: 11, weight: .bold))
                }
            }
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.75)))
            .foregroundStyle(color)
            .frame(maxWidth: max(60, (xs.max() ?? 0) - (xs.min() ?? 0)))
            .position(x: ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2, y: ((ys.min() ?? 0) + (ys.max() ?? 0)) / 2)
        }
    }
}

/// The live camera picture (fitted, not cropped, so the boxes line up)
struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var preview: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let v = PreviewView()
        v.preview.session = session
        v.preview.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }

    func updateUIView(_ view: PreviewView, context: Context) {}
}
