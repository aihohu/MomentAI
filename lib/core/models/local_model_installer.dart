import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:momentai/l10n/app_localization.dart';

import 'local_model_failure.dart';
import 'local_model_manifest.dart';
import 'local_model_storage.dart';

/// Owns staging, integrity checks and atomic publication under one model root.
/// Runtime selection is persisted separately, after the runtime accepts it.
class LocalModelInstaller {
  LocalModelInstaller(this.root, this._extractor, this._assetSource);

  final Directory root;
  final LocalModelArchiveExtractor _extractor;
  final LocalModelAssetSource _assetSource;
  final _verifiedRealtimeFiles = <String, List<(DateTime, DateTime)>>{};

  Future<void> cleanStaging() async {
    final staging = Directory('${root.path}/staging');
    if (await staging.exists()) {
      await staging.delete(recursive: true);
    }
    await staging.create(recursive: true);
  }

  Future<void> ensureBundledModel(
    LocalModelManifest manifest, {
    bool force = false,
  }) async {
    if (!force && await hasValidInstallMarker(manifest)) {
      return;
    }
    final staging = Directory(
      '${root.path}/staging/${manifest.id}-${DateTime.now().microsecondsSinceEpoch}',
    );
    await staging.create(recursive: true);
    try {
      for (final file in manifest.files) {
        final assetPath = file.assetPath;
        if (assetPath == null) {
          throw LocalModelOperationException(
            l10n.missingBundledModelAsset(file.archivePath),
          );
        }
        await _assetSource.copyAsset(
          assetPath,
          File('${staging.path}/${file.archivePath}'),
        );
      }
      await _publish(staging, manifest);
    } catch (_) {
      if (await staging.exists()) await staging.delete(recursive: true);
      rethrow;
    }
  }

  Future<Map<String, String>> installedPaths(
    LocalModelManifest manifest, {
    required bool fullHash,
    bool reuseRealtimeHash = false,
  }) async {
    await verifyInstalledFiles(
      manifest,
      fullHash: fullHash,
      reuseRealtimeHash: reuseRealtimeHash,
    );
    final directory = _installationDirectory(manifest);
    return {
      for (final file in manifest.files)
        file.logicalName: '${directory.path}/${file.archivePath}',
    };
  }

  Future<void> verifyArtifact(
    File file,
    LocalModelDownloadArtifact artifact,
  ) async {
    final actualBytes = await file.length();
    if (actualBytes != artifact.byteCount) {
      throw LocalModelIntegrityException(
        l10n.theDownloadedModelSizeDoesNotMatch,
      );
    }
    final actualHash = await _fileSha256(file);
    if (actualHash != artifact.sha256) {
      throw LocalModelIntegrityException(
        l10n.theDownloadedModelFailedShaVerification,
      );
    }
  }

  Future<void> installDownload(
    LocalModelManifest manifest, {
    required void Function(Duration elapsed, int bytes, bool verifying)
    onProgress,
  }) async {
    final staging = Directory(
      '${root.path}/staging/${manifest.id}-${DateTime.now().microsecondsSinceEpoch}',
    );
    await staging.create(recursive: true);
    final watch = Stopwatch()..start();
    var verifying = false;
    var observedBytes = 0;
    var checking = false;
    var finished = false;
    Future<void> report() async {
      if (checking || finished) return;
      checking = true;
      try {
        final payload = File('${staging.path}/.payload.tar');
        if (await payload.exists()) observedBytes = await payload.length();
        if (finished) return;
        onProgress(watch.elapsed, observedBytes, verifying);
      } on FileSystemException {
        // The extractor may remove its temporary tar.
      } finally {
        checking = false;
      }
    }

    await report();
    final progressTimer = Timer.periodic(
      const Duration(seconds: 1),
      (_) => unawaited(report()),
    );
    try {
      for (final artifact in manifest.artifacts) {
        final part = downloadFile(manifest, artifact);
        await verifyArtifact(part, artifact);
        switch (artifact.format) {
          case LocalModelArtifactFormat.tarBzip2:
            await _extractor.extract(
              archive: part,
              destination: staging,
              manifest: manifest,
              artifact: artifact,
            );
            break;
          case LocalModelArtifactFormat.directFile:
            final installPath = artifact.installPath;
            if (installPath == null || !_isSafeRelativePath(installPath)) {
              throw LocalModelIntegrityException(
                l10n.theModelFileHasNoSafeInstallation,
              );
            }
            final output = File('${staging.path}/$installPath');
            await output.parent.create(recursive: true);
            await part.openRead().pipe(output.openWrite());
            break;
        }
      }
      verifying = true;
      await report();
      await _publish(staging, manifest);
    } catch (_) {
      if (await staging.exists()) await staging.delete(recursive: true);
      rethrow;
    } finally {
      finished = true;
      progressTimer.cancel();
      watch.stop();
    }
  }

