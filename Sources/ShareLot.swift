import SwiftUI
import UIKit

struct SharedPicture: Identifiable {
    let id = UUID()
    let image: UIImage
}

/// The iPhone share sheet
struct ActivitySheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// A picture of the lot to send: its name, total, card count and its best cards
struct LotSharePicture: View {
    let name: String
    let total: Double
    let count: Int
    let flaggedCount: Int
    let flaggedValue: Double
    let flagAt: Double
    let top: [(UIImage?, String, Double)]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name).font(.system(size: 18, weight: .bold)).lineLimit(1)
                    Text("\(count) cards").font(.system(size: 13)).foregroundStyle(Theme.soft)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 0) {
                    Text("Lot value").font(.system(size: 11)).foregroundStyle(Theme.soft)
                    Text(money(total)).font(.system(size: 28, weight: .heavy)).foregroundStyle(Theme.value)
                }
            }
            if flaggedCount > 0 {
                Text("\(flaggedCount) \(flaggedCount == 1 ? "card" : "cards") worth \(money(flagAt, cents: false))+ = \(money(flaggedValue))")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Theme.gold)
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10), count: 3), spacing: 10) {
                ForEach(Array(top.enumerated()), id: \.offset) { _, item in
                    VStack(spacing: 4) {
                        Group {
                            if let img = item.0 {
                                Image(uiImage: img).resizable().scaledToFill()
                            } else {
                                Rectangle().fill(Theme.panel)
                            }
                        }
                        .frame(width: 100, height: 140)
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        Text(item.1).font(.system(size: 10, weight: .semibold)).lineLimit(1)
                        Text(money(item.2)).font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.value)
                    }
                }
            }
            HStack(spacing: 5) {
                Image(systemName: "viewfinder")
                Text("Scanned with Lot Scanner · TCGplayer market prices")
            }
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Theme.soft)
        }
        .foregroundStyle(Color.white)
        .padding(20)
        .frame(width: 360)
        .background(LinearGradient(colors: [Theme.bgTop, Theme.bg], startPoint: .top, endPoint: .bottom))
    }

    @MainActor
    static func render(lot: LotStore, flagAt: Double) -> UIImage? {
        let flagged = lot.cards.filter { lot.value($0) >= flagAt }
        let best = lot.cards.sorted { lot.value($0) > lot.value($1) }.prefix(6)
        let top: [(UIImage?, String, Double)] = best.map { c in
            (UIImage(contentsOfFile: LotStore.cropURL(c.id).path), lot.info(c)?.name ?? c.read.name, lot.value(c))
        }
        let view = LotSharePicture(name: lot.current.name, total: lot.total, count: lot.cards.count,
                                   flaggedCount: flagged.count, flaggedValue: flagged.reduce(0) { $0 + lot.value($1) },
                                   flagAt: flagAt, top: top)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 3
        return renderer.uiImage
    }
}

/// Every saved lot: open, rename, delete, or start a new one
struct LotsView: View {
    @EnvironmentObject var lot: LotStore
    @Environment(\.dismiss) private var dismiss
    @State private var renaming: LotSummary?
    @State private var newName = ""
    @State private var deleting: LotSummary?

    var body: some View {
        List {
            Section {
                Button {
                    lot.newLot()
                    dismiss()
                } label: {
                    Label("Start a new lot", systemImage: "plus.circle.fill").font(.system(size: 16, weight: .semibold))
                }
                .listRowBackground(Theme.panel)
            }
            Section {
                ForEach(lot.lots) { item in
                    Button {
                        lot.open(item.id)
                        dismiss()
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                HStack(spacing: 6) {
                                    Text(item.name).font(.system(size: 16, weight: .semibold)).foregroundStyle(Color.white)
                                    if item.id == lot.current.id { Tag(text: "Open", color: Theme.accent) }
                                }
                                Text("\(item.cards) cards · \(item.created.formatted(date: .abbreviated, time: .omitted))")
                                    .font(.system(size: 12)).foregroundStyle(Theme.soft)
                            }
                            Spacer()
                            Text(money(item.id == lot.current.id ? lot.total : item.value))
                                .font(.system(size: 16, weight: .bold)).foregroundStyle(Theme.value)
                        }
                    }
                    .swipeActions {
                        Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
                        Button {
                            newName = item.name
                            renaming = item
                        } label: { Label("Rename", systemImage: "pencil") }
                        .tint(Theme.accent)
                    }
                    .listRowBackground(Theme.panel)
                }
            } footer: {
                Text("Swipe left on a lot to rename or delete it.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Your lots")
        .alert("Rename lot", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Save") { if let r = renaming { lot.rename(r.id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Delete \(deleting?.name ?? "this lot")? Its cards and photos are deleted too.",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) { if let d = deleting { lot.delete(d.id) } }
        }
    }
}
