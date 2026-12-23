import AppKit
import Foundation
import ProxLockCore
import ProxLockUI

@MainActor
final class StatusBarController: NSObject, NSPopoverDelegate {
    private let coordinator: ProxLockCoordinator
    private let statusItem: NSStatusItem
    private let popover: NSPopover
    private let popoverVC: PopoverViewController
    private var lastIconName: String = ""

    init(coordinator: ProxLockCoordinator) {
        self.coordinator = coordinator
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        self.popover = NSPopover()
        self.popoverVC = PopoverViewController(coordinator: coordinator)
        super.init()

        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = popoverVC
        popover.delegate = self

        popoverVC.onPreferredContentSizeChanged = { [weak self] size in
            self?.popover.contentSize = size
        }
        popoverVC.onSettingsExpandedChanged = { [weak self] expanded in
            guard let self, self.popover.isShown else { return }
            self.coordinator.setPickerVisible(expanded)
        }

        if let button = statusItem.button {
            button.target = self
            button.action = #selector(togglePopover(_:))
            button.toolTip = "ProxLock"
        }

        coordinator.onSnapshotUpdated = { [weak self] snapshot in
            self?.handleSnapshotUpdate(snapshot)
        }
        coordinator.onDiscoveredDevicesUpdated = { [weak self] devices in
            guard let self, self.popover.isShown else { return }
            self.popoverVC.renderDiscoveredDevices(devices, snapshot: self.coordinator.snapshot)
        }
        coordinator.onUpdateStateChanged = { [weak self] _ in
            guard let self, self.popover.isShown else { return }
            self.popoverVC.render(snapshot: self.coordinator.snapshot)
        }
        coordinator.onPairingStateChanged = { [weak self] _ in
            guard let self, self.popover.isShown else { return }
            self.popoverVC.render(snapshot: self.coordinator.snapshot)
            self.popoverVC.renderDiscoveredDevices(self.coordinator.discoveredDevices, snapshot: self.coordinator.snapshot)
        }

        handleSnapshotUpdate(coordinator.snapshot)
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        if popover.isShown {
            popover.performClose(sender)
            return
        }
        guard let button = statusItem.button else { return }
        _ = popoverVC.view // loading it decides whether Settings starts expanded
        coordinator.setPopoverOpen(true)
        coordinator.setPickerVisible(popoverVC.isSettingsExpanded)
        popoverVC.render(snapshot: coordinator.snapshot)
        popoverVC.renderDiscoveredDevices(coordinator.discoveredDevices, snapshot: coordinator.snapshot)
        popover.contentSize = popoverVC.updatePreferredContentSize()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    func popoverDidClose(_ notification: Notification) {
        popoverVC.finishThresholdDrag()
        coordinator.setPickerVisible(false)
        coordinator.setPopoverOpen(false)
    }

    private func handleSnapshotUpdate(_ snapshot: ProxLockSnapshot) {
        updateStatusIcon(for: snapshot)
        if popover.isShown {
            popoverVC.render(snapshot: snapshot)
        }
    }

    private func updateStatusIcon(for snapshot: ProxLockSnapshot) {
        let symbolName: String
        if snapshot.bluetoothState == .poweredOff || snapshot.bluetoothState == .unauthorized {
            symbolName = "lock.slash"
        } else {
            switch snapshot.state {
            case .unconfigured:
                symbolName = "lock.slash"
            case .paused:
                symbolName = "pause.circle"
            case .presentUnlocked:
                symbolName = "lock.open.fill"
            case .scanning:
                symbolName = "dot.radiowaves.left.and.right"
            case .awayGrace:
                symbolName = "lock.badge.clock"
            case .lockedByProxLock, .lockedManually, .unlocking, .unlockCooldown:
                symbolName = "lock.fill"
            }
        }

        guard symbolName != lastIconName else { return }
        lastIconName = symbolName

        guard let button = statusItem.button else { return }
        let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "ProxLock")
            ?? NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "ProxLock")
        image?.isTemplate = true
        button.image = image
    }
}
