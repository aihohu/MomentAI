import Foundation
import XCTest

@testable import Runner

extension RunnerTests {
  func interruptedRecording(_ name: String) throws -> URL {
    let url = rootURL.appendingPathComponent("session_test_\(name)", isDirectory: true)
    let store = try SessionStore(directoryURL: url, create: true, title: "Interrupted")
    try store.updateStatus("recording")
    for i in 0..<3 {
      let path = "audio/chunk_\(i).pcm"
      let bytes = Data(repeating: UInt8(i + 1), count: 32_000)
      try bytes.write(to: url.appendingPathComponent(path))
      try store.commitChunk(
        index: i, relativePath: path, sampleCount: 16_000, byteCount: 32_000,
        sha256: SessionStore.sha256(bytes), lastCommittedSample: Int64(i + 1) * 16_000)
    }
    try writeProbe(observedSamples: 48_000, to: url)
    return url
  }

  func writeProbe(observedSamples: Int64, to directory: URL) throws {
    let data = try JSONSerialization.data(withJSONObject: [
      "observed_samples": observedSamples,
      "sample_rate": 16_000,
      "wall_time": "2026-08-12T00:00:00Z",
      "instrumentation_only": true,
    ])
    try data.write(to: directory.appendingPathComponent("capture_highwater.probe.json"))
  }

  func fileManagerExists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path)
  }

  func transferFiles(_ archive: URL) throws -> [String: Data] {
    let reader = try StoredZIPReader(url: archive)
    return try Dictionary(
      uniqueKeysWithValues: reader.entries.map { ($0.path, try reader.data($0)) })
  }
}
