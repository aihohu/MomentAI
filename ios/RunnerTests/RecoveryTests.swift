import Foundation
import SQLite3
import UIKit
import XCTest

@testable import Runner

extension RunnerTests {
  private func archiveClock(_ sample: Int64) -> ClockSnapshot {
    ClockSnapshot(
      sampleOffset: sample, atMs: sample / 16, monotonicElapsedNs: UInt64(sample) * 62_500,
      wallTime: "2026-08-31T00:00:00Z", clockEpochID: "clock_recovery")
  }

  private func recoverFirstSecond(_ store: SessionStore) throws {
    try FileManager.default.removeItem(
      at: store.directoryURL.appendingPathComponent("audio/chunk_1.pcm"))
    let report = try RecoveryCoordinator().recover(directoryPath: store.directoryURL.path)
    XCTAssertEqual(report["lastCommittedSample"] as? Int64, 16_000)
  }

  private func assertArchiveBlocked(_ store: SessionStore) throws {
    let path = store.directoryURL.path
    let before = try store.timeline() as NSArray
    let exporter = SessionExporter()
    XCTAssertThrowsError(try exporter.export(directoryPath: path)) {
      XCTAssertEqual($0 as? SessionTransferFailure, .audioBoundary)
    }
    XCTAssertFalse(
      fileManagerExists(store.directoryURL.appendingPathComponent("stage1_export_probe.json")))
    let audio = try exporter.exportShare(directoryPath: path, format: "audio")
    let files = try FileManager.default.contentsOfDirectory(
      atPath: audio.deletingLastPathComponent().path)
    XCTAssertEqual(files, [audio.lastPathComponent])
    XCTAssertEqual(try Data(contentsOf: audio).dropFirst(44), Data(repeating: 1, count: 32_000))
    XCTAssertEqual(try store.timeline() as NSArray, before)
    try FileManager.default.removeItem(at: audio)
  }

  func testRecoveredArchiveBlocksLateBookmarkThoughtAndEventButKeepsAudio() throws {
    for kind in ["bookmark", "thought", "event"] {
      let store = try SessionStore(directoryURL: interruptedRecording(kind), create: false)
      switch kind {
      case "bookmark":
        _ = try store.commitBookmark(eventID: "mark", clock: archiveClock(40_000))
      case "thought":
        _ = try store.commitThought(eventID: "note", text: "随想", clock: archiveClock(16_001))
      default:
        try store.insertEvent(type: "audio_route_changed", sampleOffset: 16_001)
      }
      try recoverFirstSecond(store)
      try assertArchiveBlocked(store)
    }
  }

  func testRecoveredArchiveBlocksLatePhotoAndPreservesImageBytes() throws {
    let store = try SessionStore(directoryURL: interruptedRecording("late_image"), create: false)
    let path = "assets/photo.jpg"
    let url = store.directoryURL.appendingPathComponent(path)
    _ = try store.beginImageCapture(
      eventID: "photo", blobID: "blob", relativePath: path, clock: archiveClock(16_001))
    let jpeg = UIGraphicsImageRenderer(size: CGSize(width: 2, height: 2)).jpegData(
      withCompressionQuality: 0.8
    ) { _ in }
    try jpeg.write(to: url)
    _ = try store.commitImageCapture(
      eventID: "photo", byteCount: Int64(jpeg.count), sha256: SessionStore.sha256(jpeg))
    try recoverFirstSecond(store)
    try assertArchiveBlocked(store)
    XCTAssertEqual(try Data(contentsOf: url), jpeg)
    XCTAssertEqual(try store.captureAsset(eventID: "photo")?.captureState, "committed")
  }

