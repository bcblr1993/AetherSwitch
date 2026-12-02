import AppKit
import Combine
import ServiceManagement

enum LoginItemStatus: String {
    case disabled, enabled, requiresApproval, unavailable

    var isEnabled: Bool { self == .enabled }

    init(systemStatus: SMAppService.Status) {
        switch systemStatus {
        // A fresh main app on macOS 27 returns notFound until its first registration.
        // Unlike a missing helper bundle, the main app can register itself from this state.
        case .notRegistered, .notFound: self = .disabled
        case .enabled: self = .enabled
        case .requiresApproval: self = .requiresApproval
        @unknown default: self = .unavailable
        }
    }
}

@MainActor
protocol LoginItemService {
    var status: LoginItemStatus { get }
    func register() throws
    func unregister() throws
}

@MainActor
private struct SystemLoginItemService: LoginItemService {
    var status: LoginItemStatus {
        guard Bundle.main.bundleIdentifier == UpdateManager.bundleIdentifier else { return .unavailable }
        return LoginItemStatus(systemStatus: SMAppService.mainApp.status)
    }
    func register() throws { try SMAppService.mainApp.register() }
    func unregister() throws { try SMAppService.mainApp.unregister() }
}

/// Always read the system registration; a saved preference cannot prove a login item is enabled.
@MainActor
final class LoginItemManager: ObservableObject {
    static let shared = LoginItemManager(service: SystemLoginItemService())
    struct Snapshot: Equatable {
        var status: LoginItemStatus
        var error: String?
        var message: String? {
            if let error { return error }
            switch status {
            case .requiresApproval: return L10n.string("login_item.requires_approval")
            case .unavailable: return L10n.string("login_item.unavailable")
            default: return nil
            }
        }
    }
    @Published private(set) var snapshot: Snapshot
    private let service: any LoginItemService

    init(service: any LoginItemService) {
        self.service = service
        snapshot = Snapshot(status: service.status)
    }

    func refresh() { snapshot = Snapshot(status: service.status) }

    func setEnabled(_ enabled: Bool) {
        let status = service.status
        guard status != .unavailable else { refresh(); return }
        guard enabled ? status != .enabled : status != .disabled else { refresh(); return }
        do {
            if enabled { try service.register() }
            else { try service.unregister() }
            snapshot = Snapshot(status: service.status)
        } catch {
            let verb = L10n.string(enabled ? "login_item.action.enable" : "login_item.action.disable")
            snapshot = Snapshot(status: service.status, error: L10n.format("login_item.error_format", verb, error.localizedDescription))
        }
    }

    func openSystemSettings() { SMAppService.openSystemSettingsLoginItems() }
}
