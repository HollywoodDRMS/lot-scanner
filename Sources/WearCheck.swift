import SwiftUI
import PhotosUI
import CoreImage

/// Edge whitening measured from a photo of the card's back, where the dark border shows it best.
struct Wear: Equatable {
    /// Share of each edge that has gone white, 0 to 1: top, right, bottom, left
    let edges: [Double]
    /// The same for the corners: top left, top right, bottom right, bottom left
    let corners: [Double]

    var worstEdge: Double { edges.max() ?? 0 }
    var worstCorner: Double { corners.max() ?? 0 }
    var average: Double { (edges + corners).reduce(0, +) / 8 }

    /// Nil when the picture has no dark border to compare with (a light border, or not a card's back)
    static func measure(_ cg: CGImage) -> Wear? {
        let w = 504, h = 704
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let ok: Bool = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        func look(_ x: Int, _ y: Int) -> (light: Double, colour: Double) {
            let i = (y * w + x) * 4
            let r = Double(px[i]), g = Double(px[i + 1]), b = Double(px[i + 2])
            let hi = max(r, g, b), lo = min(r, g, b)
            return (hi / 255, hi > 0 ? (hi - lo) / hi : 0)
        }
        // the border's normal look, a little way in from the edge
        var lights: [Double] = [], colours: [Double] = []
        for t in stride(from: 60, to: w - 60, by: 4) { for y in [14, h - 15] { let c = look(t, y); lights.append(c.light); colours.append(c.colour) } }
        for t in stride(from: 60, to: h - 60, by: 4) { for x in [14, w - 15] { let c = look(x, t); lights.append(c.light); colours.append(c.colour) } }
        let light = lights.sorted()[lights.count / 2], colour = colours.sorted()[colours.count / 2]
        guard light < 0.75, colour > 0.25 else { return nil }
        // white spots: clearly brighter and greyer than the border. The outer 2 pixels are skipped: they can be the table.
        func white(_ x: Int, _ y: Int) -> Bool {
            let c = look(x, y)
            return c.light > light + 0.18 && c.colour < colour * 0.6
        }
        func share(_ xs: Range<Int>, _ ys: Range<Int>) -> Double {
            var n = 0, hit = 0
            for y in ys { for x in xs { n += 1; if white(x, y) { hit += 1 } } }
            return n > 0 ? Double(hit) / Double(n) : 0
        }
        let c = 34, a = 2, d = 9
        return Wear(edges: [share(c..<(w - c), a..<d), share((w - d)..<(w - a), c..<(h - c)),
                            share(c..<(w - c), (h - d)..<(h - a)), share(a..<d, c..<(h - c))],
                    corners: [share(6..<22, 6..<22), share((w - 22)..<(w - 6), 6..<22),
                              share((w - 22)..<(w - 6), (h - 22)..<(h - 6)), share(6..<22, (h - 22)..<(h - 6))])
    }

    /// The best and worst condition the whitening alone points to
    var range: (Condition, Condition) {
        let worst = max(worstEdge, worstCorner * 0.6)
        if average < 0.01, worst < 0.04 { return (.nm, .nm) }
        if average < 0.05, worst < 0.12 { return (.nm, .lp) }
        if average < 0.14 { return (.lp, .mp) }
        return (.mp, .hp)
    }

    static func words(_ v: Double) -> String { v < 0.01 ? "clean" : v < 0.05 ? "a little white" : v < 0.15 ? "clearly white" : "very white" }
}

struct WearCheckView: View {
    let ids: [UUID]
    @EnvironmentObject var lot: LotStore
    @Environment(\.dismiss) private var dismiss
    @State private var item: PhotosPickerItem?
    @State private var camera = false
    @State private var picture: UIImage?
    @State private var wear: Wear?
    @State private var tried = false
    @State private var crease = false
    @State private var dent = false
    @State private var peel = false
    @State private var scratches = false