  func testRecoveredArchiveChecksEntireTranscriptAndGapRanges() throws {
    for kind in ["crossing", "overlap", "empty", "gap", "fill"] {
      let store = try SessionStore(directoryURL: interruptedRecording(kind), create: false)
      func transcript(_ start: Int, _ end: Int) throws {
        _ = try store.commitTranscriptSegment([
          "segmentId": "segment_\(start)", "sessionId": store.sessionID,
          "startSample": start, "endSample": end, "text": "文字",
        ])
      }
      switch kind {
      case "crossing": try transcript(8_000, 16_001)
      case "empty": try transcript(8_000, 8_000)
      case "overlap":
        try transcript(0, 8_001)
        try transcript(8_000, 16_000)
      case "gap":
        try store.insertEvent(
          type: "bailian_transcription_gap", sampleOffset: 0,
          payload: ["fromSample": 0, "toSample": 16_001])
      default:
        try store.insertEvent(
          type: "bailian_transcription_gap_filled", sampleOffset: 0,
          payload: [
            "fromSample": 0, "toSample": 16_000, "modelId": "fixture",
            "segments": [["startSample": 0, "endSample": 16_001, "text": "补转"]],
          ])
      }
      try recoverFirstSecond(store)
      try assertArchiveBlocked(store)
    }
  }

  func testRecoveredArchiveRoundTripsBookmarkAndTranscriptExactlyAtAudioEnd() throws {
    let store = try SessionStore(directoryURL: interruptedRecording("at_end"), create: false)
    _ = try store.commitBookmark(eventID: "mark", clock: archiveClock(16_000))
    for start in [0, 8_000] {
      _ = try store.commitTranscriptSegment([
        "segmentId": "segment_\(start)", "sessionId": store.sessionID,
        "startSample": start, "endSample": start + 8_000, "text": "访谈",
      ])
    }
    try recoverFirstSecond(store)
    let result = try SessionExporter().export(directoryPath: store.directoryURL.path)
    let archive = URL(fileURLWithPath: try XCTUnwrap(result["archivePath"] as? String))
    let importer = SessionImporter(root: rootURL, freeBytes: { .max })
    let preview = try importer.prepare(archive: archive)
    let copy = try importer.commit(token: XCTUnwrap(preview["token"] as? String), asCopy: true)
    let url = URL(fileURLWithPath: try XCTUnwrap(copy["directory"] as? String))
    let restored = try SessionStore(directoryURL: url, create: false)
    XCTAssertEqual(try CommittedAudioManifest(store: restored).durationSamples, 16_000)
    let rows = try restored.timeline()
    XCTAssertEqual(rows.compactMap { $0["endSample"] as? Int64 }, [8_000, 16_000])
    let mark = try XCTUnwrap(rows.first { $0["type"] as? String == "bookmark" })
    XCTAssertEqual(mark["sampleOffset"] as? Int64, 16_000)

    // Synthetic archive for the optional Android peer import contract.
    let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    try Data(contentsOf: archive).write(
      to: cache.appendingPathComponent("ios-recovered-v1.momentai"), options: .atomic)
  }

  func testRecordingOnlyChoiceSurvivesRecoveryAndIsScopedToOneRecording() throws {
    let recording = rootURL.appendingPathComponent("session_audio_only")
    let store = try SessionStore(directoryURL: recording, create: true, title: "访谈")
    try store.insertRecordingStart(recordingOnly: true)
    try store.updateStatus("recording")
    let audio = Data(repeating: 0x2A, count: 32_000)
    let chunk = "audio/chunk_000000.pcm"
    try audio.write(to: recording.appendingPathComponent(chunk))
    try store.commitChunk(
      index: 0, relativePath: chunk, sampleCount: 16_000,
      byteCount: Int64(audio.count), sha256: SessionStore.sha256(audio), lastCommittedSample: 16_000
    )
    try writeProbe(observedSamples: 16_000, to: recording)
    _ = try RecoveryCoordinator().recover(directoryPath: recording.path)

    let recovered = try SessionStore(directoryURL: recording, create: false)
    let timeline = try recovered.timeline()
    let start = try XCTUnwrap(timeline.first { $0["type"] as? String == "session_started" })
    XCTAssertEqual((start["payload"] as? [String: Bool])?["recordingOnly"], true)
    XCTAssertFalse(timeline.contains { $0["kind"] as? String == "transcript" })
    XCTAssertEqual(try recovered.productSummary()["isAudioImport"] as? Bool, false)
    XCTAssertEqual(try CommittedAudioManifest(store: recovered).durationSamples, 16_000)
    XCTAssertEqual(try Data(contentsOf: recording.appendingPathComponent(chunk)), audio)

    let next = try SessionStore(
      directoryURL: rootURL.appendingPathComponent("session_next"),
      create: true, title: "下一条")
    try next.insertRecordingStart(recordingOnly: false)
    let ordinary = try XCTUnwrap(
      try next.timeline().first { $0["type"] as? String == "session_started" })
    XCTAssertNil((ordinary["payload"] as? [String: Any])?["recordingOnly"])
  }

