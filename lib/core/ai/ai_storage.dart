import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:momentai/l10n/app_localization.dart';

import 'ai_models.dart';
import 'ai_ports.dart';

/// Credentials stay in OS secure storage, never in Session data or exports.
class SecureAiCredentialStore implements MigratedAiCredentialStore {
  SecureAiCredentialStore({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            iOptions: IOSOptions(
              accountName: 'org.hohu.momentai.ai',
              accessibility: KeychainAccessibility.unlocked_this_device,
              synchronizable: false,
            ),
            aOptions: AndroidOptions(
              storageNamespace: 'momentai_ai',
              resetOnError: false,
              migrateWithBackup: true,
            ),
          );
  static const storageKey = 'momentai.ai.credentials.v2';
  static const legacyStorageKey = 'momentai.ai.credentials.v1';
  final FlutterSecureStorage _storage;

  @override
  Future<AiCredentialCatalog> read() async {
    try {
      final raw = await _storage.read(key: storageKey);
      if (raw != null) return _decodeCatalog(raw);
      final legacy = await _storage.read(key: legacyStorageKey);
      if (legacy == null) return AiCredentialCatalog.empty();
      return _decodeLegacy(legacy);
    } on AiFailure {
      rethrow;
    } catch (_) {
      throw AiFailure(l10n.couldNotReadSecureStorageUnlockYour);
    }
  }

  AiCredentialCatalog _decodeCatalog(String raw) {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    if (map['schemaVersion'] != 2) {
      throw AiFailure(l10n.unsupportedAiSettingsVersionExistingSecureData);
    }
    return AiCredentialCatalog(
      services: (map['services'] as List).map((value) {
        final item = Map<String, dynamic>.from(value as Map);
        return AiServiceCredentials(
          AiServiceProfile.fromMap(
            Map<String, dynamic>.from(item['service'] as Map),
          ),
          item['apiKey'] as String,
        );
      }),
      defaultSummaryServiceId: map['defaultSummaryServiceId'] as String?,
      defaultSummaryModelId: map['defaultSummaryModelId'] as String?,
      defaultChatServiceId: map['defaultChatServiceId'] as String?,
      defaultChatModelId: map['defaultChatModelId'] as String?,
      remoteProcessingConsentVersion:
          map['remoteProcessingConsentVersion'] as int? ?? 0,
    );
  }

  AiCredentialCatalog _decodeLegacy(String raw) {
    final map = jsonDecode(raw) as Map<String, dynamic>;
    final configuration = AiConfiguration.fromMap(
      Map<String, dynamic>.from(map['configuration'] as Map),
    );
    final model = AiModelProfile(
      id: 'migrated-model-v1',
      name: configuration.model,
      modelId: configuration.model,
      outputTokenLimit: configuration.outputTokenLimit,
      tokenLimitParameter: configuration.tokenLimitParameter,
      includeUsage: configuration.includeUsage,
    );
    final service = AiServiceCredentials(
      AiServiceProfile(
        id: 'migrated-service-v1',
        name: 'OpenAI Compatible',
        apiKind: AiApiKind.openAiCompatible,
        baseUrl: configuration.baseUrl,
        models: [model],
      ),
      map['apiKey'] as String,
    );
    return AiCredentialCatalog(
      services: [service],
      defaultSummaryServiceId: service.service.id,
      defaultSummaryModelId: model.id,
      defaultChatServiceId: service.service.id,
      defaultChatModelId: model.id,
    );
  }

  @override
  Future<void> save(AiCredentialCatalog catalog) async {
    try {
      final value = jsonEncode({
        'schemaVersion': 2,
        'services': catalog.services
            .map(
              (item) => {
                'service': item.service.toMap(),
                'apiKey': item.apiKey,
              },
            )
            .toList(),
        'defaultSummaryServiceId': catalog.defaultSummaryServiceId,
        'defaultSummaryModelId': catalog.defaultSummaryModelId,
        'defaultChatServiceId': catalog.defaultChatServiceId,
        'defaultChatModelId': catalog.defaultChatModelId,
        'remoteProcessingConsentVersion':
            catalog.remoteProcessingConsentVersion,
      });
      await _storage.write(key: storageKey, value: value);
      if (await _storage.read(key: storageKey) != value) {
        throw StateError('readback');
      }
      // The v1 value intentionally remains as a non-destructive fallback.
    } catch (_) {
      throw AiFailure(l10n.couldNotSaveSecurelyTryAgainThe);
    }
  }

  @override
  Future<void> saveAfterRemoval(
    AiCredentialCatalog before,
    AiCredentialCatalog after,
    String removedId,
  ) async {
    final removed = before.services
        .where((s) => s.service.id == removedId)
        .firstOrNull;
    if (removedId != 'migrated-service-v1' ||
        removed == null ||
        after.services.any((s) => s.service.id == removedId)) {
      return save(after);
    }
    final String? raw;
    try {
      raw = await _storage.read(key: legacyStorageKey);
    } catch (_) {
      throw AiFailure(l10n.couldNotReadSecureStorageUnlockYour);
    }
    if (raw == null || !_matchesMigration(removed, raw)) return save(after);

    // Never delete the fallback until the replacement catalog is durable.
    // Keep the migrated entry available to retry a failed explicit deletion.
    try {
      await save(after);
      if (await _storage.read(key: legacyStorageKey) != raw) {
        throw AiFailure(l10n.aiConnectionChanged);
      }
      await _storage.delete(key: legacyStorageKey);
      if (await _storage.containsKey(key: legacyStorageKey)) {
        throw StateError('delete');
      }
    } catch (error) {
      await save(before);
      if (error is AiFailure) rethrow;
      throw AiFailure(l10n.couldNotDeleteCredentialsFromSecureStorage);
    }
  }

  bool _matchesMigration(AiServiceCredentials removed, String raw) {
    try {
      final legacy = _decodeLegacy(raw).services.single;
      final current = removed.service, original = legacy.service;
      final model = original.models.single;
      return removed.apiKey == legacy.apiKey &&
          current.id == original.id &&
          current.apiKind == original.apiKind &&
          current.baseUrl == original.baseUrl &&
          current.models.any(
            (m) => m.id == model.id && m.modelId == model.modelId,
          );
    } catch (_) {
      // Unknown or unrelated old data must survive.
      return false;
    }
  }

  @override
  Future<void> delete() async {
    try {
      await _storage.delete(key: storageKey);
      await _storage.delete(key: legacyStorageKey);
      if (await _storage.containsKey(key: storageKey) ||
          await _storage.containsKey(key: legacyStorageKey)) {
        throw StateError('delete');
      }
    } catch (_) {
      throw AiFailure(l10n.couldNotDeleteCredentialsFromSecureStorage);
    }
  }
}

/// Additive derived data in an existing Session. Never creates a Session directory.
/// The v1 file remains untouched; successful writes use a separate v2 file.
class FileAiDocumentStore implements VersionedAiDocumentStore {
  FileAiDocumentStore(this.directory);
  final String directory;
  static const fileName = 'ai_workspace_v2.json';
  static const legacyFileName = 'ai_workspace_v1.json';
  static const maxBytes = 8 * 1024 * 1024;
  File get _file => File('$directory/$fileName');
  File get _legacyFile => File('$directory/$legacyFileName');

