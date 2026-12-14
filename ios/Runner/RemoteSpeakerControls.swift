import AVFoundation
import Flutter
import UIKit
import notify

/// The iOS side of playing to a speaker in another room (Music Assistant):
/// the hardware volume buttons drive the speaker, and silence keeps this app
/// the one iOS treats as playing. Its calls arrive on the device adjustment
/// channel (`DeviceAdjustmentService` in Dart), which hands them here.
final class RemoteSpeakerControls {
  private weak var channel: FlutterMethodChannel?

  init(channel: FlutterMethodChannel) {
    self.channel = channel
  }

  /// Handles [call] if it is one of these; false leaves it to the caller.
  func handle(_ call: FlutterMethodCall, result: FlutterResult) -> Bool {
    switch call.method {
    case "startVolumeButtonWatch": startVolumeButtonWatch()
    case "stopVolumeButtonWatch": stopVolumeButtonWatch()
    case "startNowPlayingKeepAlive": startNowPlayingKeepAlive()
    case "stopNowPlayingKeepAlive": stopNowPlayingKeepAlive()
    default: return false
    }
    result(nil)
    return true
  }

  /// Observes the system output volume so the hardware buttons can drive a
  /// speaker in another room.
  ///
  /// iOS gives an app no direct key events for the volume buttons — the only
  /// supported signal is that `outputVolume` changed. While a remote output is
  /// selected the Dart side pins the system volume mid-scale, so a press in
  /// either direction produces a delta it can forward and then undo, and the
  /// handset's own level never drifts.
  private var volumeObservation: NSKeyValueObservation?
  private var volumeWatchActive = false

  /// The buttons belong to the speaker only while Plezy is on screen or the
  /// phone is locked. With another app in front they are that app's: a press
  /// must neither move the speaker nor have the pin snap the phone's volume
  /// back under that app.
  private var ownsVolumeButtons = true
  private var lockStateToken: Int32 = NOTIFY_TOKEN_INVALID
  private var foregroundObservers: [NSObjectProtocol] = []

  /// Loops silence while a speaker in another room plays, so iOS treats this
  /// app as the one playing: only that app gets AirPods and lock-screen
  /// commands, and only it keeps running in the background to read the volume
  /// buttons. Samples are zero, so nothing is heard on the phone.
  private var keepAlivePlayer: AVAudioPlayer?
  private var keepAliveInterruptionObserver: NSObjectProtocol?

  private func startVolumeButtonWatch() {
    guard !volumeWatchActive else { return }
    volumeWatchActive = true
    let session = AVAudioSession.sharedInstance()
    try? session.setActive(true)
    watchVolumeButtonOwnership()
    volumeObservation = session.observe(\.outputVolume, options: [.new]) { [weak self] _, change in
      guard let self, let value = change.newValue else { return }
      DispatchQueue.main.async {
        self.updateVolumeButtonOwnership()
        guard self.ownsVolumeButtons else { return }
        self.channel?.invokeMethod("onSystemVolumeChanged", arguments: Double(value))
      }
    }
  }

  private func stopVolumeButtonWatch() {
    volumeObservation?.invalidate()
    volumeObservation = nil
    volumeWatchActive = false
    foregroundObservers.forEach(NotificationCenter.default.removeObserver)
    foregroundObservers.removeAll()
    if lockStateToken != NOTIFY_TOKEN_INVALID {
      notify_cancel(lockStateToken)
      lockStateToken = NOTIFY_TOKEN_INVALID
    }
  }

  /// Follows the app moving between foreground and background, and the phone
  /// locking. SpringBoard posts `lockstate` on lock and unlock; its state is
  /// nonzero while locked. Should a release stop posting it, the buttons fall
  /// back to driving the speaker only while Plezy is on screen.
  private func watchVolumeButtonOwnership() {
    let center = NotificationCenter.default
    for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
      foregroundObservers.append(
        center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
          self?.updateVolumeButtonOwnership()
        }
      )
    }
    if lockStateToken == NOTIFY_TOKEN_INVALID {
      notify_register_dispatch("com.apple.springboard.lockstate", &lockStateToken, .main) { [weak self] _ in
        self?.updateVolumeButtonOwnership()
      }
    }
    ownsVolumeButtons = currentlyOwnsVolumeButtons()
  }

  private var phoneIsLocked: Bool {
    guard lockStateToken != NOTIFY_TOKEN_INVALID else { return false }
    var state: UInt64 = 0
    return notify_get_state(lockStateToken, &state) == NOTIFY_STATUS_OK && state != 0
  }

  private func currentlyOwnsVolumeButtons() -> Bool {
    UIApplication.shared.applicationState != .background || phoneIsLocked
  }

  /// On taking the buttons back, the phone's volume is wherever the other
  /// app left it: Dart pins it again before reading presses from it.
  private func updateVolumeButtonOwnership() {
    let owns = currentlyOwnsVolumeButtons()
    guard owns != ownsVolumeButtons else { return }
    ownsVolumeButtons = owns
    if owns, volumeWatchActive {
      channel?.invokeMethod("onVolumeButtonsReclaimed", arguments: nil)
    }
  }

  private func startNowPlayingKeepAlive() {
    if keepAlivePlayer == nil {
      guard let player = try? AVAudioPlayer(data: Self.silentWav(seconds: 1)) else { return }
      player.numberOfLoops = -1
      player.prepareToPlay()
      keepAlivePlayer = player
    }
    try? AVAudioSession.sharedInstance().setActive(true)
    keepAlivePlayer?.play()

    // A phone call stops the player; pick the silence back up afterwards or
    // the controls go quiet for the rest of the session.
    if keepAliveInterruptionObserver == nil {
      keepAliveInterruptionObserver = NotificationCenter.default.addObserver(
        forName: AVAudioSession.interruptionNotification,
        object: AVAudioSession.sharedInstance(),
        queue: .main
      ) { [weak self] note in
        guard
          let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
          AVAudioSession.InterruptionType(rawValue: raw) == .ended,
          let player = self?.keepAlivePlayer
        else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        player.play()
      }
    }
  }

  private func stopNowPlayingKeepAlive() {
    keepAlivePlayer?.stop()
    keepAlivePlayer = nil
    if let observer = keepAliveInterruptionObserver {
      NotificationCenter.default.removeObserver(observer)
      keepAliveInterruptionObserver = nil
    }
  }

  /// A mono 16-bit PCM WAV of zeros.
  private static func silentWav(seconds: Int) -> Data {
    let sampleRate: UInt32 = 8000
    let dataSize = UInt32(seconds) * sampleRate * 2
    var data = Data()
    func append<T: FixedWidthInteger>(_ value: T) {
      withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
    }
    data.append(contentsOf: Array("RIFF".utf8))
    append(UInt32(36) + dataSize)
    data.append(contentsOf: Array("WAVEfmt ".utf8))
    append(UInt32(16))
    append(UInt16(1))
    append(UInt16(1))
    append(sampleRate)
    append(sampleRate * 2)
    append(UInt16(2))
    append(UInt16(16))
    data.append(contentsOf: Array("data".utf8))
    append(dataSize)
    data.append(Data(count: Int(dataSize)))
    return data
  }
}