  Future<void> _publish(Directory staging, LocalModelManifest manifest) async {
    await _verifyFilesInDirectory(staging, manifest, fullHash: true);
    await _writeInstallMarker(staging, manifest);
    await _commitInstallation(staging, manifest);
  }

  Future<void> _commitInstallation(
    Directory staging,
    LocalModelManifest manifest,
  ) async {
    final finalDirectory = _installationDirectory(manifest);
    await finalDirectory.parent.create(recursive: true);
    if (await finalDirectory.exists()) {
      final quarantine = Directory(
        '${finalDirectory.path}.invalid-${DateTime.now().microsecondsSinceEpoch}',
      );
      await finalDirectory.rename(quarantine.path);
      try {
        await staging.rename(finalDirectory.path);
        await quarantine.delete(recursive: true);
      } catch (_) {
        if (!await finalDirectory.exists() && await quarantine.exists()) {
          await quarantine.rename(finalDirectory.path);
        }
        rethrow;
      }
      return;
    }
    await staging.rename(finalDirectory.path);
  }

  Future<void> _writeInstallMarker(
    Directory directory,
    LocalModelManifest manifest,
  ) => writeModelJsonAtomically(File('${directory.path}/install.json'), {
    'schemaVersion': 1,
    'catalogSchemaVersion': OfficialLocalModelCatalog.schemaVersion,
    'modelId': manifest.id,
    'version': manifest.version,
    'archiveSha256': manifest.archiveSha256,
    'artifacts': [
      for (final artifact in manifest.artifacts)
        {
          'id': artifact.id,
          'byteCount': artifact.byteCount,
          'sha256': artifact.sha256,
        },
    ],
    'installedAt': DateTime.now().toUtc().toIso8601String(),
    'files': [
      for (final file in manifest.files)
        {
          'path': file.archivePath,
          'byteCount': file.byteCount,
          'sha256': file.sha256,
        },
    ],
  });

  Future<bool> hasValidInstallMarker(LocalModelManifest manifest) =>
      _verifyDirectoryMarker(_installationDirectory(manifest), manifest);