  private func assertRecoveryCanRetry(_ url: URL) throws {
    let store = try SessionStore(directoryURL: url, create: false)
    XCTAssertNil(try store.recoveryReport())
    let snapshot = try store.snapshot()
    XCTAssertEqual(snapshot["state"] as? String, "recording")
    XCTAssertEqual(snapshot["lastCommittedSample"] as? Int64, 48_000)
    XCTAssertEqual(snapshot["recoveryCount"] as? Int64, 0)
    XCTAssertEqual(RecoveryCoordinator().scan(rootURL: rootURL).count, 1)
    for row in try store.chunks().values {
      let data = try Data(contentsOf: url.appendingPathComponent(row.path))
      XCTAssertEqual(SessionStore.sha256(data), row.sha256)
    }

    for _ in 0..<2 {
      let result = try RecoveryCoordinator().recover(directoryPath: url.path)
      XCTAssertEqual(result["lastCommittedSample"] as? Int64, 48_000)
      XCTAssertEqual(result["recoveryCount"] as? Int64, 1)
      XCTAssertEqual(result["corruptChunks"] as? Int, 0)
    }
    let reopened = try SessionStore(directoryURL: url, create: false)
    XCTAssertEqual(try CommittedAudioManifest(store: reopened).durationSamples, 48_000)
    let export = try SessionExporter().export(directoryPath: url.path)
    XCTAssertEqual(export["audioSamples"] as? Int64, 48_000)
    let archive = URL(fileURLWithPath: try XCTUnwrap(export["archivePath"] as? String))
    XCTAssertEqual(try transferFiles(archive)["audio/session.wav"]?.count, 96_044)
  }

  func testRecoveryRetriesUnreadableChunkWithoutMovingFiles() throws {
    let url = try interruptedRecording("permission")
    let part = url.appendingPathComponent("audio/chunk_3.pcm.part")
    try Data(repeating: 4, count: 320).write(to: part)
    let chunk = url.appendingPathComponent("audio/chunk_1.pcm")
    let manager = FileManager.default
    let permissions = try XCTUnwrap(manager.attributesOfItem(atPath: chunk.path)[.posixPermissions])
    do {
      try manager.setAttributes([.posixPermissions: 0], ofItemAtPath: chunk.path)
      defer {
        try? manager.setAttributes([.posixPermissions: permissions], ofItemAtPath: chunk.path)
      }
      XCTAssertThrowsError(try Data(contentsOf: chunk)) {
        XCTAssertEqual(($0 as NSError).code, NSFileReadNoPermissionError)
      }
      XCTAssertThrowsError(try RecoveryCoordinator().recover(directoryPath: url.path))
      XCTAssertTrue(fileManagerExists(part))
    }
    try assertRecoveryCanRetry(url)
    XCTAssertTrue(fileManagerExists(part.appendingPathExtension("quarantine")))
  }

  func testRecordingEventKeepsIdentityWhenMetadataReadFails() throws {
    let url = try interruptedRecording("event_identity")
    let store = try SessionStore(directoryURL: url, create: false)
    XCTAssertEqual(store.recordingEventMetadata()["state"] as? String, "recording")
    var connection: OpaquePointer?
    XCTAssertEqual(sqlite3_open(store.databaseURL.path, &connection), SQLITE_OK)
    let database = try XCTUnwrap(connection)
    defer { sqlite3_close(database) }
    let fault = "ALTER TABLE session RENAME TO unavailable_session;"
    XCTAssertEqual(sqlite3_exec(database, fault, nil, nil, nil), SQLITE_OK)
    XCTAssertThrowsError(try store.snapshot())
    let metadata = store.recordingEventMetadata()
    XCTAssertEqual(metadata["sessionId"] as? String, store.sessionID)
    XCTAssertEqual(metadata["directory"] as? String, url.path)
    XCTAssertNil(metadata["state"])
    XCTAssertNil(metadata["lastCommittedSample"])
  }

