import Flutter
import Foundation
import UIKit
import UniformTypeIdentifiers

extension SessionTransferFailure {
  var channelError: FlutterError {
    FlutterError(code: rawValue, message: nil, details: nil)
  }

  static func channelError(for error: Error) -> FlutterError {
    if let audio = error as? AudioFileImport.Failure {
      return FlutterError(code: audio.rawValue, message: nil, details: nil)
    }
    return classify(error).channelError
  }

  private static func classify(_ error: Error) -> SessionTransferFailure {
    switch error {
    case let failure as SessionTransferFailure: return failure
    case let failure as SessionImportError: return failure.kind
    case SessionExportError.invalidState("recording"), SessionExportError.invalidState("paused"),
      ProductSessionRepositoryError.sessionActive:
      return .recording
    case ProductSessionRepositoryError.sessionBusy: return .busy
    case SessionExportError.invalidAsset, SessionExportError.invalidChunk,
      CocoaError.fileReadCorruptFile, CocoaError.propertyListReadCorrupt:
      return .invalid
    case ProductSessionRepositoryError.sessionNotFound, CocoaError.fileNoSuchFile,
      CocoaError.fileReadNoSuchFile, CocoaError.fileReadNoPermission,
      CocoaError.fileWriteNoPermission:
      return .unavailable
    case CocoaError.fileWriteOutOfSpace, POSIXError.ENOSPC: return .space
    case CocoaError.userCancelled, URLError.cancelled: return .cancelled
    default: return .failed
    }
  }
}

final class SessionTransferBridge: NSObject, UIDocumentPickerDelegate {
  private let runtime: RecordingRuntime
  private let queue = DispatchQueue(
    label: "org.hohu.momentai.product.transfer", qos: .userInitiated)
  private var audio: AudioFileImport?
  private var audioPicker = false
  private var importer: SessionImporter?
  private var pickerResult: FlutterResult?
  private var busy = false

