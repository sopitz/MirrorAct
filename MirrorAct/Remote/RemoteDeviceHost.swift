// SPDX-License-Identifier: GPL-3.0-or-later
import AVFoundation
import Foundation

/// The operating system of a device, as the remote API names it
enum RemotePlatform: String {
    case ios, android
}

/// A device that is connected, mirrored or not. Its id is the one its session gets once it is
/// opened (`usb:<capture device id>`, `android:<stable id>`), so a caller can keep using it.
struct RemoteAvailableDevice: Equatable {
    var id: String
    var name: String
    var platform: RemotePlatform
    /// "cable" (iPhone or iPad), "usb" or "wifi" (Android over adb)
    var connection: String
    /// why it cannot be opened right now (USB debugging not allowed, …); nil = it can
    var blocker: String?
}

/// What `DeviceToolbox` needs from the app: the mirrored devices, the connected ones, and the
/// app's own ways of opening and closing them. `AppDeviceHost` is the app itself; the
/// tests hand in a stand-in with sessions of their own.
@MainActor
protocol RemoteDeviceHost: AnyObject {
    /// the sessions of the open mirror windows
    var sessions: [MirrorSession] { get }
    /// the devices on a cable or adb, with a mirror window or without (AirPlay has no such list:
    /// an iPhone appears once it mirrors)
    var connectedDevices: [RemoteAvailableDevice] { get }
    /// how a mirrored device is connected: "cable", "airplay", "usb" or "wifi"
    func connection(of session: MirrorSession) -> String
    /// Starts mirroring the way the app's menu does (a device without a `blocker`) and returns
    /// once the window is open; throws `.notReady` where that would stop at a question to the
    /// user (camera or microphone access), and why it failed where it fails at once (the capture
    /// of a cable device does not start)
    func open(_ device: RemoteAvailableDevice) async throws
    /// Closes the mirror window of this session the way its close button does; nothing if the
    /// window was closed already, also when another window of the device is open by now
    func close(_ session: MirrorSession)
    /// Android: the adb serial the device streams over and what was read from it (its display)
    func androidDevice(of session: MirrorSession) -> (serial: String, info: AndroidDeviceInfo?)?
}

/// The app's devices and windows (`AppModel`)
@MainActor
final class AppDeviceHost: RemoteDeviceHost {
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
    }

    convenience init() {
        self.init(model: .shared)
    }

    var sessions: [MirrorSession] { model.openSessions }

    /// The id of a cable device's session, as `AppModel.openCableDevice` names it
    private static func cableID(_ device: USBDeviceMonitor.Device) -> String { "usb:\(device.id)" }

    var connectedDevices: [RemoteAvailableDevice] {
        var devices: [RemoteAvailableDevice] = []
        for device in model.usb.devices {
            devices.append(RemoteAvailableDevice(id: Self.cableID(device), name: device.name, platform: .ios,
                                                 connection: "cable"))
        }
        // a phone on a cable and over Wi-Fi at once is one device; the cable is named first
        var seen = Set<String>()
        for device in model.android.devices.sorted(by: { !$0.isWireless && $1.isWireless }) {
            let id = AppModel.androidKey(device)
            guard seen.insert(id).inserted else { continue }
            let blocker: String? = switch device.state {
            case .ready: nil
            case .unauthorized: "USB debugging is not allowed yet: unlock the phone and tap Allow in the dialog on it"
            case .offline: "the phone does not answer adb (offline)"
            }
            devices.append(RemoteAvailableDevice(id: id, name: device.name, platform: .android,
                                                 connection: device.isWireless ? "wifi" : "usb", blocker: blocker))
        }
        return devices
    }

    func connection(of session: MirrorSession) -> String {
        switch session.kind {
        case .cable: return "cable"
        case .wireless: return "airplay"
        case .android:
            let serial = model.androidSerial(forSession: session.id)
            let device = serial.flatMap { model.android.device(serial: $0) }
                ?? model.android.devices.first { AppModel.androidKey($0) == session.id }
            return device?.isWireless == true ? "wifi" : "usb"
        }
    }

    func open(_ device: RemoteAvailableDevice) async throws {
        switch device.platform {
        case .ios:
            guard let cable = model.usb.devices.first(where: { Self.cableID($0) == device.id }) else {
                throw RemoteToolError(.notFound, "\(device.name) is no longer connected.")
            }
            // Without camera access the app would ask the user and wait in a dialog
            guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized else {
                throw RemoteToolError(.notReady, """
                    MirrorAct has no camera access: macOS provides the screen of an iPhone or iPad on a \
                    cable like a camera. Open the device once in MirrorAct on the Mac and allow the \
                    access (System Settings → Privacy & Security → Camera).
                    """)
            }
            // The app asks for the microphone too, for the device's sound; macOS would show that
            // question on the Mac and the window would wait for it. Denied access is no question.
            guard AVCaptureDevice.authorizationStatus(for: .audio) != .notDetermined else {
                throw RemoteToolError(.notReady, """
                    MirrorAct has not been allowed to use the microphone yet: macOS provides the sound \
                    of an iPhone or iPad on a cable like a microphone and would ask on the Mac now. Open \
                    the device once in MirrorAct on the Mac and answer the question.
                    """)
            }
            do {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    model.openCableDevice(cable, activating: false) { continuation.resume(with: $0) }
                }
            } catch let error as RemoteToolError {
                throw error
            } catch {
                throw RemoteToolError(.failed, "\(device.name) could not be opened: \(error.localizedDescription)")
            }
        case .android:
            guard let phone = model.android.devices.first(where: {
                AppModel.androidKey($0) == device.id && $0.state == .ready
            }) else {
                throw RemoteToolError(.notFound, "\(device.name) is no longer connected.")
            }
            model.openAndroidDevice(phone, activating: false)
        }
    }

    func close(_ session: MirrorSession) {
        model.closeMirror(session)
    }

    func androidDevice(of session: MirrorSession) -> (serial: String, info: AndroidDeviceInfo?)? {
        guard let serial = model.androidSerial(forSession: session.id) else { return nil }
        return (serial, model.android.device(serial: serial)?.info)
    }
}