  func testRecoveryRejectsSQLiteFailureAfterFirstChunk() throws {
    let url = try interruptedRecording("sqlite")
    let store = try SessionStore(directoryURL: url, create: false)
    var connection: OpaquePointer?
    XCTAssertEqual(sqlite3_open(store.databaseURL.path, &connection), SQLITE_OK)
    let database = try XCTUnwrap(connection)
    defer { sqlite3_close(database) }
    // Trigger an integer overflow on the second sqlite3_step, after one valid row.
    let fault = """
      ALTER TABLE chunks RENAME TO original_chunks;
      CREATE VIEW chunks AS
        SELECT chunk_index, path, sample_count, byte_count,
               CASE WHEN chunk_index = 1 THEN abs(-9223372036854775808) ELSE sha256 END AS sha256
        FROM original_chunks;
      """
    XCTAssertEqual(sqlite3_exec(database, fault, nil, nil, nil), SQLITE_OK)
    XCTAssertThrowsError(try store.chunks())
    XCTAssertThrowsError(try RecoveryCoordinator().recover(directoryPath: url.path))
    let restore = "DROP VIEW chunks; ALTER TABLE original_chunks RENAME TO chunks;"
    XCTAssertEqual(sqlite3_exec(database, restore, nil, nil, nil), SQLITE_OK)
    try assertRecoveryCanRetry(url)
  }

  func testRecoveryRestrictsPlaybackAndExportToVerifiedAudio() throws {
    for fault in ["missing", "truncated", "modified", "first"] {
      let url = try interruptedRecording(fault)
      let bad = url.appendingPathComponent("audio/chunk_\(fault == "first" ? 0 : 1).pcm")
      if fault == "missing" {
        try FileManager.default.removeItem(at: bad)
      } else {
        try Data(repeating: 9, count: fault == "truncated" ? 4 : 32_000).write(to: bad)
      }
      let result = try RecoveryCoordinator().recover(directoryPath: url.path)
      XCTAssertEqual(result["state"] as? String, "completed_with_gaps")
      XCTAssertEqual(result["rpoKnown"] as? Bool, true)
      XCTAssertEqual(result["rpoHasGap"] as? Bool, true)
      XCTAssertEqual(result["rpoPass"] as? Bool, false)
      let reopened = try SessionStore(directoryURL: url, create: false)
      let summary = try reopened.productSummary()
      XCTAssertTrue(summary["hasConfirmedGaps"] as? Bool == true)
      XCTAssertNil(summary["recoveryGapUnconfirmed"])
      XCTAssertEqual(try reopened.chunks().count, 3)
      XCTAssertTrue(
        FileManager.default.fileExists(atPath: url.appendingPathComponent("audio/chunk_2.pcm").path)
      )
      if fault == "first" {
        XCTAssertTrue(try reopened.committedChunks().isEmpty)
        XCTAssertThrowsError(try CommittedAudioManifest(store: reopened))
      } else {
        XCTAssertEqual(try reopened.committedChunks().count, 1)
        XCTAssertTrue(try reopened.committedChunks(afterSample: 16000).isEmpty)
        XCTAssertEqual(try CommittedAudioManifest(store: reopened).durationSamples, 16000)
        let wav = try SessionExporter().exportShare(directoryPath: url.path, format: "audio")
        XCTAssertEqual(try Data(contentsOf: wav).count, 32044)
      }
      // Making every file valid again must not rewrite a previously sealed recovery.
      try Data(repeating: fault == "first" ? 1 : 2, count: 32_000).write(to: bad)
      let retry = try RecoveryCoordinator().recover(directoryPath: url.path)
      XCTAssertEqual(retry["lastCommittedSample"] as? Int64, fault == "first" ? 0 : 16_000)
      XCTAssertEqual(retry["recoveryCount"] as? Int64, 1)
      XCTAssertEqual(try reopened.readableChunks().count, fault == "first" ? 0 : 1)
    }
  }

