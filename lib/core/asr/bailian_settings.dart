import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../ai/ai_models.dart' show newAiId;

const bailianModel = 'fun-asr-realtime';
const bailianParaformerModel = 'paraformer-realtime-v2';
const defaultBailianEndpoint =
    'wss://dashscope.aliyuncs.com/api-ws/v1/inference';

enum BailianRegion { beijing, singapore }

// Explicit values map to Paraformer's language_hints. Auto omits the field.
enum BailianLanguage { auto, zh, en, ja, yue, ko, de, fr, ru }

/// Parsed once for display, model selection and credential validation.
class BailianEndpointInfo {
  const BailianEndpointInfo._(this.endpoint, this.region, this.workspaceId);

  final Uri endpoint;
  final BailianRegion region;
  final String? workspaceId;

  List<String> get supportedModelIds => region == BailianRegion.beijing
      ? const [bailianModel, bailianParaformerModel]
      : const [bailianModel];

  static final _workspaceHost = RegExp(
    r'^([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)\.(cn-beijing|ap-southeast-1)\.maas\.aliyuncs\.com$',
  );

  static BailianEndpointInfo? parse(String input) {
    final text = input.trim();
    if (text.isEmpty || RegExp(r'\s').hasMatch(text)) return null;
    final uri = Uri.tryParse(text.contains('://') ? text : 'https://$text');
    if (uri == null ||
        !{'https', 'wss'}.contains(uri.scheme) ||
        uri.userInfo.isNotEmpty ||
        uri.hasPort ||
        uri.hasQuery ||
        uri.hasFragment ||
        !{
          '',
          '/api-ws/v1/inference',
          '/api/v1',
          '/compatible-mode/v1',
        }.contains(uri.path.replaceFirst(RegExp(r'/$'), ''))) {
      return null;
    }
    final host = uri.host;
    final match = _workspaceHost.firstMatch(host);
    final workspace = match?.group(1);
    // Trial and subscription domains are separate products, not workspace IDs.
    if (workspace == 'trial' || workspace == 'token-plan') return null;
    final region = switch (host) {
      'dashscope.aliyuncs.com' => BailianRegion.beijing,
      'dashscope-intl.aliyuncs.com' => BailianRegion.singapore,
      _ => switch (match?.group(2)) {
        'cn-beijing' => BailianRegion.beijing,
        'ap-southeast-1' => BailianRegion.singapore,
        _ => null,
      },
    };
    if (region == null) return null;
    return BailianEndpointInfo._(
      Uri(scheme: 'wss', host: host, path: '/api-ws/v1/inference'),
      region,
      workspace,
    );
  }
}

Uri? bailianEndpoint(String input) =>
    BailianEndpointInfo.parse(input)?.endpoint;

class BailianConfirmationChanged implements Exception {
  const BailianConfirmationChanged();
}

class BailianConnection {
  const BailianConnection(
    this.endpoint,
    this.key, {
    this.modelId = bailianModel,
    this.serviceId = 'legacy-service',
    this.profileId = 'legacy-model',
    this.alias = '',
    this.serviceName = '',
    this.temporarySelection = false,
    this.language = BailianLanguage.auto,
  });
  final Uri endpoint;
  final String key;
  final String modelId, serviceId, profileId, alias, serviceName;
  final bool temporarySelection;
  final BailianLanguage language;
  String get displayName => alias.isEmpty ? modelId : alias;

  bool matches(BailianConnection? other) =>
      _sameDestination(other) && language == other?.language;

  bool _sameDestination(BailianConnection? other) =>
      other != null &&
      serviceId == other.serviceId &&
      profileId == other.profileId &&
      endpoint == other.endpoint &&
      modelId == other.modelId &&
      key == other.key;
}

class BailianSpeechModel {
  const BailianSpeechModel(
    this.id,
    this.modelId,
    this.name, {
    BailianLanguage language = BailianLanguage.auto,
  }) : language = modelId == bailianParaformerModel
           ? language
           : BailianLanguage.auto;
  final String id, modelId, name;
  final BailianLanguage language;

  factory BailianSpeechModel.fromMap(Map data) {
    final code =
        data['language'] ?? (data['preferCantonese'] == true ? 'yue' : null);
    return BailianSpeechModel(
      data['id'] as String,
      data['modelId'] as String,
      data['name'] as String,
      language:
          BailianLanguage.values.asNameMap()[code] ?? BailianLanguage.auto,
    );
  }

