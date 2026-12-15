import SwiftUI
import PhotosUI

struct HomeView: View {
    @EnvironmentObject var lot: LotStore
    @ObservedObject private var prices = PriceList.shared
    @AppStorage("flagAt") private var flagAt: Double = 5
    @State private var filter = Filter.all
    @State private var picked: LotCard?
    @State private var showCamera = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var confirmStartOver = false

    enum Filter: String, CaseIterable {
        case all = "All"
        case flagged = "Worth pulling"
        case check = "Check"
    }

    static let flagChoices: [Double] = [1, 2, 3, 5, 10, 20, 50, 100]

    private var sorted: [LotCard] {
        let list = lot.cards.sorted { lot.value($0) > lot.value($1) }
        switch filter {
        case .all: return list
        case .flagged: return list.filter { lot.value($0) >= flagAt }
        case .check: return list.filter { $0.confidence != .sure }
        }
    }

    private var flagged: [LotCard] { lot.cards.filter { lot.value($0) >= flagAt } }
    private var toCheck: Int { lot.cards.filter { $0.confidence != .sure }.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    summary
                    scanButtons
                    if let working = lot.working {
                        HStack(spacing: 10) {
                            ProgressView().tint(Theme.accent)
                            Text(working).font(.system(size: 15, weight: .medium))
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
                    }
                    if lot.cards.isEmpty && lot.working == nil {
                        EmptyLot()
                    } else {
                        Picker("Show", selection: $filter) {
                            ForEach(Filter.allCases, id: \.self) { f in
                                Text(f == .check && toCheck > 0 ? "Check (\(toCheck))" : f.rawValue).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
                        LazyVStack(spacing: 8) {
                            ForEach(sorted) { card in
                                LotRow(card: card, flagAt: flagAt)
                                    .contentShape(Rectangle())
                                    .onTapGesture { picked = card }
                            }
                        }
                        if sorted.isEmpty {
                            Text(filter == .flagged ? "No cards worth \(money(flagAt, cents: false)) or more yet." : "Nothing to check.")
                                .foregroundStyle(Theme.soft)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 20)
                        }
                    }
                    footer
                }
                .padding(16)
            }
            .background(AppBackground())
            .navigationTitle("Lot Scanner")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { showPhotos = true } label: { Label("Your photos (\(lot.photos.count))", systemImage: "photo.stack") }
                        Button(role: .destructive) { confirmStartOver = true } label: {
                            Label("Start a new lot", systemImage: "trash")
                        }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .navigationDestination(isPresented: $showPhotos) { PhotoListView() }
            .confirmationDialog("Start a new lot? This clears every card and photo in this one.",
                                isPresented: $confirmStartOver, titleVisibility: .visible) {
                Button("Clear and start over", role: .destructive) { lot.startOver() }
            }
            .sheet(item: $picked) { card in
                CardDetailView(cardID: card.id)
                    .environmentObject(lot)
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker { image in
                    Task { await lot.add([image]) }
                }
                .ignoresSafeArea()
            }
            .onChange(of: photoItems) { items in
                guard !items.isEmpty else { return }
                Task {
                    var images: [UIImage] = []
                    for item in items {
                        if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                            images.append(img)
                        }
                    }
                    photoItems = []
                    await lot.add(images)
                }
            }
            .task(id: lot.working == nil && !lot.cards.isEmpty) { autoOpenIfAsked() }
        }
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lot value")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.soft)
            Text(money(lot.total))
                .font(.system(size: 44, weight: .heavy))
                .monospacedDigit()
                .foregroundStyle(Theme.value)
                .minimumScaleFactor(0.5)
                .lineLimit(1)
            HStack(spacing: 8) {
                Text("\(lot.cards.count) \(lot.cards.count == 1 ? "card" : "cards")")
                Text("·")
                Menu {
                    ForEach(HomeView.flagChoices, id: \.self) { v in
                        Button {
                            flagAt = v
                        } label: {
                            if v == flagAt { Label("\(money(v, cents: false)) or more", systemImage: "checkmark") }
                            else { Text("\(money(v, cents: false)) or more") }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "flag.fill")
                        Text("\(flagged.count) worth \(money(flagAt, cents: false))+")
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(Theme.gold)
                }
            }
            .font(.system(size: 15, weight: .semibold))
            if !flagged.isEmpty {
                Text("Pull these out: \(money(flagged.reduce(0) { $0 + lot.value($1) })) of the lot is in \(flagged.count) \(flagged.count == 1 ? "card" : "cards").")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.soft)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line, lineWidth: 1))
    }

    private var scanButtons: some View {
        HStack(spacing: 10) {
            Button {
                showCamera = true
            } label: {
                Label("Take a photo", systemImage: "camera.fill")
                    .font(.system(size: 16, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Color.black)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.accent))
            }
            .disabled(!CameraPicker.available || lot.working != nil)
            .opacity(CameraPicker.available ? 1 : 0.4)
            PhotosPicker(selection: $photoItems, maxSelectionCount: 20, matching: .images) {
                Label("Choose photos", systemImage: "photo.on.rectangle")
                    .font(.system(size: 16, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .foregroundStyle(Color.white)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
                    .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.6), lineWidth: 1))
            }
            .disabled(lot.working != nil)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if prices.ready {
                Text("Prices: TCGplayer market price, updated \(prices.updated). \(prices.count.formatted()) cards.")
            } else {
                Text("Loading prices…")
            }
            Text("Prices are what each card sells for near mint. Damaged cards sell for less.")
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.soft.opacity(0.8))
        .padding(.top, 8)
    }

    /// Screenshot step only: open a card or a photo by itself
    private func autoOpenIfAsked() {
        guard lot.working == nil, !lot.cards.isEmpty else { return }
        let d = UserDefaults.standard
        if d.bool(forKey: "autoDetail"), picked == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { picked = sorted.first }
        } else if d.bool(forKey: "autoPhoto"), !showPhotos {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { showPhotos = true }
        }
    }
}