  func testRecoveryComputesRPOAndIsIdempotent() throws {
    let sessionURL = rootURL.appendingPathComponent("session_test", isDirectory: true)
    let store = try SessionStore(directoryURL: sessionURL, create: true, title: "Recovery test")
    try store.updateStatus("recording")

    let audio = Data(repeating: 0x2A, count: 32_000)
    let chunkURL = sessionURL.appendingPathComponent("audio/chunk_000000.pcm")
    try audio.write(to: chunkURL)
    try store.commitChunk(
      index: 0,
      relativePath: "audio/chunk_000000.pcm",
      sampleCount: 16_000,
      byteCount: Int64(audio.count),
      sha256: SessionStore.sha256(audio),
      lastCommittedSample: 16_000
    )
    try writeProbe(observedSamples: 24_000, to: sessionURL)

    let coordinator = RecoveryCoordinator()
    let first = try coordinator.recover(directoryPath: sessionURL.path)
    XCTAssertEqual(first["state"] as? String, "completed_with_gaps")
    XCTAssertEqual((first["rpoMs"] as? NSNumber)?.intValue, 500)
    XCTAssertEqual(first["rpoKnown"] as? Bool, true)
    XCTAssertEqual(first["rpoHasGap"] as? Bool, true)
    XCTAssertEqual(first["rpoPass"] as? Bool, true)

    try FileManager.default.removeItem(
      at: sessionURL.appendingPathComponent("capture_highwater.probe.json"))
    let second = try coordinator.recover(directoryPath: sessionURL.path)
    XCTAssertEqual(second["rpoKnown"] as? Bool, true)
    XCTAssertEqual(second["rpoPass"] as? Bool, true)
    XCTAssertEqual(second["state"] as? String, "completed_with_gaps")
    XCTAssertEqual((second["lastCommittedSample"] as? NSNumber)?.int64Value, 16_000)
    XCTAssertEqual((second["rpoMs"] as? NSNumber)?.intValue, 500)
    XCTAssertEqual(first["quarantinedFiles"] as? Int, second["quarantinedFiles"] as? Int)
    XCTAssertEqual(first["corruptChunks"] as? Int, second["corruptChunks"] as? Int)
    XCTAssertEqual(first["discardedSamples"] as? Int64, second["discardedSamples"] as? Int64)
    let snapshot = try SessionStore(directoryURL: sessionURL, create: false).snapshot()
    XCTAssertEqual((snapshot["recoveryCount"] as? NSNumber)?.intValue, 1)
  }

  func testRecoveryUnknownProbeSurvivesReopeningAndLateEvidence() throws {
    let invalid: [String?] = [
      nil, "{", "{}", "false", "-1", "47999", "48000.5", "\"48000\"", "1e99",
    ]
    for (index, sample) in invalid.enumerated() {
      let url = try interruptedRecording("unknown_\(index)")
      let probe = url.appendingPathComponent("capture_highwater.probe.json")
      if let sample {
        let json = """
          {"observed_samples":\(sample),"sample_rate":16000,"wall_time":"2026-08-12T00:00:00Z"}
          """
        try Data(json.utf8).write(to: probe)
      } else {
        try FileManager.default.removeItem(at: probe)
      }
      let preview = try XCTUnwrap(RecoveryCoordinator().scan(rootURL: rootURL).first)
      let first = try RecoveryCoordinator().recover(directoryPath: url.path)
      try writeProbe(observedSamples: 48_000, to: url)
      let reopened = try RecoveryCoordinator().recover(directoryPath: url.path)
      for result in [preview, first, reopened] {
        XCTAssertEqual(result["rpoKnown"] as? Bool, false)
        XCTAssertEqual(result["rpoHasGap"] as? Bool, false)
        XCTAssertEqual(result["rpoPass"] as? Bool, false)
      }
      XCTAssertEqual(reopened["state"] as? String, "completed")
      XCTAssertEqual(reopened["lastCommittedSample"] as? Int64, 48_000)
      let summary = try SessionStore(directoryURL: url, create: false).productSummary()
      XCTAssertEqual(summary["recoveryGapUnconfirmed"] as? Bool, true)
      XCTAssertEqual(summary["hasConfirmedGaps"] as? Bool, false)
    }
  }