  String get displayName => name.isEmpty ? modelId : name;
  Map<String, Object> toMap() => {
    'id': id,
    'modelId': modelId,
    'name': name,
    if (language != BailianLanguage.auto) 'language': language.name,
  };
}

class BailianAccount {
  BailianAccount(
    this.id,
    this.name,
    this.endpoint,
    this.key,
    Iterable<BailianSpeechModel> members,
  ) : models = List.unmodifiable(members) {
    final info = BailianEndpointInfo.parse(endpoint.toString());
    if (id.isEmpty ||
        info == null ||
        info.endpoint != endpoint ||
        key.isEmpty ||
        RegExp(r'\s').hasMatch(key) ||
        models.isEmpty ||
        models.any(
          (m) => m.id.isEmpty || !info.supportedModelIds.contains(m.modelId),
        ) ||
        models.map((m) => m.id).toSet().length != models.length) {
      throw const FormatException();
    }
  }
  final String id, name, key;
  final Uri endpoint;
  final List<BailianSpeechModel> models;
  String get displayName => name.isEmpty ? endpoint.host : name;
  Iterable<BailianSpeechModel> get choices sync* {
    yield* models;
    for (final modelId in BailianEndpointInfo.parse(
      endpoint.toString(),
    )!.supportedModelIds) {
      if (models.any((m) => m.modelId == modelId)) continue;
      var id = 'suggested-$modelId';
      while (models.any((m) => m.id == id)) {
        id += '-';
      }
      yield BailianSpeechModel(id, modelId, '');
    }
  }

  BailianConnection target(
    BailianSpeechModel model, {
    bool temporary = false,
  }) => BailianConnection(
    endpoint,
    key,
    serviceId: id,
    profileId: model.id,
    modelId: model.modelId,
    alias: model.name,
    language: model.language,
    serviceName: name,
    temporarySelection: temporary,
  );
  Map<String, Object> toMap() => {
    'id': id,
    'name': name,
    'endpoint': endpoint.toString(),
    'key': key,
    'models': [for (final m in models) m.toMap()],
  };

  factory BailianAccount.fromMap(Map raw) => BailianAccount(
    raw['id'] as String,
    raw['name'] as String,
    Uri.parse(raw['endpoint'] as String),
    raw['key'] as String,
    [
      for (final m in raw['models'] as List)
        BailianSpeechModel.fromMap(m as Map),
    ],
  );
  factory BailianAccount.fromTarget(BailianConnection c) => BailianAccount(
    c.serviceId,
    c.serviceName,
    c.endpoint,
    c.key,
    [BailianSpeechModel(c.profileId, c.modelId, c.alias, language: c.language)],
  );
}

class BailianSettings extends ChangeNotifier {
  BailianSettings({FlutterSecureStorage? storage})
    : _storage =
          storage ??
          const FlutterSecureStorage(
            iOptions: IOSOptions(
              accountName: 'org.hohu.momentai.speech',
              accessibility: KeychainAccessibility.first_unlock_this_device,
              synchronizable: false,
            ),
            aOptions: AndroidOptions(
              // This namespace is excluded from Android backup and device transfer.
              storageNamespace: 'momentai_ai',
              resetOnError: false,
            ),
          );
  static const _slot = 'momentai.speech.realtime.v1';
  final FlutterSecureStorage _storage;
  List<BailianAccount> _accounts = const [];
  List<BailianAccount> get accounts => _accounts;
  String? _selectedService, _selectedModel;
  BailianAccount? get selectedAccount =>
      _accounts.where((a) => a.id == _selectedService).firstOrNull;
  BailianConnection? get connection {
    final a = selectedAccount;
    final m = a?.models.where((m) => m.id == _selectedModel).firstOrNull;
    return a == null || m == null ? null : a.target(m);
  }

  String accountLabel(BailianAccount account) {
    final peers = accounts
        .where((a) => a.displayName == account.displayName)
        .toList();
    return peers.length < 2
        ? account.displayName
        : '${account.displayName} · ${peers.indexOf(account) + 1}';
  }