  Future<void> _checkDirectory() async {
    if (await FileSystemEntity.type(directory, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw AiFailure(l10n.theRecordingFolderIsUnavailableAiResults);
    }
    for (final file in [_file, _legacyFile]) {
      final type = await FileSystemEntity.type(file.path, followLinks: false);
      if (type != FileSystemEntityType.notFound &&
          type != FileSystemEntityType.file) {
        throw AiFailure(l10n.invalidAiDataPathWritingStopped);
      }
    }
  }

  @override
  Future<AiDocument> read(String sessionId) async {
    try {
      await _checkDirectory();
      final source = await _file.exists()
          ? _file
          : await _legacyFile.exists()
          ? _legacyFile
          : null;
      if (source == null) return AiDocument(sessionId, const []);
      if (await source.length() > maxBytes) throw StateError('size');
      return AiDocument.fromMap(
        jsonDecode(await source.readAsString()) as Map<String, dynamic>,
        sessionId,
      );
    } on AiFailure {
      rethrow;
    } catch (_) {
      throw AiFailure(l10n.couldNotReadLocalAiDataExisting);
    }
  }

  // Serialize the check and rename across independent windows in this isolate.
  static Future<void> _pendingWrite = Future.value();

  @override
  Future<void> saveIfUnchanged(AiDocument expected, AiDocument next) =>
      _enqueueWrite(next, expected);

  @override
  Future<void> save(AiDocument document) => _enqueueWrite(document, null);

  Future<void> _enqueueWrite(AiDocument document, AiDocument? expected) {
    final operation = _pendingWrite.then((_) async {
      if (expected != null) {
        final current = await read(document.sessionId);
        if (jsonEncode(current.toMap()) != jsonEncode(expected.toMap())) {
          throw AiDocumentChanged(current, l10n.chatHistoryChanged);
        }
      }
      await _write(document);
    });
    _pendingWrite = operation.catchError((Object _) {});
    return operation;
  }

  Future<void> _write(AiDocument document) async {
    final partial = File('$directory/.$fileName.${newAiId()}.part');
    try {
      await _checkDirectory();
      final bytes = utf8.encode(jsonEncode(document.toMap()));
      if (bytes.length > maxBytes) {
        throw AiFailure(l10n.aiHistoryIsTooLargeDeleteUnneeded);
      }
      await partial.writeAsBytes(bytes, flush: true);
      await _checkDirectory();
      await partial.rename(_file.path);
    } on AiFailure {
      rethrow;
    } catch (_) {
      throw AiFailure(l10n.aiResultsHaveNotBeenSavedCheck);
    } finally {
      try {
        if (await partial.exists()) await partial.delete();
      } catch (_) {
        /* A failed temporary-file cleanup must not mask save status. */
      }
    }
  }
}

/// Account-independent chat history, outside every recording and its archive.
/// App windows in this isolate serialize compare-and-save to protect newer edits.
class AppChatDocumentStore implements AiDocumentStore {
  AppChatDocumentStore(this.supportDirectory, {this.prepareDirectory});
  final Future<Directory> Function() supportDirectory;
  final Future<void> Function(String path)? prepareDirectory;
  static Future<void> _pending = Future.value();
  Digest? _revision;

  Future<T> _serialized<T>(Future<T> Function() body) {
    final operation = _pending.then((_) => body());
    _pending = operation.then<void>(
      (_) {},
      onError: (Object _, StackTrace _) {},
    );
    return operation;
  }

  Future<FileAiDocumentStore> _open() async {
    final root = await supportDirectory();
    final directory = Directory('${root.path}/momentai_chat');
    await directory.create(recursive: true);
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      throw AiFailure(l10n.invalidAiDataPathWritingStopped);
    }
    // On iOS set the platform backup exclusion before writing any chat bytes.
    await prepareDirectory?.call(directory.path);
    return FileAiDocumentStore(directory.path);
  }

  Digest _digest(AiDocument document) =>
      sha256.convert(utf8.encode(jsonEncode(document.toMap())));

  @override
  Future<AiDocument> read(String sessionId) => _serialized(() async {
    final store = await _open();
    final document = await store.read(sessionId);
    _revision = _digest(document);
    return document;
  });

  @override
  Future<void> save(AiDocument document) => _serialized(() async {
    final store = await _open();
    final current = await store.read(document.sessionId);
    if (_digest(current) != _revision) throw AiFailure(l10n.chatHistoryChanged);
    await store.save(document);
    _revision = _digest(document);
  });
}
