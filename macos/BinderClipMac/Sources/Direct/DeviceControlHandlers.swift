import AppKit
import CoreLocation
import CoreWLAN

extension AppDelegate {
    func receiveHotspotProfile(_ value: String, peer: String) {
        guard peers.contains(where: { $0.id == peer && $0.platform == "Android" }) else { return }
        if ["off", "locked", "failed"].contains(value) {
            if hotspot.peerID == peer { hotspot.disable() }
            hotspot.credentials.remove(peer: peer)
            if value == "failed" { hotspotFailed() }
        } else {
            guard let profile = HotspotProfile(value) else { return }
            guard hotspot.credentials.save(profile.password, peer: peer, network: profile.network) else {
                if hotspot.peerID == peer { hotspot.disable() }
                hotspot.credentials.remove(peer: peer)
                scheduleStateRefresh()
                hotspotFailed()
                return
            }
            if hotspot.peerID != peer || hotspot.rememberedNetwork(for: peer) != profile.network {
                if let old = hotspot.peerID, old != peer {
                    hotspot.credentials.remove(peer: old)
                }
                hotspot.select(peer: peer, network: profile.network)
                hotspot.update(peers: peers)
            }
        }
        scheduleStateRefresh()
    }

    func receiveControl(peer: String, type: String, value: String) {
        guard !waitingForUserWake else { return }
        if type == "ring_state" {
            if value == "ready" {
                if ringSupported.insert(peer).inserted { scheduleStateRefresh() }
            } else if ringPhone?.peer == peer { ringPhone?.receive(value) }
        } else if type == "lock_query" || type == "lock_request" {
            guard peers.contains(where: { $0.id == peer && $0.connected }) else { return }
            macLock.handle(id: value, request: type == "lock_request") { [weak self] result in
                self?.transport.sendDeviceControl("lock_state", value: result, to: peer)
            }
        } else if type == "hotspot_profile" {
            receiveHotspotProfile(value, peer: peer)
        } else if type == "device_status", let state = DeviceStatus(wire: value) {
            let previous = phoneStatus.updateValue(state, forKey: peer)
            if previous != state {
                scheduleStateRefresh()
                if isStatusMenuOpen {
                    for item in statusMenu.items where item.representedObject as? String == peer {
                        if let row = item.submenu?.items.first,
                           let device = peers.first(where: { $0.id == peer }) {
                            configureStatus(row, state)
                            row.isHidden = false
                            item.submenu?.items.dropFirst().first?.title = connectionStatus(for: device).text
                        }
                    }
                }
            }
            connectivity.refresh()
            sendMacStatus(to: peer)
        }
    }

    private func hotspotFailed() {
        ToastHUD.shared.show(message: L10n.tr("hotspot_failed"), icon: "wifi.exclamationmark")
    }

    func lockChanged() {
        guard !waitingForUserWake, let phone = peers.first, phone.connected else { return }
        transport.sendDeviceControl("lock_changed", to: phone.id)
    }

    @objc func ringSelectedPhone(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String else { return }
        runAfterMenuCloses { [weak self] in
            guard let self, self.ringSupported.contains(id),
                  let phone = self.peers.first(where: { $0.id == id && $0.connected }) else { return }
            if let existing = self.ringPhone { existing.show(); return }
            let dialog = RingPhone(peer: id, name: phone.name) { [weak self] type, value in
                guard let self, !self.waitingForUserWake,
                      self.peers.contains(where: { $0.id == id && $0.connected }) else { return }
                self.transport.sendDeviceControl(type, value: value, to: id)
            }
            dialog.dismissed = { [weak self] in self?.ringPhone = nil }
            self.ringPhone = dialog
            dialog.show()
        }
    }
}

extension AppDelegate: CLLocationManagerDelegate {
    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        scheduleStateRefresh()
        sendMacStatus()
    }

    func sendMacStatus(to peer: String? = nil) {
        guard !waitingForUserWake, let phone = peers.first, phone.connected,
              peer == nil || phone.id == peer else { return }
        let network = connectivity.network
        if network == "wifi", !requestedWiFiAccess, locationAccess.authorizationStatus == .notDetermined {
            requestedWiFiAccess = true
            locationAccess.requestWhenInUseAuthorization()
        }
        let authorized = locationAccess.authorizationStatus == .authorizedAlways
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let name = network == "wifi" && authorized ? CWWiFiClient.shared().interface()?.ssid() : nil
            let value = DeviceStatus.macWire(network: network, ssid: name)
            DispatchQueue.main.async {
                guard let self, !self.waitingForUserWake, self.connectivity.network == network,
                      self.peers.first?.id == phone.id else { return }
                self.transport.sendDeviceControl("device_status", value: value, to: phone.id)
            }
        }
    }
}
