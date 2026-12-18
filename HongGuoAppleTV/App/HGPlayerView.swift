import SwiftUI
import AVKit
import AVFoundation

struct HGPlayerSession: Identifiable {
    let id = UUID().uuidString
    let player: AVPlayer
    let series: HGSeries
    let episodes: [HGEpisode]
    let index: Int
    let quality: String
}

/// AVPlayerViewController gives us the native tvOS transport bar, Siri Remote
/// scrubbing, audio/subtitle menus and picture-in-picture behaviour for free.
struct HGPlayerView: UIViewControllerRepresentable {
    let session: HGPlayerSession
    @EnvironmentObject var store: HGStore

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.player = session.player
        vc.showsPlaybackControls = true
        context.coordinator.observe(session.player.currentItem)
        session.player.play()
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {
        guard vc.player !== session.player else { return }
        vc.player = session.player
        context.coordinator.observe(session.player.currentItem)
        session.player.play()
    }

    static func dismantleUIViewController(_ vc: AVPlayerViewController, coordinator: Coordinator) {
        vc.player?.pause()
        coordinator.stop()
    }

    final class Coordinator: NSObject {
        let store: HGStore
        private var token: NSObjectProtocol?

        init(store: HGStore) { self.store = store }

        func observe(_ item: AVPlayerItem?) {
            stop()
            guard let item else { return }
            token = NotificationCenter.default.addObserver(
                forName: .AVPlayerItemDidPlayToEndTime,
                object: item, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                Task { await self.store.playNext() }
            }
        }

        func stop() {
            if let token { NotificationCenter.default.removeObserver(token) }
            token = nil
        }
    }
}
