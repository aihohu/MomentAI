part of 'stage1_transcription_controller.dart';

/// One recognizer stream per uninterrupted on-device interval. Only chunk
/// metadata passes through this queue. The original PCM stays in its file.
class _FallbackTranscription {
  _FallbackTranscription(this.owner, this.sessionId, this.directory);

  final Stage1TranscriptionController owner;
  final String sessionId, directory;
  TranscriptionProvider get provider => owner.provider;
  bool started = false;
  int _closed = 0;
  int? _from, _through, writtenThrough;
  bool _failed = false;
  int? tailStart;

  bool accepts(int start, int end) =>
      started &&
      _from != null &&
      start >= _from! &&
      end <= _through! &&
      end > start;

  Future<bool> prepare({bool checkModel = false}) async {
    if (started) return !_failed;
    try {
      if (checkModel &&
          (owner._segmentWriteError != null ||
              await owner.shouldWarmUpRealtime?.call() == false)) {
        return false;
      }
      await provider.startSession(
        TranscriptionSessionContext(sessionId: sessionId, directory: directory),
      );
      started = true;
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> cancelUnused() async {
    if (_from == null && started) await _end();
  }

  void workerFailed() {
    if (_from == null || _failed) return;
    _failed = true;
    // A slow drain can fail after the next handover has already begun.
    // Mark this interval, but do not close the new recognizer's window.
    final cloud = owner.bailian;
    if (cloud != null && cloud.localWindows(sessionId).length <= _closed + 1) {
      cloud.localFailed(sessionId);
    }
  }

  Future<void> _end() async {
    if (!started) return;
    try {
      await provider.endSession();
    } catch (_) {
      workerFailed();
    }
    try {
      // The worker can emit a final segment while processing the end command.
      await owner._drainSegmentCommits();
    } catch (_) {
      workerFailed();
    }
    started = false;
    owner.partial = null;
  }

  Future<void> _enqueue(
    CommittedAudioChunk chunk,
    int end, {
    bool catchingUp = false,
  }) async {
    if (_failed || chunk.endSample <= _through! || end <= _through!) {
      return;
    }
    if (chunk.startSample > _through! ||
        chunk.directory != directory ||
        chunk.sessionId != sessionId ||
        !await prepare(checkModel: true)) {
      workerFailed();
      return;
    }
    final part = chunk.slice(_through!, math.min(end, chunk.endSample));
    _through = part.endSample;
    try {
      if (catchingUp) {
        // Reading several files at once is intentional. Wait for worker
        // capacity instead of reporting live queue overflow for every file.
        await provider.transcribeCommittedChunks([part]);
        return;
      }
      switch (provider.tryEnqueue(part)) {
        case EnqueueResult.accepted:
          return;
        case EnqueueResult.queueFull:
          // Apply backpressure to this one clipped file range. Ordinary
          // session catch-up would also decode the following cloud audio.
          await provider.transcribeCommittedChunks([part]);
          return;
        case EnqueueResult.workerUnavailable:
        case EnqueueResult.sessionClosed:
          break;
      }
    } catch (_) {
      // Fall through and retain the unconfirmed interval for local repair.
    }
    _through = part.startSample;
    workerFailed();
  }

  Future<void> _finishWindow(int end, {required bool isTail}) async {
    await _end();
    owner.bailian?.localDrained(sessionId, end);
    if (_failed) {
      final from = writtenThrough ?? _from!;
      if (end > from) {
        try {
          await owner.bridge.commitStage1Event(
            directory,
            type: cloudGapEventType,
            sampleOffset: from,
            payload: {'fromSample': from, 'toSample': end},
          );
        } catch (_) {
          owner.bailian!.rememberUnwrittenGap(directory, (
            start: from,
            end: end,
          ));
        }
      }
    } else if (isTail && end > _from!) {
      tailStart = _from;
    }
    _from = _through = writtenThrough = null;
    _failed = false;
    _closed++;
  }

  Future<void> handle(
    CaptureSnapshot snapshot,
    List<LocalWindow> windows,
  ) async {
    final last = !snapshot.isActiveCapture;
    final manual = snapshot.localFromSample;
    final chunk = snapshot.committedChunk;
    final water = math.max(snapshot.committedSamples, chunk?.endSample ?? 0);
    // A manual switch during an automatic takeover keeps the same stream.
    // A later manual switch after a stretch of cloud audio gets a new one.
    var ranges = windows;
    if (manual != null) {
      ranges = [...windows];
      if (_closed < windows.length && windows.last.end == manual) {
        ranges.last = (start: windows.last.start, end: null);
      } else {
        ranges.add((start: manual, end: null));
      }
    }
    while (_closed < ranges.length) {
      final span = ranges[_closed];
      final end = math.min(span.end ?? water, water);
      if (!last &&
          manual != null &&
          span.end == null &&
          !started &&
          span.start >= end) {
        // The native handover can arrive before its first file. Start the
        // stream immediately so the manual switch has the usual live status.
        await prepare();
      }
      if (span.start > end) break;
      _from ??= span.start;
      _through ??= span.start;
      final closing = last || (span.end != null && span.end! <= water);
      if (_through! < end && !_failed) {
        if (chunk == null && !closing) break;
        if (chunk == null ||
            chunk.startSample > _through! ||
            (closing && chunk.endSample < end)) {
          // A lifecycle change can deliver the watermark before a chunk.
          // Re-read only missing committed chunks and stop at this window.
          try {
            final pending = await owner.bridge.committedChunks(
              directory,
              afterSample: _through!,
            );
            for (final file in pending) {
              if (_through! >= end || _failed) break;
              await _enqueue(file, end, catchingUp: true);
            }
          } catch (_) {
            workerFailed();
          }
        }
        if (chunk != null) await _enqueue(chunk, end);
      }
      if (!closing) break;
      if (_through! < end) workerFailed();
      await _finishWindow(end, isTail: last && end == water);
    }
    if (last ||
        snapshot.state == 'paused' ||
        owner.bailian?.status == BailianStatus.live) {
      await cancelUnused();
    }
  }
}
