import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:archive/archive_io.dart';
import 'package:flutter/services.dart';
import 'package:momentai/l10n/app_localization.dart';

import 'local_model_failure.dart';
import 'local_model_manifest.dart';

abstract interface class LocalModelArchiveExtractor {
  Future<void> extract({
    required File archive,
    required Directory destination,
    required LocalModelManifest manifest,
    required LocalModelDownloadArtifact artifact,
  });
}

class TarBzip2LocalModelArchiveExtractor implements LocalModelArchiveExtractor {
  const TarBzip2LocalModelArchiveExtractor();

  @override
  Future<void> extract({
    required File archive,
    required Directory destination,
    required LocalModelManifest manifest,
    required LocalModelDownloadArtifact artifact,
  }) => Isolate.run(
    () => _extractTarBzip2Model(
      archive.path,
      destination.path,
      artifact.archiveRoot ?? manifest.id,
      {
        for (final file in manifest.files)
          if (file.artifactId == artifact.id) file.archivePath: file.byteCount,
      },
    ),
  );
}

Future<void> _extractTarBzip2Model(
  String archivePath,
  String destinationPath,
  String archiveRoot,
  Map<String, int> expectedFiles,
) async {
  final destination = Directory(destinationPath);
  await destination.create(recursive: true);
  final temporaryTar = File('$destinationPath/.payload.tar');
  InputFileStream? compressed;
  OutputFileStream? uncompressed;
  InputFileStream? tarInput;
  try {
    compressed = InputFileStream(archivePath);
    uncompressed = OutputFileStream(temporaryTar.path);
    BZip2Decoder().decodeBuffer(compressed, output: uncompressed, verify: true);
    await compressed.close();
    compressed = null;
    await uncompressed.close();
    uncompressed = null;

    tarInput = InputFileStream(temporaryTar.path);
    final decoded = TarDecoder().decodeBuffer(tarInput);
    final extracted = <String>{};
    for (final entry in decoded.files) {
      final name = entry.name;
      if (name.contains('\\') ||
          name.startsWith('/') ||
          name.split('/').any((part) => part == '..')) {
        throw LocalModelIntegrityException(
          l10n.theModelArchiveContainsAnUnsafePath,
        );
      }
      if (entry.isSymbolicLink) {
        throw LocalModelIntegrityException(
          l10n.symbolicLinksAreNotAllowedInModel,
        );
      }
      for (final expected in expectedFiles.entries) {
        if (name != '$archiveRoot/${expected.key}') continue;
        if (!entry.isFile || entry.size != expected.value) {
          throw LocalModelIntegrityException(
            l10n.unexpectedModelFileSize(expected.key),
          );
        }
        if (!extracted.add(expected.key)) {
          throw LocalModelIntegrityException(
            l10n.duplicateFileInModelArchive(expected.key),
          );
        }
        final output = OutputFileStream('$destinationPath/${expected.key}');
        entry.writeContent(output);
        await output.close();
      }
    }
    final missing = expectedFiles.keys.where(
      (name) => !extracted.contains(name),
    );
    if (missing.isNotEmpty) {
      throw LocalModelIntegrityException(
        l10n.missingFileInModelArchive(missing.join('、')),
      );
    }
  } finally {
    await compressed?.close();
    await uncompressed?.close();
    await tarInput?.close();
    if (await temporaryTar.exists()) await temporaryTar.delete();
  }
}

abstract interface class LocalModelAssetSource {
  Future<void> copyAsset(String assetPath, File destination);
}

class BundleLocalModelAssetSource implements LocalModelAssetSource {
  const BundleLocalModelAssetSource();

  @override
  Future<void> copyAsset(String assetPath, File destination) async {
    final data = await rootBundle.load(assetPath);
    final bytes = data.buffer.asUint8List(
      data.offsetInBytes,
      data.lengthInBytes,
    );
    await destination.parent.create(recursive: true);
    await destination.writeAsBytes(bytes, flush: true);
  }
}

abstract interface class LocalModelStorageProbe {
  Future<void> prepareStorage(String path);

  Future<int?> availableBytes(String path);
}

class PlatformLocalModelStorageProbe implements LocalModelStorageProbe {
  const PlatformLocalModelStorageProbe();

  static const _channel = MethodChannel('momentai/model_center');

  @override
  Future<void> prepareStorage(
    String path, {
    bool verifyBackupExclusion = false,
  }) => _channel.invokeMethod<void>('prepareModelStorage', {
    'path': path,
    if (verifyBackupExclusion) 'verifyBackupExclusion': true,
  });

  @override
  Future<int?> availableBytes(String path) async {
    final value = await _channel.invokeMethod<Object?>(
      'availableStorageBytes',
      {'path': path},
    );
    return switch (value) {
      int bytes => bytes,
      num bytes => bytes.round(),
      _ => null,
    };
  }
}

Future<void> writeModelJsonAtomically(
  File destination,
  Map<String, Object?> value,
) async {
  final temporary = File('${destination.path}.part');
  await temporary.parent.create(recursive: true);
  await temporary.writeAsString('${jsonEncode(value)}\n', flush: true);
  try {
    await temporary.rename(destination.path);
  } on FileSystemException {
    final backup = File('${destination.path}.previous');
    if (await backup.exists()) await backup.delete();
    if (await destination.exists()) await destination.rename(backup.path);
    try {
      await temporary.rename(destination.path);
      if (await backup.exists()) await backup.delete();
    } catch (_) {
      if (!await destination.exists() && await backup.exists()) {
        await backup.rename(destination.path);
      }
      rethrow;
    }
  }
}