  Future<bool> _verifyDirectoryMarker(
    Directory directory,
    LocalModelManifest manifest,
  ) async {
    if (!await directory.exists()) return false;
    final marker = File('${directory.path}/install.json');
    if (!await marker.exists()) return false;
    try {
      final decoded = jsonDecode(await marker.readAsString());
      if (decoded is! Map) return false;
      if (decoded['schemaVersion'] != 1 ||
          decoded['modelId'] != manifest.id ||
          decoded['version'] != manifest.version) {
        return false;
      }
      if (manifest.downloadArtifacts.isEmpty) {
        if (decoded['archiveSha256'] != manifest.archiveSha256) return false;
      } else if (!_markerArtifactsMatch(decoded['artifacts'], manifest)) {
        return false;
      }
      await _verifyFilesInDirectory(directory, manifest, fullHash: false);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> verifyInstalledFiles(
    LocalModelManifest manifest, {
    required bool fullHash,
    bool reuseRealtimeHash = false,
  }) async {
    final directory = _installationDirectory(manifest);
    if (!await _verifyDirectoryMarker(directory, manifest)) {
      throw LocalModelOperationException(
        l10n.isNotFullyInstalled(manifest.name),
      );
    }
    if (!fullHash) return; // The marker check also verifies all file sizes.
    if (manifest.kind == LocalModelKind.realtime) {
      // Compare the pre-hash stamps so a write during hashing forces a recheck.
      final stamps = await Future.wait([
        for (final file in manifest.files)
          File(
            '${directory.path}/${file.archivePath}',
          ).stat().then((s) => (s.modified, s.changed)),
      ]);
      if (reuseRealtimeHash &&
          listEquals(stamps, _verifiedRealtimeFiles[manifest.id])) {
        return;
      }
      await _verifyFilesInDirectory(directory, manifest, fullHash: true);
      _verifiedRealtimeFiles[manifest.id] = stamps;
    } else {
      await _verifyFilesInDirectory(directory, manifest, fullHash: true);
    }
  }

  Future<void> _verifyFilesInDirectory(
    Directory directory,
    LocalModelManifest manifest, {
    required bool fullHash,
  }) async {
    for (final expected in manifest.files) {
      final file = File('${directory.path}/${expected.archivePath}');
      if (!await file.exists() || await file.length() != expected.byteCount) {
        throw LocalModelIntegrityException(
          l10n.modelFileIsMissingOrHasAn(expected.archivePath),
        );
      }
      if (fullHash && await _fileSha256(file) != expected.sha256) {
        throw LocalModelIntegrityException(
          l10n.modelFileFailedShaVerification(expected.archivePath),
        );
      }
    }
  }

  File downloadFile(
    LocalModelManifest manifest,
    LocalModelDownloadArtifact artifact,
  ) {
    final name = manifest.downloadArtifacts.isEmpty
        ? artifact.fileName
        : '${manifest.id}-${manifest.version}-${artifact.id}-${artifact.fileName}';
    return File('${root.path}/downloads/$name.part');
  }

  Future<int> downloadedBytes(LocalModelManifest manifest) async {
    var total = 0;
    for (final artifact in manifest.artifacts) {
      final part = downloadFile(manifest, artifact);
      if (!await part.exists()) continue;
      final length = await part.length();
      if (length <= artifact.byteCount) total += length;
    }
    return total;
  }

  Future<void> deleteDownloads(LocalModelManifest manifest) async {
    for (final artifact in manifest.artifacts) {
      final part = downloadFile(manifest, artifact);
      if (await part.exists()) await part.delete();
    }
  }

  Directory _installationDirectory(LocalModelManifest manifest) => Directory(
    '${root.path}/installed/${manifest.id}/${manifest.installationName}',
  );

  Future<void> remove(LocalModelManifest manifest) async {
    final directory = _installationDirectory(manifest);
    if (await directory.exists()) await directory.delete(recursive: true);
    await deleteDownloads(manifest);
  }
}

bool _isSafeRelativePath(String value) =>
    value.isNotEmpty &&
    !value.startsWith('/') &&
    !value.contains('\\') &&
    !value.split('/').any((part) => part.isEmpty || part == '..');

bool _markerArtifactsMatch(Object? value, LocalModelManifest manifest) {
  if (value is! List || value.length != manifest.artifacts.length) return false;
  final actual = <String, Map<Object?, Object?>>{};
  for (final item in value) {
    if (item is! Map) return false;
    final id = item['id']?.toString();
    if (id == null || actual.containsKey(id)) return false;
    actual[id] = item;
  }
  for (final artifact in manifest.artifacts) {
    final item = actual[artifact.id];
    if (item == null ||
        item['byteCount'] != artifact.byteCount ||
        item['sha256'] != artifact.sha256) {
      return false;
    }
  }
  return true;
}

Future<String> _fileSha256(File file) async =>
    (await sha256.bind(file.openRead()).first).toString();
