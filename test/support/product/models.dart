import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/models/local_model_manager.dart';
import 'package:momentai/core/models/local_model_manifest.dart';
import 'package:momentai/core/models/local_model_runtime.dart';

LocalModelManager modelCenterForWidget(Directory root) {
  final payloads = <String, List<int>>{
    'encoder': [1],
    'decoder': [2],
    'joiner': [3],
    'tokens': [4],
    'model': [5],
  };
  final archive = [9, 8, 7, 6];
  LocalModelFileManifest file(String logicalName) => LocalModelFileManifest(
    logicalName: logicalName,
    archivePath: logicalName,
    assetPath: 'asset/$logicalName',
    byteCount: payloads[logicalName]!.length,
    sha256: sha256.convert(payloads[logicalName]!).toString(),
  );

  final archiveHash = sha256.convert(archive).toString();
  LocalModelManifest downloadable({
    required String id,
    required String name,
    required LocalModelKind kind,
    required List<LocalModelFileManifest> files,
    String? technicalName,
  }) => LocalModelManifest(
    id: id,
    version: 'test-v1',
    name: name,
    description: '测试模型',
    kind: kind,
    languages: const ['普通话'],
    qualityLabel: '测试',
    installedByteCount: files.length,
    minimumMemoryBytes: 1,
    license: 'test',
    technicalName: technicalName,
    downloadSources: [
      LocalModelDownloadSource(
        name: '测试源',
        uri: Uri.parse('https://example.test/$id.tar.bz2'),
      ),
    ],
    archiveByteCount: archive.length,
    archiveSha256: archiveHash,
    files: files,
  );

  return LocalModelManager(
    catalog: [
      LocalModelManifest(
        id: lightweightRealtimeModelId,
        version: 'test-v1',
        name: '普通话 · 轻量',
        description: '测试模型',
        kind: LocalModelKind.realtime,
        languages: const ['普通话'],
        qualityLabel: '轻量',
        installedByteCount: 4,
        minimumMemoryBytes: 1,
        license: 'test',
        bundled: true,
        files: [
          file('encoder'),
          file('decoder'),
          file('joiner'),
          file('tokens'),
        ],
      ),
      downloadable(
        id: senseVoiceRefinementModelId,
        name: '多语种精修',
        technicalName: 'SenseVoice Small · 本地运行',
        kind: LocalModelKind.refinement,
        files: [file('model'), file('tokens')],
      ),
      downloadable(
        id: balancedRealtimeModelId,
        name: '普通话 · 均衡',
        kind: LocalModelKind.realtime,
        files: [
          file('encoder'),
          file('decoder'),
          file('joiner'),
          file('tokens'),
        ],
      ),
    ],
    rootResolver: () async => root,
    downloader: _WidgetModelDownloader(archive),
    extractor: _WidgetModelExtractor(payloads),
    assetSource: _WidgetModelAssetSource(payloads),
    storageProbe: const _WidgetModelStorageProbe(),
  );
}

class MissingRealtimeModel extends LocalModelManager {
  final model = OfficialLocalModelCatalog.models.singleWhere(
    (m) => m.id == bilingualRealtimeModelId,
  );
  late LocalModelInstallState state = LocalModelInstallState(
    manifest: model,
    phase: LocalModelInstallPhase.unavailable,
  );
  int downloads = 0;
  int checks = 0;
  Completer<void>? _transfer;
  @override
  Future<void> initialize() async {}
  @override
  bool get hasOperation => state.busy;
  @override
  LocalModelManagerSnapshot get snapshot => LocalModelManagerSnapshot(
    initialized: true,
    activeRealtimeModelId: model.id,
    models: [state],
    refinementSuggestionDismissed: true,
  );
  @override
  Future<LocalModelInstallState?> missingSelectedRealtimeModel() async {
    checks++;
    return state.installed ? null : state;
  }

  @override
  Future<void> download(String modelId) {
    expect(modelId, model.id);
    expect(_transfer, isNull);
    downloads++;
    _transfer = Completer<void>();
    state = LocalModelInstallState(
      manifest: model,
      phase: LocalModelInstallPhase.downloading,
      downloadedBytes: model.downloadByteCount * 2 ~/ 5,
    );
    notifyListeners();
    return _transfer!.future;
  }

  void failDownload() {
    const reason = '连接中断';
    state = state.copyWith(
      phase: LocalModelInstallPhase.failed,
      message: reason,
    );
    _transfer!.completeError(const LocalModelOperationException(reason));
    _transfer = null;
    notifyListeners();
  }

  void finishDownload() {
    state = LocalModelInstallState(
      manifest: model,
      phase: LocalModelInstallPhase.active,
      downloadedBytes: model.downloadByteCount,
    );
    _transfer!.complete();
    _transfer = null;
    notifyListeners();
  }
}

class _WidgetModelDownloader implements LocalModelArtifactDownloader {
  const _WidgetModelDownloader(this.bytes);

  final List<int> bytes;

  @override
  Future<void> download({
    required Uri uri,
    required File destination,
    required int expectedBytes,
    required LocalModelCancellation cancellation,
    required ValueChanged<int> onProgress,
  }) async {
    await destination.writeAsBytes(bytes, flush: true);
    onProgress(bytes.length);
  }
}

class _WidgetModelExtractor implements LocalModelArchiveExtractor {
  const _WidgetModelExtractor(this.payloads);

  final Map<String, List<int>> payloads;

  @override
  Future<void> extract({
    required File archive,
    required Directory destination,
    required LocalModelManifest manifest,
    required LocalModelDownloadArtifact artifact,
  }) async {
    for (final file in manifest.files.where(
      (file) => file.artifactId == artifact.id,
    )) {
      await File(
        '${destination.path}/${file.archivePath}',
      ).writeAsBytes(payloads[file.archivePath]!, flush: true);
    }
  }
}

class _WidgetModelAssetSource implements LocalModelAssetSource {
  const _WidgetModelAssetSource(this.payloads);

  final Map<String, List<int>> payloads;

  @override
  Future<void> copyAsset(String assetPath, File destination) => destination
      .writeAsBytes(payloads[assetPath.split('/').last]!, flush: true);
}

class _WidgetModelStorageProbe implements LocalModelStorageProbe {
  const _WidgetModelStorageProbe();

  @override
  Future<void> prepareStorage(String path) async {}

  @override
  Future<int?> availableBytes(String path) async => 1024 * 1024 * 1024;
}

class WidgetModelSwitcher implements RealtimeModelRuntimeSwitcher {
  @override
  Future<void> resetRealtimeModel() async {}

  final List<String> modelIds = [];

  @override
  Future<void> switchToRealtimeModel(RealtimeModelFiles candidate) async {
    modelIds.add(candidate.modelId);
  }
}