  init(messenger: FlutterBinaryMessenger, runtime: RecordingRuntime = .shared) {
    self.runtime = runtime
    super.init()
    let channel = FlutterMethodChannel(
      name: "org.hohu.momentai.product/transfer", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result: result) }
  }

  private func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    if call.method == "audioProgress" {
      result(audio?.progress ?? 0)
      return
    }
    if call.method == "interruptAudioImport" {
      audio?.requestCancel()
      result(nil)
      return
    }
    guard !busy else {
      result(SessionTransferFailure.busy.channelError)
      return
    }
    if call.method == "cancelImport" {
      busy = true
      queue.async {
        self.importer?.cancel()
        DispatchQueue.main.async {
          self.busy = false
          result(nil)
        }
      }
      return
    }
    guard runtime.activeDirectoryPath() == nil else {
      result(SessionTransferFailure.recording.channelError)
      return
    }
    if call.method == "pickImport" || call.method == "pickAudioImport" {
      audioPicker = call.method == "pickAudioImport"
      if audioPicker {
        do {
          if audio == nil { audio = AudioFileImport(root: try runtime.sessionRootURL()) }
          audio?.begin()
        } catch {
          result(SessionTransferFailure.channelError(for: error))
          return
        }
      }
      guard let presenter = topPresenter() else {
        result(SessionTransferFailure.unavailable.channelError)
        return
      }
      busy = true
      pickerResult = result
      let picker: UIDocumentPickerViewController
      if #available(iOS 14.0, *) {
        picker = UIDocumentPickerViewController(
          forOpeningContentTypes: audioPicker
            ? [.audio] : [UTType("org.hohu.momentai.archive") ?? .data], asCopy: false)
      } else {
        picker = UIDocumentPickerViewController(
          documentTypes: audioPicker ? ["public.audio"] : ["org.hohu.momentai.archive"], in: .open)
      }
      picker.allowsMultipleSelection = false
      picker.delegate = self
      presenter.present(picker, animated: true)
      return
    }
    let args = call.arguments as? [String: Any] ?? [:]
    if ["discardAudioImport", "commitAudioImport", "audioAudition", "audioPreviewState"].contains(
      call.method)
    {
      guard let audio else {
        result(SessionTransferFailure.channelError(for: AudioFileImport.Failure.audioExpired))
        return
      }
      if call.method == "commitAudioImport" { audio.begin() }
      busy = true
      queue.async {
        let outcome = Result { () throws -> Any? in
          switch call.method {
          case "discardAudioImport":
            audio.discard()
            return nil
          case "audioPreviewState": return audio.previewState()
          case "audioAudition":
            return try audio.audition(
              token: args["token"] as? String ?? "",
              playing: args["playing"] as? Bool ?? false, positionMs: args["positionMs"] as? Int)
          default:
            return try audio.commit(
              token: args["token"] as? String ?? "", title: args["title"] as? String ?? "")
          }
        }
        DispatchQueue.main.async {
          self.busy = false
          switch outcome {
          case .success(let value): result(value)
          case .failure(let failure): result(SessionTransferFailure.channelError(for: failure))
          }
        }
      }
      return
    }
    if call.method == "sharePlainText", let text = args["text"] as? String, !text.isEmpty {
      busy = true
      queue.async {
        let file = FileManager.default.temporaryDirectory
          .appendingPathComponent("MomentAI-\(UUID().uuidString).txt")
        do {
          try text.write(to: file, atomically: true, encoding: .utf8)
          DispatchQueue.main.async { self.presentShare(file, format: "text", result: result) }
        } catch {
          DispatchQueue.main.async {
            self.busy = false
            result(SessionTransferFailure.channelError(for: error))
          }
        }
      }
      return
    }
    guard ["commitImport", "shareSession", "readSessionText"].contains(call.method) else {
      result(FlutterMethodNotImplemented)
      return
    }
    busy = true
    queue.async {
      do {
        if call.method == "commitImport" {
          guard let token = args["token"] as? String, let importer = self.importer else {
            throw SessionTransferFailure.expired
          }
          let value = try importer.commit(token: token, asCopy: args["asCopy"] as? Bool ?? false)
          DispatchQueue.main.async {
            self.busy = false
            result(value)
          }
        } else {
          guard let id = args["sessionId"] as? String else {
            throw SessionTransferFailure.failed
          }
          let repository = ProductSessionRepository(
            rootURLProvider: { try self.runtime.sessionRootURL() },
            activeDirectoryProvider: { self.runtime.activeDirectoryPath() })
          let summary = try repository.session(sessionID: id)
          if call.method == "readSessionText" {
            let text = try SessionExporter().readShareText(
              directoryPath: summary["directory"] as! String,
              readingText: args["readingText"] as? String)
            DispatchQueue.main.async {
              self.busy = false
              result(text)
            }
            return
          }
          guard let format = args["format"] as? String else {
            throw SessionTransferFailure.failed
          }
          let path = try SessionExporter().exportShare(
            directoryPath: summary["directory"] as! String, format: format,
            readingText: args["readingText"] as? String)
          DispatchQueue.main.async { self.presentShare(path, format: format, result: result) }
        }
      } catch {
        DispatchQueue.main.async {
          self.busy = false
          result(SessionTransferFailure.channelError(for: error))
        }
      }
    }
  }

  func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
    pickerResult?(nil)
    pickerResult = nil
    busy = false
  }

  func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL])
  {
    guard let result = pickerResult else { return }
    pickerResult = nil
    guard let url = urls.first else {
      busy = false
      result(nil)
      return
    }
    queue.async {
      let scoped = url.startAccessingSecurityScopedResource()
      defer { if scoped { url.stopAccessingSecurityScopedResource() } }
      do {
        if self.importer == nil {
          self.importer = SessionImporter(root: try self.runtime.sessionRootURL())
        }
        var outcome: Result<[String: Any], Error>?
        var coordinationError: NSError?
        NSFileCoordinator().coordinate(
          readingItemAt: url, options: .withoutChanges, error: &coordinationError
        ) { readable in
          outcome = Result {
            if self.audioPicker, let audio = self.audio { return try audio.prepare(readable) }
            return try self.importer!.prepare(archive: readable)
          }
        }
        if let coordinationError { throw coordinationError }
        guard let outcome else { throw SessionTransferFailure.unavailable }
        let preview = try outcome.get()
        DispatchQueue.main.async {
          self.busy = false
          result(preview)
        }
      } catch {
        DispatchQueue.main.async {
          self.busy = false
          result(SessionTransferFailure.channelError(for: error))
        }
      }
    }
  }

  private func presentShare(_ url: URL, format: String, result: @escaping FlutterResult) {
    let temporary = format == "original" ? url.deletingLastPathComponent() : url
    guard let presenter = topPresenter() else {
      busy = false
      try? FileManager.default.removeItem(at: temporary)
      result(SessionTransferFailure.unavailable.channelError)
      return
    }
    // Text is a TXT attachment, not an NSString rejected by some share extensions.
    let item: Any = format == "text" ? SessionTextFileActivityItem(url: url) : url
    let share = UIActivityViewController(activityItems: [item], applicationActivities: nil)
    if let popover = share.popoverPresentationController {
      popover.sourceView = presenter.view
      popover.sourceRect = CGRect(
        x: presenter.view.bounds.midX, y: presenter.view.bounds.midY, width: 1, height: 1)
      popover.permittedArrowDirections = []
    }
    // Keep the generated file alive until the receiving activity finishes.
    share.completionWithItemsHandler = { _, _, _, error in
      try? FileManager.default.removeItem(at: temporary)
      self.busy = false
      if let error { result(SessionTransferFailure.channelError(for: error)) } else { result(nil) }
    }
    presenter.present(share, animated: true)
  }

  private func topPresenter() -> UIViewController? {
    var controller = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows).first(where: { $0.isKeyWindow })?.rootViewController
    while let presented = controller?.presentedViewController { controller = presented }
    return controller
  }
}

final class SessionTextFileActivityItem: NSObject, UIActivityItemSource {
  let url: URL

  init(url: URL) {
    self.url = url
    super.init()
  }

  func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController)
    -> Any
  {
    url
  }

  func activityViewController(
    _ activityViewController: UIActivityViewController,
    itemForActivityType activityType: UIActivity.ActivityType?
  ) -> Any? {
    // Placeholder and final payload must both be file URLs for every destination.
    url
  }

  func activityViewController(
    _ activityViewController: UIActivityViewController,
    dataTypeIdentifierForActivityType activityType: UIActivity.ActivityType?
  ) -> String {
    "public.plain-text"
  }
}
