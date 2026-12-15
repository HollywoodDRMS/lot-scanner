import SwiftUI

enum Theme {
    static let bg = Color(hex: 0x0d1214)
    static let bgTop = Color(hex: 0x1b2a33)
    static let panel = Color(hex: 0x172127)
    static let line = Color(hex: 0x26343c)
    static let soft = Color(hex: 0x98a9b2)
    static let accent = Color(hex: 0x4fb3ff)
    static let value = Color(hex: 0x46d98a)
    static let gold = Color(hex: 0xf0b93a)
    static let warn = Color(hex: 0xf2a33a)
    static let bad = Color(hex: 0xef5b5b)
}

extension Color {
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xff) / 255,
                  green: Double((hex >> 8) & 0xff) / 255,
                  blue: Double(hex & 0xff) / 255)
    }
}

struct AppBackground: View {
    var body: some View {
        RadialGradient(colors: [Theme.bgTop, Theme.bg], center: .top, startRadius: 0, endRadius: 700)
            .ignoresSafeArea()
    }
}

func money(_ value: Double, cents: Bool = true) -> String {
    let f = NumberFormatter()
    f.numberStyle = .currency
    f.locale = Locale(identifier: "en_US")
    f.minimumFractionDigits = cents ? 2 : 0
    f.maximumFractionDigits = cents ? 2 : 0
    return f.string(from: NSNumber(value: value)) ?? "$\(value)"
}

/// A picture from the internet, kept in memory once loaded
struct WebImage: View {
    let urls: [URL]
    @State private var image: UIImage?

    var body: some View {
        Group {
            if let image {
                Image(uiImage: image).resizable().scaledToFit()
            } else {
                RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.06))
                    .overlay(ProgressView().tint(Theme.soft))
            }
        }
        .task(id: urls.first) { await load() }
    }

    private func load() async {
        for url in urls {
            if let hit = WebImage.cache.object(forKey: url as NSURL) { image = hit; return }
            var request = URLRequest(url: url)
            request.timeoutInterval = 20
            if let (data, response) = try? await URLSession.shared.data(for: request),
               (response as? HTTPURLResponse)?.statusCode == 200, let img = UIImage(data: data) {
                WebImage.cache.setObject(img, forKey: url as NSURL)
                image = img
                return
            }
        }
    }

    static let cache: NSCache<NSURL, UIImage> = {
        let c = NSCache<NSURL, UIImage>()
        c.countLimit = 300
        return c
    }()
}