private struct EmptyLot: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How to scan a lot")
                .font(.system(size: 18, weight: .bold))
            Tip(icon: "square.grid.3x3.fill", text: "Lay cards out on a plain, dark table, face up, with a small gap between them. 9 to 20 cards per photo works best.")
            Tip(icon: "sun.max.fill", text: "Use bright, even light and avoid glare. Take the photo from straight above.")
            Tip(icon: "book.pages.fill", text: "Binder pages work too: photograph one page at a time.")
            Tip(icon: "checkmark.seal.fill", text: "Cards marked Check are ones it wasn't sure about. Tap them to confirm or fix.")
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.panel))
    }

    private struct Tip: View {
        let icon: String
        let text: String
        var body: some View {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 24)
                Text(text).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct LotRow: View {
    @EnvironmentObject var lot: LotStore
    let card: LotCard
    let flagAt: Double

    var body: some View {
        let info = lot.info(card)
        let value = lot.value(card)
        let flag = value >= flagAt
        HStack(spacing: 12) {
            LocalImage(url: LotStore.cropURL(card.id))
                .frame(width: 46, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 4))
            VStack(alignment: .leading, spacing: 3) {
                Text(info?.name ?? (card.read.name.isEmpty ? "Couldn't read this card" : "\"\(card.read.name)\""))
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                if let info {
                    Text("\(info.set.name) · \(info.number)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.soft)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if let p = card.printing, info?.prices.count ?? 0 > 1 { Tag(text: p, color: Theme.accent) }
                    if card.confidence == .check { Tag(text: "Check", color: Theme.warn) }
                    if card.confidence == .none { Tag(text: "Tap to fix", color: Theme.bad) }
                    if flag { Tag(text: "Pull", color: Theme.gold) }
                }
            }
            Spacer(minLength: 4)
            Text(info == nil ? "–" : money(value))
                .font(.system(size: 17, weight: .bold))
                .monospacedDigit()
                .foregroundStyle(flag ? Theme.gold : Color.white)
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(flag ? Theme.gold.opacity(0.1) : Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(flag ? Theme.gold.opacity(0.7) : Theme.line, lineWidth: 1))
    }
}

struct Tag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.15)))
            .lineLimit(1)
    }
}

/// A picture saved on the phone
struct LocalImage: View {
    let url: URL
    var body: some View {
        if let img = UIImage(contentsOfFile: url.path) {
            Image(uiImage: img).resizable().scaledToFill()
        } else {
            Rectangle().fill(Color.white.opacity(0.06))
        }
    }
}

/// The iPhone camera
struct CameraPicker: UIViewControllerRepresentable {
    let onPhoto: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    static var available: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onPhoto(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
