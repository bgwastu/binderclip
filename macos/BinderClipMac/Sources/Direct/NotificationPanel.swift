import AppKit

/// Thin wrapper over the shared native floating panel shell.
final class NotificationPanelController {
    private let controller = FloatingPanelController<NotificationShadeView>(
        title: L10n.tr("notif_menu_title"),
        width: 344,
        minHeight: 168,
        maxHeight: 560
    )

    var isVisible: Bool { controller.isVisible }
    func toggle(anchor: NSStatusBarButton?, view: NotificationShadeView) { controller.toggle(anchor: anchor, view: view) }
    func show(anchor: NSStatusBarButton?, view: NotificationShadeView) { controller.show(anchor: anchor, view: view) }
    func update(view: NotificationShadeView) { controller.update(view: view) }
    func focusKey() { controller.focusKey() }
    func hide() { controller.hide() }
}
