import AVFoundation
import Foundation

actor VoiceAudioSessionCoordinator {
    static let shared = VoiceAudioSessionCoordinator()
    private var activeID: UUID?

    func activate() throws -> UUID {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(
                .playAndRecord,
                mode: .measurement,
                options: [.allowBluetoothHFP, .defaultToSpeaker, .duckOthers]
            )
        } catch {
            try session.setCategory(.record, mode: .measurement, options: [.allowBluetoothHFP])
        }
        try session.setActive(true)
        let id = UUID()
        activeID = id
        return id
    }

    func deactivate(id: UUID) {
        guard activeID == id else { return }
        activeID = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}
