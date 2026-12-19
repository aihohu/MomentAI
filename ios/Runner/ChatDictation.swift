import AVFoundation
import Flutter
import Speech
import UIKit

/// A transient, local-only speech request. No recording session or file is created.
final class ChatDictation {
  private let busy: () -> Bool
  private var id: String?
  private var authorizing = false
  private var engine: AVAudioEngine?
  private var recognizer: SFSpeechRecognizer?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?
  private var finishReply: FlutterResult?
  private var terminal: Any?
  private var latest = ""
  private var ownsAudio = false
  private var observers: [NSObjectProtocol] = []

  init(busy: @escaping () -> Bool) {
    self.busy = busy
    let center = NotificationCenter.default
    observers.append(
      center.addObserver(
        forName: UIApplication.didEnterBackgroundNotification,
        object: nil, queue: .main
      ) { [weak self] _ in self?.cancel() })
    observers.append(
      center.addObserver(
        forName: AVAudioSession.interruptionNotification,
        object: nil, queue: .main
      ) { [weak self] _ in self?.cancel() })
  }

  deinit {
    for observer in observers { NotificationCenter.default.removeObserver(observer) }
    releaseAudio()
    task?.cancel()
  }

  private func error(_ code: String) -> FlutterError {
    FlutterError(code: code, message: nil, details: nil)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "available" {
      result(true)
      return
    }
    guard let args = call.arguments as? [String: Any], let token = args["id"] as? String else {
      result(error("invalid_arguments"))
      return
    }
    switch call.method {
    case "start":
      guard id == nil, !busy() else {
        result(error("busy"))
        return
      }
      guard let language = args["locale"] as? String,
        let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
        recognizer.supportsOnDeviceRecognition
      else {
        result(error("unavailable"))
        return
      }
      id = token
      let session = AVAudioSession.sharedInstance()
      let speech = SFSpeechRecognizer.authorizationStatus()
      if speech == .denied || speech == .restricted || session.recordPermission == .denied {
        cancel()
        result(error("permission"))
        return
      }
      if speech == .notDetermined || session.recordPermission == .undetermined {
        authorizing = true
        authorize { [weak self] allowed in
          guard let self, self.id == token else {
            result(FlutterError(code: "cancelled", message: nil, details: nil))
            return
          }
          let status = self.error(allowed ? "permission_ready" : "permission")
          self.complete(status)
          result(status)
        }
        return
      }
      guard recognizer.isAvailable, UIApplication.shared.applicationState == .active else {
        cancel()
        result(error("unavailable"))
        return
      }
      do {
        try begin(token, recognizer)
        result(nil)
      } catch {
        cancel()
        result(self.error("failed"))
      }
    case "finish":
      guard token == id, finishReply == nil else {
        result(error("cancelled"))
        return
      }
      finishReply = result
      if let terminal {
        complete(terminal)
        return
      }
      if authorizing { return }
      releaseAudio()
      request?.endAudio()
      DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
        guard let self, self.id == token, self.finishReply != nil else { return }
        self.complete(self.transcriptOrError())
      }
    case "cancel":
      if token == id { cancel() }
      result(nil)
    default: result(FlutterMethodNotImplemented)
    }
  }

  private func authorize(_ completion: @escaping (Bool) -> Void) {
    SFSpeechRecognizer.requestAuthorization { status in
      guard status == .authorized else {
        DispatchQueue.main.async { completion(false) }
        return
      }
      AVAudioSession.sharedInstance().requestRecordPermission { allowed in
        DispatchQueue.main.async { completion(allowed) }
      }
    }
  }

  private func begin(_ token: String, _ recognizer: SFSpeechRecognizer) throws {
    let audio = AVAudioSession.sharedInstance()
    try audio.setCategory(.record, mode: .default, options: [.allowBluetoothHFP])
    try audio.setActive(true)
    ownsAudio = true
    let engine = AVAudioEngine()
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0 && format.channelCount > 0 else {
      throw NSError(domain: "ChatDictation", code: 1)
    }
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.requiresOnDeviceRecognition = true
    request.shouldReportPartialResults = true
    request.taskHint = .dictation
    self.recognizer = recognizer
    self.request = request
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      request.append(buffer)
    }
    self.engine = engine
    engine.prepare()
    try engine.start()
    task = recognizer.recognitionTask(with: request) { [weak self] value, failure in
      DispatchQueue.main.async {
        guard let self, self.id == token, self.terminal == nil else { return }
        if let value { self.latest = value.bestTranscription.formattedString }
        if value?.isFinal == true || failure != nil {
          self.releaseAudio()
          let outcome = self.transcriptOrError(failure)
          if self.finishReply != nil { self.complete(outcome) } else { self.terminal = outcome }
        }
      }
    }
  }

  private func transcriptOrError(_ failure: Error? = nil) -> Any {
    if !latest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return latest }
    guard let failure = failure as NSError? else { return error("empty") }
    // SFSpeechRecognitionTask distinguishes silence from an unavailable recognizer.
    switch (failure.domain, failure.code) {
    case ("kAFAssistantErrorDomain", 1110): return error("empty")
    case ("kAFAssistantErrorDomain", 1700): return error("permission")
    case ("kAFAssistantErrorDomain", 1100): return error("busy")
    case ("kLSRErrorDomain", 301): return error("cancelled")
    case ("kLSRErrorDomain", 102), ("kLSRErrorDomain", 201): return error("unavailable")
    default: return error("failed")
    }
  }

  private func releaseAudio() {
    if let engine {
      engine.stop()
      engine.inputNode.removeTap(onBus: 0)
      self.engine = nil
    }
    if ownsAudio {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      ownsAudio = false
    }
  }

  private func complete(_ value: Any) {
    let reply = finishReply
    finishReply = nil
    id = nil
    releaseAudio()
    task?.cancel()
    task = nil
    request = nil
    recognizer = nil
    authorizing = false
    latest = ""
    terminal = nil
    reply?(value)
  }

  func cancel() { complete(error("cancelled")) }
}
