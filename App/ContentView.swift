import SwiftUI

struct ContentView: View {
    @State private var selectedLane: Int = 0
    @State private var selectedStash: String = "Main"
    let stashSlots = ["Main", "A", "B", "C"]

    var body: some View {
        VStack(spacing: 24) {
            Text("DRUMBA")
                .font(.largeTitle.bold())
                .tracking(4)

            Text("Lane \(selectedLane + 1)  •  Active Slot: \(selectedStash)")
                .font(.headline)
                .foregroundStyle(.secondary)

            // Stash A / B / C selector
            HStack(spacing: 12) {
                ForEach(stashSlots, id: \.self) { slot in
                    Button(slot) {
                        selectedStash = slot
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(selectedStash == slot ? .orange : .gray.opacity(0.35))
                }
            }

            // 8 Lane Pads
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                ForEach(0..<8, id: \.self) { index in
                    Button {
                        selectedLane = index
                    } label: {
                        Text("LANE \(index + 1)")
                            .font(.headline)
                            .frame(maxWidth: .infinity, minHeight: 80)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(selectedLane == index ? .blue : .secondary.opacity(0.25))
                }
            }
            .padding(.horizontal, 32)
        }
        .padding()
        .preferredColorScheme(.dark)
    }
}