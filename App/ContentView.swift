import SwiftUI

struct ContentView: View {
    @StateObject private var audio = AudioEngine()

    private let columns = [
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14),
        GridItem(.flexible(), spacing: 14)
    ]

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Text("Drumba")
                    .font(.largeTitle)
                    .bold()
                Spacer()
                Text(audio.isReady ? "Engine Ready (8 CH)" : "Starting...")
                    .font(.subheadline)
                    .foregroundColor(audio.isReady ? .green : .orange)
            }
            .padding(.horizontal)

            if let error = audio.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
                    .padding(.horizontal)
            }

            LazyVGrid(columns: columns, spacing: 14) {
                ForEach(audio.channels) { channel in
                    let isActive = audio.activePads.contains(channel.id)
                    Button(action: {
                        audio.triggerPad(channel.id)
                    }) {
                        VStack(spacing: 8) {
                            Text("CH \(channel.id + 1)")
                                .font(.caption2)
                                .opacity(0.8)
                            Text(channel.name)
                                .font(.headline)
                                .bold()
                        }
                        .frame(maxWidth: .infinity, minHeight: 130)
                        .background(Color(hex: channel.colorHex).opacity(isActive ? 1.0 : 0.72))
                        .foregroundColor(.white)
                        .cornerRadius(14)
                        .scaleEffect(isActive ? 0.96 : 1.0)
                        .animation(.easeOut(duration: 0.06), value: isActive)
                    }
                }
            }
            .padding(.horizontal)

            Spacer()
        }
        .padding(.top, 24)
        .background(Color.black.opacity(0.95).ignoresSafeArea())
    }
}

extension Color {
    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255.0
        let g = Double((int >> 8) & 0xFF) / 255.0
        let b = Double(int & 0xFF) / 255.0
        self.init(red: r, green: g, blue: b)
    }
}