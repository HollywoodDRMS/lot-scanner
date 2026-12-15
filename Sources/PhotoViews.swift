import SwiftUI

/// Every photo in this lot
struct PhotoListView: View {
    @EnvironmentObject var lot: LotStore
    @State private var autoOpen = false

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 12) {
                if lot.photos.isEmpty {
                    Text("No photos yet.").foregroundStyle(Theme.soft).padding(.top, 40)
                }
                ForEach(lot.photos.reversed()) { photo in
                    NavigationLink { PhotoDetailView(photoID: photo.id) } label: {
                        HStack(spacing: 12) {
                            if photo.kind == "live" {
                                Image(systemName: "viewfinder")
                                    .font(.system(size: 28))
                                    .foregroundStyle(Theme.accent)
                                    .frame(width: 90, height: 68)
                                    .background(RoundedRectangle(cornerRadius: 8).fill(Theme.accent.opacity(0.12)))
                            } else {
                                LocalImage(url: LotStore.photoURL(photo.id))
                                    .frame(width: 90, height: 68)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                            }
                            VStack(alignment: .leading, spacing: 3) {
                                Text("\(photo.kind == "live" ? "Live scan: " : "")\(photo.found) \(photo.found == 1 ? "card" : "cards") found")
                                    .font(.system(size: 16, weight: .semibold))
                                Text(photo.date.formatted(date: .abbreviated, time: .shortened))
                                    .font(.system(size: 12)).foregroundStyle(Theme.soft)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").foregroundStyle(Theme.soft)
                        }
                        .padding(10)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
        }
        .background(AppBackground())
        .navigationTitle("Your photos")
        .navigationDestination(isPresented: $autoOpen) {
            if let first = lot.photos.first { PhotoDetailView(photoID: first.id) }
        }
        .onAppear {
            if UserDefaults.standard.bool(forKey: "autoPhoto") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { autoOpen = true }
            }
        }
    }
}

/// One photo with a box around every card it found: green = sure, orange = check it, red = couldn't read
struct PhotoDetailView: View {
    let photoID: UUID
    @EnvironmentObject var lot: LotStore
    @Environment(\.dismiss) private var dismiss
    @State private var picked: LotCard?
    @State private var image: UIImage?

    private var cards: [LotCard] { lot.cards.filter { $0.photo == photoID } }
    private var isLive: Bool { lot.photos.first(where: { $0.id == photoID })?.kind == "live" }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if isLive {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                        ForEach(cards) { card in
                            VStack(spacing: 3) {
                                LocalImage(url: LotStore.cropURL(card.id))
                                    .aspectRatio(63.0 / 88.0, contentMode: .fit)
                                    .clipShape(RoundedRectangle(cornerRadius: 4))
                                Text(lot.info(card) == nil ? "?" : money(lot.value(card)))
                                    .font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.value)
                            }
                            .onTapGesture { picked = card }
                        }
                    }
                } else if let image {
                    GeometryReader { geo in
                        let size = fit(image.size, in: geo.size.width)
                        ZStack(alignment: .topLeading) {
                            Image(uiImage: image).resizable().frame(width: size.width, height: size.height)
                            ForEach(cards) { card in
                                CardOutline(card: card, size: size, value: lot.value(card))
                                    .onTapGesture { picked = card }
                            }
                        }
                    }
                    .aspectRatio(image.size.width / max(image.size.height, 1), contentMode: .fit)
                }
                HStack(spacing: 14) {
                    Key(color: Theme.value, text: "Sure")
                    Key(color: Theme.warn, text: "Check")
                    Key(color: Theme.bad, text: "Couldn't read")
                }
                Text("Tap a box to see that card. Cards with no box weren't found: try another photo with more space between them.")
                    .font(.system(size: 13)).foregroundStyle(Theme.soft)
                Button(role: .destructive) {
                    lot.removePhoto(photoID)
                    dismiss()
                } label: {
                    Label("Remove this photo and its cards", systemImage: "trash")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bad.opacity(0.15)))
                        .foregroundStyle(Theme.bad)
                }
            }
            .padding(16)
        }
        .background(AppBackground())
        .navigationTitle("\(cards.count) cards")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $picked) { card in
            CardDetailView(ids: [card.id]).environmentObject(lot)
        }
        .task { image = UIImage(contentsOfFile: LotStore.photoURL(photoID).path) }
    }

    private func fit(_ s: CGSize, in width: CGFloat) -> CGSize {
        CGSize(width: width, height: width * s.height / max(s.width, 1))
    }

    private struct Key: View {
        let color: Color
        let text: String
        var body: some View {
            HStack(spacing: 5) {
                RoundedRectangle(cornerRadius: 2).stroke(color, lineWidth: 2).frame(width: 12, height: 16)
                Text(text).font(.system(size: 12))
            }
        }
    }
}

private struct CardOutline: View {
    let card: LotCard
    let size: CGSize
    let value: Double

    private var color: Color {
        switch card.confidence {
        case .sure: return Theme.value
        case .check: return Theme.warn
        case .none: return Theme.bad
        }
    }

    var body: some View {
        let pts = card.corners.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
        let xs = pts.map(\.x), ys = pts.map(\.y)
        ZStack(alignment: .topLeading) {
            Path { p in
                guard let first = pts.first else { return }
                p.move(to: first)
                for pt in pts.dropFirst() { p.addLine(to: pt) }
                p.closeSubpath()
            }
            .fill(color.opacity(0.12))
            Path { p in
                guard let first = pts.first else { return }
                p.move(to: first)
                for pt in pts.dropFirst() { p.addLine(to: pt) }
                p.closeSubpath()
            }
            .stroke(color, lineWidth: 2.5)
            if card.cardID != nil {
                Text(money(value, cents: value < 100))
                    .font(.system(size: 11, weight: .heavy))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.75)))
                    .foregroundStyle(color)
                    .position(x: ((xs.min() ?? 0) + (xs.max() ?? 0)) / 2, y: (ys.max() ?? 0) - 12)
            }
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
        .contentShape(Path { p in
            guard let first = pts.first else { return }
            p.move(to: first)
            for pt in pts.dropFirst() { p.addLine(to: pt) }
            p.closeSubpath()
        })
    }
}
