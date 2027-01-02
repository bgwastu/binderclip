import AppKit
import SwiftUI

final class SettingsWindowModel: ObservableObject {
    @Published var allowPhoneTabs: Bool = false
    @Published var showSafariAccessibility: Bool = false
    @Published var useSafariAccessibility: Bool = false
    @Published var launchAtLogin: Bool = false
    @Published var cleanLinksEnabled: Bool = false
    @Published var stripImageMetadataEnabled: Bool = false
    @Published var autoClearSecretsEnabled: Bool = false
    @Published var debugBluetoothEnabled: Bool = false
}

struct SettingsWindowCallbacks {
    var onToggleAllowPhoneTabs: (Bool) -> Void
    var onToggleSafariAccessibility: (Bool) -> Void
    var onToggleLaunchAtLogin: (Bool) -> Void
    var onToggleCleanLinks: (Bool) -> Void
    var onToggleStripImageMetadata: (Bool) -> Void
    var onToggleAutoClearSecrets: (Bool) -> Void
    var onOpenLogs: () -> Void
    var onCheckUpdates: () -> Void
    var onShowDebugClipboard: () -> Void
    var onToggleDebugBluetooth: (Bool) -> Void
}

private struct BinderClipSettingsView: View {
    @ObservedObject var model: SettingsWindowModel
    let isDebug: Bool
    let versionText: String
    let callbacks: SettingsWindowCallbacks

    var body: some View {
        Form {
            Section {
                Toggle(
                    L10n.tr("allow_devices_to_open_tabs"),
                    isOn: Binding(
                        get: { model.allowPhoneTabs },
                        set: { callbacks.onToggleAllowPhoneTabs($0) }
                    )
                )
                if model.showSafariAccessibility {
                    Toggle(
                        L10n.tr("allow_safari_accessibility"),
                        isOn: Binding(
                            get: { model.useSafariAccessibility },
                            set: { callbacks.onToggleSafariAccessibility($0) }
                        )
                    )
                }
                if !isDebug {
                    Toggle(
                        L10n.tr("launch_at_login"),
                        isOn: Binding(
                            get: { model.launchAtLogin },
                            set: { callbacks.onToggleLaunchAtLogin($0) }
                        )
                    )
                }
            }

            Section(L10n.tr("settings_clipboard_section")) {
                Toggle(
                    L10n.tr("settings_clean_links"),
                    isOn: Binding(
                        get: { model.cleanLinksEnabled },
                        set: { callbacks.onToggleCleanLinks($0) }
                    )
                )
                Toggle(
                    L10n.tr("settings_strip_image_metadata"),
                    isOn: Binding(
                        get: { model.stripImageMetadataEnabled },
                        set: { callbacks.onToggleStripImageMetadata($0) }
                    )
                )
                Toggle(
                    L10n.tr("settings_auto_clear_secrets"),
                    isOn: Binding(
                        get: { model.autoClearSecretsEnabled },
                        set: { callbacks.onToggleAutoClearSecrets($0) }
                    )
                )
            }

            if isDebug {
                Section(L10n.tr("settings_debug_section")) {
                    Button(L10n.tr("debug_clip_menu"), action: callbacks.onShowDebugClipboard)
                    Toggle(
                        L10n.tr("debug_bt_menu"),
                        isOn: Binding(
                            get: { model.debugBluetoothEnabled },
                            set: { callbacks.onToggleDebugBluetooth($0) }
                        )
                    )
                }
            }

            Section(L10n.tr("about_app")) {
                LabeledContent(L10n.tr("settings_version_label"), value: versionText)
                HStack(spacing: 8) {
                    Button(L10n.tr("diagnostic_logs"), action: callbacks.onOpenLogs)
                    if !isDebug {
                        Button(L10n.tr("check_for_updates"), action: callbacks.onCheckUpdates)
                    }
                    Spacer()
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}

final class SettingsWindowController {
    let model = SettingsWindowModel()
    private var window: NSWindow?

    func show(callbacks: SettingsWindowCallbacks) {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let view = BinderClipSettingsView(
            model: model,
            isDebug: AppProfile.current.isDebug,
            versionText: "\(AppProfile.current.displayName) \(version)",
            callbacks: callbacks
        )
        if let window, let hosting = window.contentView as? NSHostingView<BinderClipSettingsView> {
            hosting.rootView = view
        } else {
            let hosting = NSHostingView(rootView: view)
            let created = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 420, height: 240),
                styleMask: [.titled, .closable],
                backing: .buffered,
                defer: false
            )
            created.title = L10n.tr("menu_settings")
            created.isReleasedWhenClosed = false
            created.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
            created.contentView = hosting
            created.center()
            window = created
        }
        if let window {
            window.contentView?.layoutSubtreeIfNeeded()
            if let size = window.contentView?.fittingSize {
                window.setContentSize(size)
            }
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
        }
    }
}
