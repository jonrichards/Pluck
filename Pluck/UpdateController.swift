import Combine
import Foundation
import Sparkle

@MainActor
final class UpdateController: NSObject, ObservableObject, SPUUpdaterDelegate {
    @Published private(set) var canCheckForUpdates = false

    private weak var audioManager: AudioEngineManager?
    private var updaterController: SPUStandardUpdaterController?
    private var cancellable: AnyCancellable?

    init(audioManager: AudioEngineManager?) {
        self.audioManager = audioManager
        super.init()

        // Skip starting Sparkle if SUPublicEDKey is not configured yet (e.g. fresh fork/local dev).
        let publicKey = (Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let hasValidKey = !publicKey.isEmpty && !publicKey.hasPrefix("REPLACE_")

        let controller = SPUStandardUpdaterController(
            startingUpdater: hasValidKey,
            updaterDelegate: self,
            userDriverDelegate: nil
        )
        self.updaterController = controller

        if hasValidKey {
            self.cancellable = controller.updater
                .publisher(for: \.canCheckForUpdates)
                .receive(on: RunLoop.main)
                .sink { [weak self] canCheck in
                    self?.canCheckForUpdates = canCheck
                }
        }
    }

    func checkForUpdates() {
        updaterController?.checkForUpdates(nil)
    }

    func updaterWillRelaunchApplication(_ updater: SPUUpdater) {
        audioManager?.savePluginState()
        audioManager?.stopEngineSynchronouslyForTermination()
    }
}
