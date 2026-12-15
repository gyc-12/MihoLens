import Foundation

enum SystemFeedbackKind {
    case error
    case warning
    case success
}

struct SystemFeedbackState: Equatable {
    let message: String
    let kind: SystemFeedbackKind
    let symbol: String
}

enum GeoUpdateActionState: Equatable {
    case ready
    case updating
    case succeeded
    case failed

    var titleKey: String {
        switch self {
        case .ready:
            "ui.action.check_geo_update"
        case .updating:
            "ui.action.geo_updating"
        case .succeeded:
            "ui.action.geo_updated"
        case .failed:
            "ui.action.geo_update_failed"
        }
    }

    var isFeedback: Bool {
        self == .succeeded || self == .failed
    }
}

@MainActor
enum SystemTabViewModel {
    static func maintenanceActionEnabled(session: AppViewModel) -> Bool {
        session.isRuntimeRunning
    }

    static func geoUpdateActionState(for state: GeoUpdateState) -> GeoUpdateActionState {
        switch state {
        case .idle:
            .ready
        case .updating:
            .updating
        case .succeeded:
            .succeeded
        case .failed:
            .failed
        }
    }

    static func feedbackState(session: AppViewModel) -> SystemFeedbackState? {
        // The last-listener warning belongs beside the edited ports, not above the fold.
        if session.settingsFailure != .lastProxyPort, let error = session.settingsErrorMessage.trimmedNonEmpty {
            return SystemFeedbackState(
                message: error,
                kind: .error,
                symbol: "exclamationmark.triangle.fill")
        }

        if let launchError = session.launchAtLoginErrorMessage.trimmedNonEmpty {
            return SystemFeedbackState(
                message: launchError,
                kind: .warning,
                symbol: "exclamationmark.circle.fill")
        }

        if let saved = session.settingsSavedMessage.trimmedNonEmpty {
            return SystemFeedbackState(
                message: saved,
                kind: .success,
                symbol: "checkmark.circle.fill")
        }

        return nil
    }
}
