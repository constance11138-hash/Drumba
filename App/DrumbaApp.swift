import SwiftUI

@main
struct DrumbaApp: App {
    @StateObject private var host = StandaloneAudioHost()

    var body: some Scene {
        WindowGroup {
            ContentView(audio: host.audio)
        }
    }
}