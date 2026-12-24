import SwiftUI

struct ContentView: View {
    @StateObject private var audio = AudioEngine()

    var body: some View {
        VStack(spacing: 24) {
            Text("Drumba")
                .font(.largeTitle)
                .bold()

            Text(audio.isReady ? "Audio Engine Ready" : "Starting Audio...")
                .font(.subheadline)
                .foregroundColor(audio.isReady ? .green : .orange)

            if let error = audio.lastError {
                Text(error)
                    .font(.caption)
                    .foregroundColor(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
            }

            Button(action: {
                audio.triggerKick()
            }) {
                Text("TRIGGER KICK")
                    .font(.headline)
                    .frame(width: 220, height: 120)
                    .background(Color.blue)
                    .foregroundColor(.white)
                    .cornerRadius(16)
            }
        }
        .padding()
    }
}