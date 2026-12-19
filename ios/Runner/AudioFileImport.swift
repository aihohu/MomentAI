import AVFoundation
import AudioToolbox
import CryptoKit
import Foundation

/// Owns only the hidden import workspace. All file and player calls run on the
/// transfer queue; progress and cancellation are also accessed by the UI thread.
final class AudioFileImport {
  enum Failure: String, Error {
    case audioUnsupported, audioInvalidTitle, audioSpace, audioCancelled, audioExpired
  }
  private let root: URL
  private let fm = FileManager.default
  private let lock = NSLock()
  private var cancelled = false
  private var fraction = 0.0
  private var previewSessionActive = false
  private var player: AVAudioPlayer?
  private var pending: (token: String, file: URL, name: String, hash: String, seconds: Double)?
  private var workspace: URL { root.appendingPathComponent(".AudioImport") }

  // Called once during process startup, before the first picker is created.
  static func removeAbandonedWorkspace(root: URL) {
    let url = root.appendingPathComponent(".AudioImport", isDirectory: true)
    try? FileManager.default.removeItem(at: url)
  }

  init(root: URL) { self.root = root }

  func begin() {
    lock.lock()
    cancelled = false
    fraction = 0
    lock.unlock()
  }
  func requestCancel() {
    lock.lock()
    cancelled = true
    lock.unlock()
  }
  var progress: Double {
    lock.lock()
    defer { lock.unlock() }
    return fraction
  }
  private func update(_ value: Double) throws {
    lock.lock()
    defer { lock.unlock() }
    if cancelled { throw Failure.audioCancelled }
    fraction = min(1, max(0, value))
  }
  func discard() {
    stopAudition()
    pending = nil
    try? fm.removeItem(at: workspace)
  }
  private func checkSpace(_ bytes: Int64) throws {
    let capacity =
      try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
      .volumeAvailableCapacityForImportantUsage ?? 0
    guard capacity > bytes + SessionImporter.reserveBytes else { throw Failure.audioSpace }
  }

  func prepare(_ url: URL) throws -> [String: Any] {
    discard()
    let ext = url.pathExtension.lowercased()
    guard ["wav", "m4a", "mp3"].contains(ext) else { throw Failure.audioUnsupported }
    let bytes = Int64(try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0)
    try checkSpace(bytes)
    try fm.createDirectory(at: workspace, withIntermediateDirectories: true)
    do {
      let local = workspace.appendingPathComponent("original." + ext)
      guard fm.createFile(atPath: local.path, contents: nil) else { throw Failure.audioSpace }
      var digest = SHA256()
      var length: Int64 = 0
      try {
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: local)
        defer { try? output.close() }
        while let block = try input.read(upToCount: 262144), !block.isEmpty {
          try update(Double(length) / Double(max(1, bytes)))
          try checkSpace(Int64(block.count))
          try output.write(contentsOf: block)
          digest.update(data: block)
          length += Int64(block.count)
        }
        try output.synchronize()
      }()
      guard length > 0, bytes == 0 || length == bytes else { throw Failure.audioUnsupported }
      let audio = try ImportedAudioReader(url: local)
      try checkSpace(Int64(ceil(audio.seconds * 32000)))
      let hash = digest.finalize().map { String(format: "%02x", $0) }.joined()
      let duplicate = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
        .contains {
          $0.lastPathComponent.hasPrefix("session_")
            && fm.fileExists(atPath: $0.appendingPathComponent("source/" + hash + "." + ext).path)
        }
      let token = UUID().uuidString
      pending = (token, local, url.lastPathComponent, hash, audio.seconds)
      try update(1)
      return [
        "token": token, "name": url.lastPathComponent, "bytes": length,
        "durationMs": Int64(audio.seconds * 1000), "duplicate": duplicate,
      ]
    } catch {
      discard()
      throw error
    }
  }

  private func stopAudition() {
    player?.stop()
    player = nil
    if previewSessionActive {
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
      previewSessionActive = false
    }
  }
  func audition(token: String, playing: Bool, positionMs: Int?) throws -> [String: Any] {
    guard let job = pending, job.token == token else { throw Failure.audioExpired }
    if player == nil { player = try AVAudioPlayer(contentsOf: job.file) }
    guard let player else { throw Failure.audioUnsupported }
    if let positionMs { player.currentTime = Double(positionMs) / 1000 }
    if playing {
      if !previewSessionActive {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .default)
        try session.setActive(true)
        previewSessionActive = true
      }
      guard player.play() else { throw Failure.audioUnsupported }
    } else {
      player.pause()
    }
    return previewState()
  }
  func previewState() -> [String: Any] {
    ["playing": player?.isPlaying ?? false, "positionMs": Int((player?.currentTime ?? 0) * 1000)]
  }

  func commit(token: String, title: String) throws -> [String: Any] {
    guard let job = pending, job.token == token else { throw Failure.audioExpired }
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !title.isEmpty, title.count <= SessionStore.maximumTitleCharacters else {
      throw Failure.audioInvalidTitle
    }
    stopAudition()
    defer { discard() }
    let id = "session_audio_" + UUID().uuidString
    let stage = workspace.appendingPathComponent(id)
    let destination = root.appendingPathComponent(id)
    let reader = try ImportedAudioReader(url: job.file)
    try checkSpace(Int64(ceil(reader.seconds * 32000)))
    var summary = try autoreleasepool { () throws -> [String: Any] in
      let store = try SessionStore(directoryURL: stage, create: true, title: title)
      var samples: Int64 = 0
      var index = 0
      while true {
        try update(Double(samples) / (reader.seconds * 16000))
        let block = try reader.nextChunk()
        if block.isEmpty { break }
        try checkSpace(Int64(block.count))
        let path = String(format: "audio/chunk_%06d.pcm", index)
        try block.write(to: stage.appendingPathComponent(path), options: .atomic)
        let count = Int64(block.count / 2)
        samples += count
        try store.commitChunk(
          index: index, relativePath: path, sampleCount: count,
          byteCount: Int64(block.count), sha256: SessionStore.sha256(block),
          lastCommittedSample: samples)
        index += 1
      }
      guard samples > 0 else { throw Failure.audioUnsupported }
      let originals = stage.appendingPathComponent("source")
      try fm.createDirectory(at: originals, withIntermediateDirectories: false)
      let path = "source/" + job.hash + "." + job.file.pathExtension
      try fm.moveItem(at: job.file, to: stage.appendingPathComponent(path))
      let metadata: [String: Any] = [
        "type": "audio-import", "originalName": job.name,
        "sourcePath": path, "sha256": job.hash, "durationSamples": samples,
        "importedAt": ISO8601DateFormatter().string(from: Date()),
      ]
      try JSONSerialization.data(withJSONObject: metadata).write(
        to: stage.appendingPathComponent("audio_import.json"), options: .atomic)
      try store.updateStatus("completed", stopped: true)
      store.checkpoint()
      _ = try CommittedAudioManifest(store: store)
      return try store.productSummary()
    }
    try update(1)
    try fm.moveItem(at: stage, to: destination)
    summary["directory"] = destination.path
    return summary
  }
}

