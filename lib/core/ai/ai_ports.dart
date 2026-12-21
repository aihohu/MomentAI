import 'ai_models.dart';

abstract interface class AiCredentialStore {
  Future<AiCredentialCatalog> read();
  Future<void> save(AiCredentialCatalog catalog);
  Future<void> delete();
}

extension AiModelCatalogReader on AiCredentialStore {
  Future<AiModelCatalog> readModels() async => (await read()).models;
}

abstract interface class MigratedAiCredentialStore
    implements AiCredentialStore {
  Future<void> saveAfterRemoval(
    AiCredentialCatalog before,
    AiCredentialCatalog after,
    String removedId,
  );
}

abstract interface class AiDocumentStore {
  Future<AiDocument> read(String sessionId);
  Future<void> save(AiDocument document);
}

/// Writers compare their own last successful read, independent of other readers.
abstract interface class VersionedAiDocumentStore implements AiDocumentStore {
  Future<void> saveIfUnchanged(AiDocument expected, AiDocument next);
}

class AiDocumentChanged extends AiFailure {
  AiDocumentChanged(this.latest, super.message);
  final AiDocument latest;
}

final _catalogWrites = Expando<Future<void>>('catalog writes');

/// Settings, record consent and migration share one read-modify-write sequence.
Future<AiCredentialCatalog> updateAiCatalog(
  AiCredentialStore store,
  AiCredentialCatalog Function(AiCredentialCatalog) edit, {
  String? removedId,
}) {
  final previous = _catalogWrites[store] ?? Future<void>.value();
  final update = previous.then((_) async {
    final before = await store.read();
    final next = edit(before);
    if (removedId != null && store is MigratedAiCredentialStore) {
      await store.saveAfterRemoval(before, next, removedId);
    } else {
      await store.save(next);
    }
    return next;
  });
  _catalogWrites[store] = update.then<void>(
    (_) {},
    onError: (Object _, StackTrace _) {},
  );
  return update;
}