  bool isConfirmedTarget(BailianConnection target) {
    if (loadFailed) return false;
    if (!target.temporarySelection) return target.matches(connection);
    final account = accounts.where((a) => a.id == target.serviceId).firstOrNull;
    final model = account?.models
        .where((m) => m.id == target.profileId)
        .firstOrNull;
    return account != null &&
        model != null &&
        target.matches(account.target(model));
  }

  @visibleForTesting
  set connection(BailianConnection? value) {
    _accounts = value == null ? const [] : [BailianAccount.fromTarget(value)];
    _selectedService = value?.serviceId;
    _selectedModel = value?.profileId;
  }

  bool enabled = false;
  bool _autoFallback = true;
  bool get autoFallback => _autoFallback;

  Future<void> setAutoFallback(bool value) => _change(
    () => _persist(accounts, connection, enabled, autoFallback: value),
  );

  bool _rememberConsent = false;
  bool get hasRememberedConsent => !loadFailed && enabled && _rememberConsent;

  Future<void> rememberRecordingConsent(BailianConnection target) => _change(
    () async {
      if (!enabled || target.temporarySelection || !isConfirmedTarget(target)) {
        throw const BailianConfirmationChanged();
      }
      await _persist(accounts, target, true, rememberConsent: true);
    },
  );

  Future<void> resetRecordingConsent() => _change(
    () => _persist(accounts, connection, enabled, rememberConsent: false),
  );
  bool loadFailed = false;
  Future<void>? _loading;
  Future<void> _pending = Future.value();

  Future<void> initialize() => _loading ??= _load();

  Future<void> _load() async {
    try {
      final raw = await _storage.read(key: _slot);
      if (raw != null) {
        final data = jsonDecode(raw) as Map;
        if (data.containsKey('version')) {
          if (data['version'] != 2) throw const FormatException();
          final values = [
            for (final a in data['accounts'] as List)
              BailianAccount.fromMap(a as Map),
          ];
          final service = data['selectedService'] as String,
              model = data['selectedModel'] as String;
          if (values.map((a) => a.id).toSet().length != values.length ||
              !values.any(
                (a) => a.id == service && a.models.any((m) => m.id == model),
              )) {
            throw const FormatException();
          }
          _accounts = List.unmodifiable(values);
          _selectedService = service;
          _selectedModel = model;
        } else {
          final info = BailianEndpointInfo.parse(data['endpoint'] as String);
          if (info == null) throw const FormatException();
          final value = BailianConnection(
            info.endpoint,
            data['key'] as String,
            modelId: data.containsKey('modelId')
                ? data['modelId'] as String
                : bailianModel,
          );
          final account = BailianAccount.fromTarget(value);
          _accounts = [account];
          _selectedService = account.id;
          _selectedModel = value.profileId;
        }
        enabled = data['enabled'] == true;
        _autoFallback = data['autoFallback'] != false;
        _rememberConsent = enabled && data['rememberRecordingConsent'] == true;
      }
      loadFailed = false;
    } catch (_) {
      loadFailed = true;
      _loading = null;
    }
    notifyListeners();
  }

  Future<void> _change(Future<void> Function() write) {
    final next = _pending.then((_) async {
      await initialize();
      if (loadFailed) throw const FormatException();
      await write();
    });
    _pending = next.catchError((Object _) {});
    return next;
  }

  Future<void> _persist(
    List<BailianAccount> values,
    BailianConnection? target,
    bool cloud, {
    bool? rememberConsent,
    bool? autoFallback,
  }) async {
    final fallback = values.isEmpty ? true : (autoFallback ?? _autoFallback);
    // A language change invalidates a stale selection but does not change
    // which model receives the audio or the scope of a remembered grant.
    final remember =
        cloud &&
        target != null &&
        (rememberConsent ??
            (hasRememberedConsent && target._sameDestination(connection)));
    if (values.isEmpty) {
      await _storage.delete(key: _slot);
    } else {
      if (target == null) throw const FormatException();
      await _storage.write(
        key: _slot,
        value: jsonEncode({
          'version': 2,
          'accounts': [for (final a in values) a.toMap()],
          'selectedService': target.serviceId,
          'selectedModel': target.profileId,
          'enabled': cloud,
          'autoFallback': fallback,
          if (remember) 'rememberRecordingConsent': true,
        }),
      );
    }
    _accounts = List.unmodifiable(values);
    _selectedService = target?.serviceId;
    _selectedModel = target?.profileId;
    enabled = cloud && target != null;
    _rememberConsent = remember;
    _autoFallback = fallback;
    notifyListeners();
  }

