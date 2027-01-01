import AVFAudio
import CallKit
import PushKit
import WebRTC
import flutter_callkit_incoming

// Calls that arrive while Reach is closed or in the background. Apple wakes the
// app with a VoIP push and expects it to show the call screen immediately;
// the call itself then arrives over the server connection (see
// native_calls.dart). No pushes come without the push entitlement, see
// PUSH_SETUP.md. Kept apart from AppDelegate because the call plugin has its
// own `Data` type.
extension AppDelegate: PKPushRegistryDelegate, CallkitIncomingAppDelegate {

    func registerForCallPushes() {
        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        voipRegistry = registry
    }

    // MARK: - PKPushRegistryDelegate

    func pushRegistry(
        _ registry: PKPushRegistry,
        didUpdate pushCredentials: PKPushCredentials,
        for type: PKPushType
    ) {
        let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP(token)
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        SwiftFlutterCallkitIncomingPlugin.sharedInstance?.setDevicePushTokenVoIP("")
    }

    func pushRegistry(
        _ registry: PKPushRegistry,
        didReceiveIncomingPushWith payload: PKPushPayload,
        for type: PKPushType,
        completion: @escaping () -> Void
    ) {
        guard type == .voIP, let plugin = SwiftFlutterCallkitIncomingPlugin.sharedInstance else {
            completion()
            return
        }
        let info = payload.dictionaryPayload
        // Every push must show a call, or iOS stops waking the app. So even a
        // malformed one gets an id.
        let sentId = info["callId"] as? String ?? ""
        let id = UUID(uuidString: sentId) == nil ? UUID().uuidString : sentId
        let name = info["callerName"] as? String ?? ""
        let isVideo = info["isVideo"] as? Bool ?? false

        // Keep in step with callKitParams in native_calls.dart.
        let call = flutter_callkit_incoming.Data(
            id: id,
            nameCaller: name.isEmpty ? "Someone" : name,
            handle: "Reach call",
            type: isVideo ? 1 : 0
        )
        call.appName = "Reach"
        call.duration = 45000
        call.iconName = ""
        call.supportsDTMF = false
        call.supportsHolding = false
        call.supportsGrouping = false
        call.supportsUngrouping = false
        call.maximumCallGroups = 1
        call.audioSessionMode = "voiceChat"
        call.isShowMissedCallNotification = false
        plugin.showCallkitIncoming(call, fromPushKit: true, completion: completion)
    }

    // MARK: - CallkitIncomingAppDelegate

    func onAccept(_ call: Call, _ action: CXAnswerCallAction) {
        // Until iOS hands over the audio (didActivateAudioSession), WebRTC
        // must not start it: the call would be silent.
        let audio = RTCAudioSession.sharedInstance()
        audio.useManualAudio = true
        audio.isAudioEnabled = false
        action.fulfill()
    }

    func onDecline(_ call: Call, _ action: CXEndCallAction) {
        action.fulfill()
    }

    func onEnd(_ call: Call, _ action: CXEndCallAction) {
        action.fulfill()
    }

    func onTimeOut(_ call: Call) {}

    func didActivateAudioSession(_ audioSession: AVAudioSession) {
        let audio = RTCAudioSession.sharedInstance()
        audio.audioSessionDidActivate(audioSession)
        audio.isAudioEnabled = true
    }

    func didDeactivateAudioSession(_ audioSession: AVAudioSession) {
        let audio = RTCAudioSession.sharedInstance()
        audio.audioSessionDidDeactivate(audioSession)
        audio.isAudioEnabled = false
        // Calls made from inside the app don't go through CallKit.
        audio.useManualAudio = false
    }

    func providerDidReset() {
        RTCAudioSession.sharedInstance().useManualAudio = false
    }
}
