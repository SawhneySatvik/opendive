import Foundation
import AppKit
import AVFoundation
import Speech
import ApplicationServices
import OpenDiveCore

/// Reads (and, only on explicit user action, requests) the TCC permissions OpenDive uses.
/// OpenDive never attempts to bypass or pre-empt these prompts.
public enum Permissions {
    public enum Kind: String, CaseIterable, Sendable, Codable {
        case accessibility, screenRecording, inputMonitoring, microphone, speechRecognition

        public var title: String {
            switch self {
            case .accessibility: return "Accessibility"
            case .screenRecording: return "Screen & System Audio Recording"
            case .inputMonitoring: return "Input Monitoring"
            case .microphone: return "Microphone"
            case .speechRecognition: return "Speech Recognition"
            }
        }

        public var purpose: String {
            switch self {
            case .accessibility: return "Read interface elements and perform actions on your behalf."
            case .screenRecording: return "See the screen to detect changes and show it to the model you chose."
            case .inputMonitoring: return "Notice when you take over the mouse or keyboard, so the agent yields instantly."
            case .microphone: return "Hear voice commands while you hold the talk key."
            case .speechRecognition: return "Transcribe speech on this Mac."
            }
        }

        var settingsAnchor: String {
            switch self {
            case .accessibility: return "Privacy_Accessibility"
            case .screenRecording: return "Privacy_ScreenCapture"
            case .inputMonitoring: return "Privacy_ListenEvent"
            case .microphone: return "Privacy_Microphone"
            case .speechRecognition: return "Privacy_SpeechRecognition"
            }
        }
    }

    public enum Status: String, Sendable, Codable { case granted, denied, notDetermined }

    public static func status(_ k: Kind) -> Status {
        switch k {
        case .accessibility: return AXIsProcessTrusted() ? .granted : .denied
        case .screenRecording: return CGPreflightScreenCaptureAccess() ? .granted : .denied
        case .inputMonitoring: return CGPreflightListenEventAccess() ? .granted : .denied
        case .microphone:
            switch AVCaptureDevice.authorizationStatus(for: .audio) {
            case .authorized: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        case .speechRecognition:
            switch SFSpeechRecognizer.authorizationStatus() {
            case .authorized: return .granted
            case .notDetermined: return .notDetermined
            default: return .denied
            }
        }
    }

    public static var all: [Kind: Status] { Dictionary(uniqueKeysWithValues: Kind.allCases.map { ($0, status($0)) }) }

    /// Triggers the system prompt. Call only from an explicit user action.
    @MainActor
    public static func request(_ k: Kind) async {
        switch k {
        case .accessibility:
            let opts = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
            _ = AXIsProcessTrustedWithOptions(opts)
        case .screenRecording: _ = CGRequestScreenCaptureAccess()
        case .inputMonitoring: _ = CGRequestListenEventAccess()
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .speechRecognition:
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in SFSpeechRecognizer.requestAuthorization { _ in c.resume() } }
        }
    }

    @MainActor
    public static func openSettings(_ k: Kind) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(k.settingsAnchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
