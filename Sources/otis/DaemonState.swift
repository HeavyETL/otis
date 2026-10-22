/// What the daemon is doing right now. The controller owns
/// the single source of truth; setting it pushes to both the
/// menu bar and the overlay from one place.
enum DaemonState: Equatable {
    enum Permission: Equatable {
        case microphone
        case accessibility
    }

    case idle
    case recording
    case transcribing
    case loadingModel(String)
    case downloading(
        String, file: String, done: Int64, total: Int64,
        stage: ModelDownloadStage
    )
    case downloadFailed(String)
    case permissionLost(Permission)
}