  func testRecoveryLegacyEvidencePreservesConfirmedDamageWithoutAssumingPass() throws {
    let url = try interruptedRecording("legacy")
    try FileManager.default.removeItem(at: url.appendingPathComponent("audio/chunk_1.pcm"))
    try FileManager.default.removeItem(
      at: url.appendingPathComponent("capture_highwater.probe.json"))
    let result = try RecoveryCoordinator().recover(directoryPath: url.path)
    XCTAssertEqual(result["rpoKnown"] as? Bool, false)
    XCTAssertEqual(result["rpoHasGap"] as? Bool, true)
    XCTAssertEqual(result["rpoMs"] as? Int64, 2_000)
    XCTAssertEqual(result["rpoPass"] as? Bool, false)

    // v0.1.0 and v0.2.0 recovery events did not include rpoKnown.
    var connection: OpaquePointer?
    XCTAssertEqual(
      sqlite3_open(url.appendingPathComponent("session.sqlite").path, &connection), SQLITE_OK)
    let database = try XCTUnwrap(connection)
    defer { sqlite3_close(database) }
    let legacy = """
      UPDATE events SET payload_json='{"rpoMs":2000,"corruptChunks":2}'
      WHERE type='session_recovered';
      """
    XCTAssertEqual(sqlite3_exec(database, legacy, nil, nil, nil), SQLITE_OK)
    try writeProbe(observedSamples: 48_000, to: url)
    let retry = try RecoveryCoordinator().recover(directoryPath: url.path)
    XCTAssertEqual(retry["rpoKnown"] as? Bool, false)
    XCTAssertEqual(retry["rpoHasGap"] as? Bool, true)
    XCTAssertEqual(retry["rpoPass"] as? Bool, false)
    XCTAssertEqual(retry["lastCommittedSample"] as? Int64, 16_000)
    XCTAssertEqual(retry["recoveryCount"] as? Int64, 1)
  }

  func testRecoveryKnownProbeUsesExactTwoSecondBoundary() throws {
    for delta: Int64 in [0, 32_000, 32_001] {
      let url = try interruptedRecording("boundary_\(delta)")
      try writeProbe(observedSamples: 48_000 + delta, to: url)
      let preview = try XCTUnwrap(RecoveryCoordinator().scan(rootURL: rootURL).first)
      let result = try RecoveryCoordinator().recover(directoryPath: url.path)
      let summary = try SessionStore(directoryURL: url, create: false).productSummary()
      XCTAssertNil(summary["recoveryGapUnconfirmed"])
      for snapshot in [preview, result] {
        XCTAssertEqual(snapshot["rpoKnown"] as? Bool, true)
        XCTAssertEqual(snapshot["rpoHasGap"] as? Bool, delta > 0)
        XCTAssertEqual(snapshot["rpoPass"] as? Bool, delta <= 32_000)
        XCTAssertEqual(snapshot["rpoMs"] as? Int64, (delta + 15) / 16)
      }
    }
  }