/// Core Audio sniffs the container and codec and performs a streaming mix and
/// resample. The converted frame count, including the final short block, is the clock.
final class ImportedAudioReader {
  private let file: ExtAudioFileRef
  let seconds: Double
  init(url: URL) throws {
    var handle: ExtAudioFileRef?
    guard ExtAudioFileOpenURL(url as CFURL, &handle) == noErr, let handle else {
      throw AudioFileImport.Failure.audioUnsupported
    }
    do {
      var source = AudioStreamBasicDescription()
      var size = UInt32(MemoryLayout.size(ofValue: source))
      guard
        ExtAudioFileGetProperty(handle, kExtAudioFileProperty_FileDataFormat, &size, &source)
          == noErr,
        source.mSampleRate > 0, source.mChannelsPerFrame > 0,
        [
          kAudioFormatLinearPCM, kAudioFormatMPEG4AAC, kAudioFormatMPEG4AAC_HE,
          kAudioFormatMPEG4AAC_HE_V2, kAudioFormatMPEGLayer3,
        ].contains(source.mFormatID)
      else { throw AudioFileImport.Failure.audioUnsupported }
      var audioFile: AudioFileID?
      size = UInt32(MemoryLayout.size(ofValue: audioFile))
      guard
        ExtAudioFileGetProperty(handle, kExtAudioFileProperty_AudioFile, &size, &audioFile)
          == noErr,
        let audioFile
      else { throw AudioFileImport.Failure.audioUnsupported }
      var container: AudioFileTypeID = 0
      size = UInt32(MemoryLayout.size(ofValue: container))
      guard
        AudioFileGetProperty(audioFile, kAudioFilePropertyFileFormat, &size, &container) == noErr,
        [kAudioFileWAVEType, kAudioFileMP3Type, kAudioFileM4AType, kAudioFileMPEG4Type].contains(
          container)
      else { throw AudioFileImport.Failure.audioUnsupported }
      var frames: Int64 = 0
      size = UInt32(MemoryLayout.size(ofValue: frames))
      guard
        ExtAudioFileGetProperty(handle, kExtAudioFileProperty_FileLengthFrames, &size, &frames)
          == noErr, frames > 0
      else { throw AudioFileImport.Failure.audioUnsupported }
      seconds = Double(frames) / source.mSampleRate
      var target = AudioStreamBasicDescription(
        mSampleRate: 16000, mFormatID: kAudioFormatLinearPCM,
        mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1,
        mBitsPerChannel: 16, mReserved: 0)
      guard
        ExtAudioFileSetProperty(
          handle, kExtAudioFileProperty_ClientDataFormat,
          UInt32(MemoryLayout.size(ofValue: target)), &target) == noErr
      else { throw AudioFileImport.Failure.audioUnsupported }
      file = handle
    } catch {
      ExtAudioFileDispose(handle)
      throw error
    }
  }
  deinit { ExtAudioFileDispose(file) }
  func nextChunk() throws -> Data {
    var frames: UInt32 = 16000 * 5
    let capacity = Int(frames) * 2
    var bytes = Data(count: capacity)
    try bytes.withUnsafeMutableBytes { buffer in
      var list = AudioBufferList(
        mNumberBuffers: 1,
        mBuffers: AudioBuffer(
          mNumberChannels: 1, mDataByteSize: UInt32(capacity), mData: buffer.baseAddress))
      guard ExtAudioFileRead(file, &frames, &list) == noErr else {
        throw AudioFileImport.Failure.audioUnsupported
      }
    }
    bytes.count = Int(frames) * 2
    return bytes
  }
}