  void _checkCurrent(BailianAccount account) {
    if (!_accounts.contains(account)) throw const BailianConfirmationChanged();
  }

  Future<void> storeAccount(
    BailianAccount value, {
    BailianAccount? previous,
    bool? useCloud,
  }) => _change(() async {
    if (previous != null) _checkCurrent(previous);
    final others = [..._accounts];
    final index = others.indexWhere((a) => a.id == value.id);
    if (previous == null && index >= 0 ||
        previous != null && previous.id != value.id) {
      throw const FormatException();
    }
    if (index < 0) {
      others.add(value);
    } else {
      others[index] = value;
    }
    final old = connection;
    final target = old == null || old.serviceId == value.id
        ? value.target(
            value.models.firstWhere(
              (m) => m.id == old?.profileId,
              orElse: () => value.models.first,
            ),
          )
        : old;
    await _persist(others, target, useCloud ?? enabled);
  });

  Future<void> selectModel(
    BailianAccount account,
    BailianSpeechModel model, {
    BailianLanguage? language,
  }) => _change(() async {
    _checkCurrent(account);
    final index = account.models.indexOf(model);
    if (index < 0 &&
        account.models.any(
          (m) => m.modelId == model.modelId || m.id == model.id,
        )) {
      throw const BailianConfirmationChanged();
    }
    if (index >= 0 && (language == null || language == model.language)) {
      await _persist(_accounts, account.target(model), true);
      return;
    }
    // Save a built-in shortcut and its language in the same write.
    final selected = BailianSpeechModel(
      model.id,
      model.modelId,
      model.name,
      language: language ?? model.language,
    );
    final updated = BailianAccount(
      account.id,
      account.name,
      account.endpoint,
      account.key,
      [
        for (final m in account.models) m == model ? selected : m,
        if (index < 0) selected,
      ],
    );
    await _persist(
      [for (final a in accounts) a == account ? updated : a],
      updated.target(selected),
      true,
    );
  });

  Future<void> remove(BailianAccount account, {BailianSpeechModel? model}) =>
      _change(() async {
        _checkCurrent(account);
        if (model != null && !account.models.contains(model)) {
          throw const BailianConfirmationChanged();
        }
        final members = model == null
            ? <BailianSpeechModel>[]
            : account.models.where((m) => m != model).toList();
        final values = [
          for (final a in accounts)
            if (a != account)
              a
            else if (members.isNotEmpty)
              BailianAccount(a.id, a.name, a.endpoint, a.key, members),
        ];
        final affected =
            _selectedService == account.id &&
            (model == null || model.id == _selectedModel);
        final remaining = values.firstOrNull;
        final target = affected
            ? remaining?.target(remaining.models.first)
            : connection;
        await _persist(values, target, enabled && !affected);
      });

  Future<void> removeConnection() async {
    await initialize();
    final active = selectedAccount;
    if (active != null) await remove(active);
  }

  /// Compatibility entry point for the original single-model settings screen.
  Future<void> save({required bool useCloud, BailianConnection? updated}) =>
      _change(() async {
        if (updated == null) {
          if (useCloud && connection == null) throw const FormatException();
          await _persist(accounts, connection, useCloud);
          return;
        }
        final existing = accounts
            .where((a) => a.id == updated.serviceId)
            .firstOrNull;
        final models = [...?existing?.models];
        final index = models.indexWhere((m) => m.id == updated.profileId);
        final member = BailianSpeechModel(
          updated.profileId,
          updated.modelId,
          updated.alias,
          language: updated.language,
        );
        if (index < 0) {
          models.add(member);
        } else {
          models[index] = member;
        }
        final account = BailianAccount(
          updated.serviceId,
          updated.serviceName,
          updated.endpoint,
          updated.key,
          models,
        );
        await _persist(
          [
            for (final a in accounts)
              if (a != existing) a,
            account,
          ],
          account.target(member),
          useCloud,
        );
      });

  static String newId() => newAiId();
}