  func testPausedSessionRecoveryClosesPauseWithoutInventingAGap() throws {
    let sessionURL = rootURL.appendingPathComponent("session_paused_recovery", isDirectory: true)
    let store = try SessionStore(directoryURL: sessionURL, create: true, title: "Paused recovery")
    try store.updateStatus("recording")
    let audio = Data(repeating: 0x35, count: 32_000)
    let chunkURL = sessionURL.appendingPathComponent("audio/chunk_000000.pcm")
    try audio.write(to: chunkURL)
    try store.commitChunk(
      index: 0,
      relativePath: "audio/chunk_000000.pcm",
      sampleCount: 16_000,
      byteCount: Int64(audio.count),
      sha256: SessionStore.sha256(audio),
      lastCommittedSample: 16_000
    )
    try store.beginUserPause(
      pauseID: "pause_recovery",
      sampleOffset: 16_000,
      startedAt: Date().addingTimeInterval(-1),
      monotonicElapsedNs: 99
    )

    let coordinator = RecoveryCoordinator()
    let candidates = coordinator.scan(rootURL: rootURL)
    XCTAssertEqual(candidates.count, 1)
    XCTAssertEqual(candidates.first?["state"] as? String, "paused")

    let first = try coordinator.recover(directoryPath: sessionURL.path)
    XCTAssertEqual(first["state"] as? String, "completed")
    XCTAssertEqual((first["lastCommittedSample"] as? NSNumber)?.int64Value, 16_000)
    XCTAssertEqual((first["rpoMs"] as? NSNumber)?.int64Value, 0)
    let facts = try store.timeline().filter {
      ($0["type"] as? String)?.hasPrefix("user_pause_") == true
    }
    XCTAssertEqual(facts.count, 2)
    XCTAssertEqual(
      Set(facts.compactMap { ($0["sampleOffset"] as? NSNumber)?.int64Value }),
      Set([16_000])
    )
    let ended = try XCTUnwrap(facts.first { $0["type"] as? String == "user_pause_ended" })
    let payload = try XCTUnwrap(ended["payload"] as? [String: Any])
    XCTAssertEqual(payload["pause_id"] as? String, "pause_recovery")
    XCTAssertEqual(payload["end_reason"] as? String, "session_recovered")

    let second = try coordinator.recover(directoryPath: sessionURL.path)
    XCTAssertEqual(second["state"] as? String, "completed")
    XCTAssertEqual(
      try store.timeline().filter { $0["type"] as? String == "user_pause_ended" }.count,
      1
    )
  }

  func testRecoveryRejectsNormallyCompletedSessionWithoutMutation() throws {
    let sessionURL = rootURL.appendingPathComponent("session_completed", isDirectory: true)
    let store = try SessionStore(directoryURL: sessionURL, create: true, title: "Completed")
    try store.updateStatus("recording")
    try store.updateStatus("completed", stopped: true)

    XCTAssertThrowsError(try RecoveryCoordinator().recover(directoryPath: sessionURL.path)) {
      guard case RecoveryCoordinatorError.invalidState("completed") = $0 else {
        return XCTFail("Unexpected error: \($0)")
      }
    }

    let reopened = try SessionStore(directoryURL: sessionURL, create: false)
    XCTAssertEqual(try reopened.snapshot()["state"] as? String, "completed")
    XCTAssertNil(try reopened.recoveryReport())
    XCTAssertFalse(
      try reopened.timeline().contains {
        $0["type"] as? String == "session_recovered"
      })
  }

  func testStoreNeverDowngradesCompletedWithGapsDuringRecovery() throws {
    let sessionURL = rootURL.appendingPathComponent("session_gaps", isDirectory: true)
    let store = try SessionStore(directoryURL: sessionURL, create: true, title: "Has gaps")
    try store.updateStatus("recording")
    try store.updateStatus("completed_with_gaps", stopped: true)
    let report = StoredRecoveryReport(
      status: "completed",
      lastCommittedSample: 0,
      nextChunkIndex: 0,
      observedSamples: 0,
      discardedSamples: 0,
      rpoMs: 0,
      quarantinedFiles: 0,
      corruptChunks: 0
    )

    XCTAssertThrowsError(try store.updateStatus("recovering"))
    XCTAssertThrowsError(try store.completeRecovery(report))
    XCTAssertEqual(try store.snapshot()["state"] as? String, "completed_with_gaps")
    XCTAssertNil(try store.recoveryReport())
  }