    /// What you ticked can only make the condition worse
    private var range: (Condition, Condition)? {
        let order = Condition.allCases
        guard wear != nil || crease || dent || peel || scratches else { return nil }
        var (a, b) = wear?.range ?? (.nm, .lp)
        func atLeast(_ x: Condition, _ y: Condition) {
            if order.firstIndex(of: a)! < order.firstIndex(of: x)! { a = x }
            if order.firstIndex(of: b)! < order.firstIndex(of: y)! { b = y }
        }
        if scratches { atLeast(.lp, .mp) }
        if dent { atLeast(.mp, .hp) }
        if crease { atLeast(.hp, .dmg) }
        if peel { atLeast(.dmg, .dmg) }
        return (a, b)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text("Take a photo of the card's back, out of its sleeve, on a dark table. White edges show best there.")
                        .font(.system(size: 15)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                    if let picture {
                        Image(uiImage: picture).resizable().scaledToFit().frame(maxHeight: 260).frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    HStack(spacing: 10) {
                        Button { camera = true } label: { label("Photo", "camera.fill") }.disabled(!CameraPicker.available)
                        PhotosPicker(selection: $item, matching: .images) { label("Choose", "photo") }
                    }
                    if let wear {
                        section("White edges") {
                            ForEach(Array(zip(["Top edge", "Right edge", "Bottom edge", "Left edge"], wear.edges)), id: \.0) { row($0, $1) }
                            ForEach(Array(zip(["Top left corner", "Top right corner", "Bottom right corner", "Bottom left corner"], wear.corners)), id: \.0) { row($0, $1) }
                        }
                    } else if tried {
                        Text("Couldn't measure the edges. Make sure the whole back is in the photo, with no sleeve and no strong glare.")
                            .font(.system(size: 14)).foregroundStyle(Theme.warn).fixedSize(horizontal: false, vertical: true)
                    }
                    section("What a photo can't show well") {
                        Toggle("It has a crease or bend", isOn: $crease)
                        Toggle("It has a dent", isOn: $dent)
                        Toggle("It's peeling or torn", isOn: $peel)
                        Toggle("You can see scratches in the light", isOn: $scratches)
                    }
                    if let range {
                        section("Probably") {
                            Text(range.0 == range.1 ? range.0.title : "\(range.0.title) to \(range.1.title)").font(.system(size: 22, weight: .heavy))
                            Text("A guide only. It isn't a grade, and it can't promise what PSA or a shop would say.")
                                .font(.system(size: 12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                            Button {
                                lot.setCondition(ids, range.1)
                                dismiss()
                            } label: {
                                Text("Use \(range.1.title)").font(.system(size: 16, weight: .bold)).foregroundStyle(Color.black)
                                    .frame(maxWidth: .infinity, minHeight: 48)
                                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.accent))
                            }
                        }
                    }
                }
                .padding(16)
            }
            .background(AppBackground())
            .navigationTitle("Check the wear")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
            .fullScreenCover(isPresented: $camera) { CameraPicker { check($0) }.ignoresSafeArea() }
            .onChange(of: item) { new in
                Task {
                    if let data = try? await new?.loadTransferable(type: Data.self), let img = UIImage(data: data) { check(img) }
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    private func check(_ image: UIImage) {
        tried = true
        Task {
            let flat = await Task.detached { CardReader.flatCard(image) }.value
            picture = flat.map { UIImage(cgImage: $0) } ?? image
            wear = flat.flatMap { Wear.measure($0) }
        }
    }

    private func row(_ name: String, _ v: Double) -> some View {
        HStack {
            Text(name).foregroundStyle(Theme.soft)
            Spacer()
            Text(Wear.words(v)).fontWeight(.semibold).foregroundStyle(v < 0.01 ? Theme.value : v < 0.05 ? Theme.warn : Theme.bad)
        }
        .font(.system(size: 14))
    }

    private func label(_ t: String, _ icon: String) -> some View {
        Label(t, systemImage: icon).font(.system(size: 16, weight: .bold))
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.accent.opacity(0.2)))
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
    }
}