  func testRecoveryQuarantinesPartAndUnregisteredFinalChunk() throws {
    let sessionURL = rootURL.appendingPathComponent("session_orphans", isDirectory: true)
    let store = try SessionStore(directoryURL: sessionURL, create: true, title: "Orphan test")
    try store.updateStatus("recording")

    let partURL = sessionURL.appendingPathComponent("audio/chunk_000000.pcm.part")
    let orphanURL = sessionURL.appendingPathComponent("audio/chunk_000001.pcm")
    try Data(repeating: 1, count: 10).write(to: partURL)
    try Data(repeating: 2, count: 10).write(to: orphanURL)

    let result = try RecoveryCoordinator().recover(directoryPath: sessionURL.path)
    XCTAssertEqual(result["state"] as? String, "completed_with_gaps")
    XCTAssertEqual((result["quarantinedFiles"] as? NSNumber)?.intValue, 2)
    XCTAssertEqual((result["discardedSamples"] as? NSNumber)?.int64Value, 10)
    XCTAssertEqual((result["rpoMs"] as? NSNumber)?.int64Value, 1)
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: partURL.appendingPathExtension("quarantine").path))
    XCTAssertTrue(
      FileManager.default.fileExists(atPath: orphanURL.appendingPathExtension("quarantine").path))

    let second = try RecoveryCoordinator().recover(directoryPath: sessionURL.path)
    XCTAssertEqual((second["quarantinedFiles"] as? NSNumber)?.intValue, 2)
    XCTAssertEqual((second["discardedSamples"] as? NSNumber)?.int64Value, 10)
  }

  func testRecoveryUsesDiscardedPCMForConservativeRPO() throws {
    let sessionURL = rootURL.appendingPathComponent("session_discarded", isDirectory: true)
    let store = try SessionStore(directoryURL: sessionURL, create: true, title: "Discarded test")
    try store.updateStatus("recording")
    let partURL = sessionURL.appendingPathComponent("audio/chunk_000000.pcm.part")
    try Data(repeating: 7, count: 32_000).write(to: partURL)

    let result = try RecoveryCoordinator().recover(directoryPath: sessionURL.path)
    XCTAssertEqual((result["discardedSamples"] as? NSNumber)?.int64Value, 16_000)
    XCTAssertEqual((result["rpoMs"] as? NSNumber)?.int64Value, 1_000)
    XCTAssertEqual(result["rpoKnown"] as? Bool, false)
    XCTAssertEqual(result["rpoHasGap"] as? Bool, true)
    XCTAssertEqual(result["rpoPass"] as? Bool, false)
  }

  func testRecoveryFinalizesOrRejectsPendingImagesAndDetectsMissingCommittedFile() throws {
    let sessionURL = rootURL.appendingPathComponent("session_image_recovery", isDirectory: true)
    let store = try SessionStore(directoryURL: sessionURL, create: true, title: "Image recovery")
    try store.updateStatus("recording")
    let clock = ClockSnapshot(
      sampleOffset: 0,
      atMs: 0,
      monotonicElapsedNs: 1,
      wallTime: "2026-08-15T12:00:00Z",
      clockEpochID: "clock_recovery"
    )
    _ = try store.beginImageCapture(
      eventID: "evt_durable",
      blobID: "blob_durable",
      relativePath: "assets/blob_durable.jpg",
      clock: clock
    )
    _ = try store.beginImageCapture(
      eventID: "evt_partial",
      blobID: "blob_partial",
      relativePath: "assets/blob_partial.jpg",
      clock: clock
    )
    let jpeg = Data([0xFF, 0xD8, 0x11, 0x22, 0xFF, 0xD9])
    let durableURL = sessionURL.appendingPathComponent("assets/blob_durable.jpg")
    let partialURL = sessionURL.appendingPathComponent("assets/blob_partial.jpg.part")
    try jpeg.write(to: durableURL)
    try Data([0xFF, 0xD8]).write(to: partialURL)

    let coordinator = RecoveryCoordinator()
    let first = try coordinator.recover(directoryPath: sessionURL.path)
    XCTAssertEqual((first["imageCommittedCount"] as? NSNumber)?.intValue, 1)
    XCTAssertEqual((first["imageFailedCount"] as? NSNumber)?.intValue, 1)
    XCTAssertEqual((first["capturePendingCount"] as? NSNumber)?.intValue, 0)
    XCTAssertTrue(fileManagerExists(partialURL.appendingPathExtension("quarantine")))

    try FileManager.default.removeItem(at: durableURL)
    let second = try coordinator.recover(directoryPath: sessionURL.path)
    XCTAssertEqual((second["imageCommittedCount"] as? NSNumber)?.intValue, 0)
    XCTAssertEqual((second["imageFailedCount"] as? NSNumber)?.intValue, 2)
    let invalidated = try XCTUnwrap(
      SessionStore(directoryURL: sessionURL, create: false)
        .captureAsset(eventID: "evt_durable")
    )
    XCTAssertEqual(invalidated.captureState, "failed")
    XCTAssertEqual(invalidated.assetState, "missing")
  }
}
