import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:momentai/l10n/app_localization.dart';

import 'ai_models.dart';
import 'ai_presets.dart';
import 'ai_request.dart';
import 'summary_diagnostics.dart';

export 'summary_diagnostics.dart' show SummaryInvocation;

class AiCancellation {
  bool _cancelled = false;
  final _listeners = <void Function()>[];
  bool get isCancelled => _cancelled;
  void check() {
    if (_cancelled) throw const AiCancelled();
  }

  void onCancel(void Function() listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in _listeners) {
      listener();
    }
    _listeners.clear();
  }
}

class AiStreamEvent {
  const AiStreamEvent({
    this.text = '',
    this.totalTokens,
    this.finished = false,
  });
  final String text;
  final int? totalTokens;
  final bool finished;
}

abstract interface class AiProvider {
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  });
}

class RoutingAiProvider implements AiProvider {
  RoutingAiProvider({
    ChatCompletionsAiProvider? openAiCompatible,
    AnthropicMessagesAiProvider? anthropic,
  }) : _openAiCompatible = openAiCompatible ?? ChatCompletionsAiProvider(),
       _anthropic = anthropic ?? AnthropicMessagesAiProvider();

  final ChatCompletionsAiProvider _openAiCompatible;
  final AnthropicMessagesAiProvider _anthropic;

  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) => switch (credentials.configuration.apiKind) {
    AiApiKind.openAiCompatible => _openAiCompatible.generate(
      credentials,
      messages,
      cancellation,
      summary: summary,
    ),
    AiApiKind.anthropic => _anthropic.generate(
      credentials,
      messages,
      cancellation,
      summary: summary,
    ),
  };
}

/// Re-checks the same policy for existing connections and draft connection tests.
class PolicyCheckedAiProvider implements AiProvider {
  PolicyCheckedAiProvider(this.delegate, this.policy);
  final AiProvider delegate;
  final AiRegionPolicy policy;
  void check(AiConfiguration config) =>
      policy.check(config.presetId, config.baseUrl);
  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) {
    try {
      cancellation.check();
      check(credentials.configuration);
      return delegate.generate(
        credentials,
        messages,
        cancellation,
        summary: summary,
      );
    } catch (error, stack) {
      return Stream.error(error, stack);
    }
  }
}

Map<String, String> aiAuthHeaders(String presetId, AiApiKind kind, String key) {
  if (kind == AiApiKind.anthropic) {
    return {
      'anthropic-version': '2023-06-01',
      if (key.isNotEmpty) 'x-api-key': key,
    };
  }
  if (key.isEmpty) return {};
  if (presetId == 'mimo') return {'api-key': key};
  return {HttpHeaders.authorizationHeader: 'Bearer $key'};
}

class AiHttpResponse {
  const AiHttpResponse(this.status, this.contentType, this.body);
  final int status;
  final String contentType;
  final Stream<List<int>> body;
}

abstract interface class AiHttpTransport {
  Future<AiHttpResponse> post(
    Uri uri,
    Map<String, String> headers,
    String body,
  );
  void close();
}

const aiConnectionTimeout = Duration(seconds: 60);

class IoAiHttpTransport implements AiHttpTransport {
  final _client = HttpClient()..connectionTimeout = aiConnectionTimeout;
  @override
  Future<AiHttpResponse> post(
    Uri uri,
    Map<String, String> headers,
    String body,
  ) async {
    if (uri.scheme == 'http') _client.findProxy = (_) => 'DIRECT';
    final request = await _client.postUrl(uri);
    // Never forward user credentials through a redirect, including same-host redirects.
    request.followRedirects = false;
    headers.forEach(request.headers.set);
    request.add(utf8.encode(body));
    final response = await request.close();
    return AiHttpResponse(
      response.statusCode,
      response.headers.contentType?.mimeType ?? '',
      response,
    );
  }

  @override
  void close() => _client.close(force: true);
}

/// Interpret only an explicit service response. Never surface the raw error body.
Future<AiFailure> aiHttpFailure(
  int status,
  Stream<List<int>> body, {
  String? fallback,
}) async {
  if (status == 400 || status == 403 || status == 451) {
    try {
      final bytes = <int>[];
      await for (final chunk in body.timeout(const Duration(seconds: 2))) {
        if (bytes.length + chunk.length > 8192) break;
        bytes.addAll(chunk);
      }
      final json = jsonDecode(utf8.decode(bytes));
      final error = json is Map ? json['error'] : null;
      if (error is Map && _explicitRegionDenial(error)) {
        return AiFailure(l10n.serviceReportedRegionUnavailable);
      }
    } on Exception {
      // An empty, incomplete or non-JSON error still has a usable HTTP status.
    }
  }
  final message = switch (status) {
    401 => l10n.theApiKeyIsInvalidOrExpired,
    403 => l10n.accessWasDeniedCheckAccountPermissionsAnd,
    404 => fallback ?? l10n.theEndpointOrModelWasNotFound,
    429 => l10n.rateLimitOrQuotaReachedTryAgain,
    >= 300 && < 400 => l10n.theEndpointRequestedARedirectTheApi,
    _ =>
      fallback ??
          l10n.modelRequestFailedHttpCheckTheEndpoint(status.toString()),
  };
  return AiFailure(message);
}

bool _explicitRegionDenial(Map<dynamic, dynamic> error) {
  const codes = {
    'unsupported_country_region_territory',
    'country_not_supported',
    'location_not_supported',
    'region_not_supported',
  };
  bool known(Object? code) =>
      code is String && codes.contains(code.toLowerCase());
  if (known(error['code']) || known(error['type'])) return true;
  final details = error['details'];
  if (details is List &&
      details.whereType<Map>().any((d) => known(d['reason']))) {
    return true;
  }
  return error['message'] == 'User location is not supported for the API use.';
}

// Model Studio's hybrid models only. A provider label, model prefix or
// user-supplied display name cannot establish compatibility on its own.
// https://help.aliyun.com/zh/model-studio/deep-thinking
const _hybridQwenModels = {
  'qwen4-max',
  'qwen4-35b-a3b',
  'qwen3.8-flash',
  'qwen3.8-max',
  'qwen3.8-max-0902',
  'qwen3.8-27b',
  'qwen3.7-max',
  'qwen3.7-max-2026-05-20',
  'qwen3.7-max-2026-06-08',
  'qwen3.7-plus',
  'qwen3.7-plus-2026-05-26',
  'qwen3.7-flash',
  'qwen3.7-flash-2026-07-15',
  'qwen3.6-plus',
  'qwen3.6-plus-2026-04-02',
  'qwen3.6-flash',
  'qwen3.6-flash-2026-04-16',
  'qwen3.5-plus',
  'qwen3.5-plus-2026-02-15',
  'qwen3.5-flash',
  'qwen3.5-flash-2026-02-23',
  'qwen3.5-397b-a17b',
  'qwen3.5-122b-a10b',
  'qwen3.5-27b',
  'qwen3.5-35b-a3b',
};

final _workspaceHost = RegExp(
  r'^([a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?)\.'
  r'(cn-beijing|ap-southeast-1|cn-hongkong|ap-northeast-1|eu-central-1|us-east-1)'
  r'\.maas\.aliyuncs\.com$',
);

bool _canDisableThinking(AiConfiguration config) {
  if (config.presetId != 'dashscope' ||
      config.apiKind != AiApiKind.openAiCompatible ||
      !_hybridQwenModels.contains(config.model)) {
    return false;
  }
  final uri = config.endpoint;
  if (uri.scheme != 'https' ||
      uri.port != 443 ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment ||
      uri.path != '/compatible-mode/v1/chat/completions') {
    return false;
  }
  if (const {
    'dashscope.aliyuncs.com',
    'dashscope-intl.aliyuncs.com',
    'dashscope-us.aliyuncs.com',
    'cn-hongkong.dashscope.aliyuncs.com',
  }.contains(uri.host)) {
    return true;
  }
  final workspace = _workspaceHost.firstMatch(uri.host)?.group(1);
  return workspace != null && workspace != 'trial' && workspace != 'token-plan';
}

class ChatCompletionsAiProvider implements AiProvider {
  ChatCompletionsAiProvider({
    AiHttpTransport Function()? transportFactory,
    this.idleTimeout = const Duration(seconds: 60),
    this.totalTimeout = const Duration(minutes: 5),
  }) : _transportFactory = transportFactory ?? IoAiHttpTransport.new;
  final AiHttpTransport Function() _transportFactory;
  final Duration idleTimeout;
  final Duration totalTimeout;

  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) async* {
    cancellation.check();
    final config = credentials.configuration;
    final transport = _transportFactory();
    cancellation.onCancel(transport.close);
    var timedOut = false;
    final deadline = Timer(totalTimeout, () {
      timedOut = true;
      transport.close();
    });
    try {
      final response = await transport
          .post(
            config.endpoint,
            {
              ...aiAuthHeaders(
                config.presetId,
                config.apiKind,
                credentials.apiKey,
              ),
              HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
              HttpHeaders.acceptHeader: 'text/event-stream',
            },
            jsonEncode({
              'model': config.model,
              'messages': messages.map((item) => item.toMap()).toList(),
              'stream': true,
              if (summary != null && _canDisableThinking(config))
                'enable_thinking': false,
              if (config.outputTokenLimit != null)
                config.tokenLimitParameter: config.outputTokenLimit,
              if (config.includeUsage)
                'stream_options': {'include_usage': true},
            }),
          )
          .timeout(idleTimeout);
      summary?.response();
      cancellation.check();
      if (response.status != 200) {
        throw await aiHttpFailure(response.status, response.body);
      }
      if (response.contentType != 'text/event-stream') {
        throw AiFailure(l10n.theServiceDidNotReturnSseCheck);
      }
      var stopped = false;
      var done = false;
      var outputLength = 0;
      var bytesReceived = 0;
      var eventBytes = 0;
      var lineLength = 0;
      final dataLines = <String>[];
      final lines = response.body
          .timeout(idleTimeout)
          .map((bytes) {
            bytesReceived += bytes.length;
            for (final byte in bytes) {
              lineLength = byte == 10 || byte == 13 ? 0 : lineLength + 1;
              if (lineLength > 262144) {
                throw AiFailure(l10n.theServiceReturnedADataLineThat);
              }
            }
            if (bytesReceived > 4194304) {
              throw AiFailure(l10n.theResponseExceedsTheSafetyLimit);
            }
            return bytes;
          })
          .transform(utf8.decoder)
          .transform(const LineSplitter());
      await for (final line in lines) {
        cancellation.check();
        if (timedOut) {
          throw AiFailure(l10n.generationTimedOutTryAgainRequestsAre);
        }
        if (line.isNotEmpty) {
          if (line.startsWith('data:')) {
            var value = line.substring(5);
            if (value.startsWith(' ')) value = value.substring(1);
            eventBytes += value.length;
            if (eventBytes > 262144) {
              throw AiFailure(l10n.theServiceReturnedAnEventThatIs);
            }
            dataLines.add(value);
          }
          continue;
        }
        if (dataLines.isEmpty) continue;
        final data = dataLines.join('\n');
        dataLines.clear();
        eventBytes = 0;
        if (data == '[DONE]') {
          done = true;
          break;
        }
        final map = jsonDecode(data) as Map<String, dynamic>;
        if (map['error'] != null) {
          throw AiFailure(l10n.theModelServiceReturnedAnErrorCheck);
        }
        final usage = map['usage'];
        if (summary != null && usage is Map) {
          final details = usage['completion_tokens_details'];
          summary.usage(
            input: usage['prompt_tokens'],
            output: usage['completion_tokens'],
            reasoning: details is Map ? details['reasoning_tokens'] : null,
            total: usage['total_tokens'],
          );
        }
        if (usage is Map &&
            usage['total_tokens'] is int &&
            usage['total_tokens'] >= 0) {
          yield AiStreamEvent(totalTokens: usage['total_tokens'] as int);
        }
        final choices = map['choices'];
        if (choices is! List) {
          throw AiFailure(
            l10n.theServiceReturnedAnIncompatibleResponseStructure,
          );
        }
        for (final choice in choices) {
          if (choice is! Map || choice['index'] != 0) continue;
          final delta = choice['delta'];
          if (delta is! Map) {
            throw AiFailure(
              l10n.theServiceReturnedIncompatibleStreamingContent,
            );
          }
          if (delta['tool_calls'] != null || delta['function_call'] != null) {
            throw AiFailure(l10n.toolCallsAreNotSupportedInThis);
          }
          final text = delta['content'] ?? delta['refusal'];
          if (text != null && text is! String) {
            throw AiFailure(l10n.theModelDidNotReturnPlainText);
          }
          if (text is String && text.isNotEmpty) {
            if (stopped) {
              throw AiFailure(l10n.theServiceContinuedSendingTextAfterIts);
            }
            outputLength += text.length;
            if (outputLength > aiMaximumOutputCharacters) {
              throw AiFailure(l10n.theOutputExceedsTheSafetyLimitAnd);
            }
            yield AiStreamEvent(text: text);
          }
          final finish = choice['finish_reason'];
          if (finish != null) {
            if (finish == 'length') {
              throw AiFailure(
                config.outputTokenLimit == null
                    ? l10n.theModelStoppedBeforeCompletionPossiblyDue
                    : l10n.theModelReachedTheTokenOutputBudget(
                        (config.outputTokenLimit).toString(),
                      ),
              );
            }
            if (finish != 'stop') {
              throw AiFailure(l10n.theModelDidNotFinishNormallyPossibly);
            }
            stopped = true;
          }
        }
      }
      cancellation.check();
      if (timedOut) throw AiFailure(l10n.generationTimedOutTryAgainRequestsAre);
      if (!stopped || !done || outputLength == 0) {
        throw AiFailure(l10n.theResponseWasEmptyOrEndedEarly);
      }
      yield const AiStreamEvent(finished: true);
    } on AiFailure {
      rethrow;
    } catch (_) {
      cancellation.check();
      throw AiFailure(
        timedOut
            ? l10n.generationTimedOutTryAgain
            : l10n.aNetworkOrResponseErrorOccurredCheck,
      );
    } finally {
      deadline.cancel();
      transport.close();
    }
  }
}

class AnthropicMessagesAiProvider implements AiProvider {
  AnthropicMessagesAiProvider({
    AiHttpTransport Function()? transportFactory,
    this.idleTimeout = const Duration(seconds: 60),
    this.totalTimeout = const Duration(minutes: 5),
  }) : _transportFactory = transportFactory ?? IoAiHttpTransport.new;

  final AiHttpTransport Function() _transportFactory;
  final Duration idleTimeout;
  final Duration totalTimeout;

  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) async* {
    cancellation.check();
    final config = credentials.configuration;
    final transport = _transportFactory();
    cancellation.onCancel(transport.close);
    var timedOut = false;
    final deadline = Timer(totalTimeout, () {
      timedOut = true;
      transport.close();
    });
    try {
      final system = messages
          .where((message) => message.role == 'system')
          .map((message) => message.content)
          .join('\n\n');
      final response = await transport
          .post(
            config.endpoint,
            {
              ...aiAuthHeaders(
                config.presetId,
                config.apiKind,
                credentials.apiKey,
              ),
              HttpHeaders.contentTypeHeader: 'application/json; charset=utf-8',
              HttpHeaders.acceptHeader: 'text/event-stream',
            },
            jsonEncode({
              'model': config.model,
              if (system.isNotEmpty) 'system': system,
              'messages': messages
                  .where((message) => message.role != 'system')
                  .map((message) => message.toMap())
                  .toList(),
              'stream': true,
              'max_tokens': config.outputTokenLimit!,
            }),
          )
          .timeout(idleTimeout);
      summary?.response();
      cancellation.check();
      if (response.status != 200) {
        throw await aiHttpFailure(response.status, response.body);
      }
      if (response.contentType != 'text/event-stream') {
        throw AiFailure(l10n.theServiceDidNotReturnSseCheck176);
      }

      var outputLength = 0;
      var bytesReceived = 0;
      var lineLength = 0;
      var eventBytes = 0;
      int? inputTokens;
      int? outputTokens;
      int? reportedTotal() {
        final input = inputTokens, output = outputTokens;
        if (input == null || output == null || input < 0 || output < 0) {
          return null;
        }
        return input + output;
      }

      var sawStop = false;
      String? stopReason;
      final dataLines = <String>[];
      final lines = response.body
          .timeout(idleTimeout)
          .map((bytes) {
            bytesReceived += bytes.length;
            for (final byte in bytes) {
              lineLength = byte == 10 || byte == 13 ? 0 : lineLength + 1;
              if (lineLength > 262144) {
                throw AiFailure(l10n.theServiceReturnedADataLineThat);
              }
            }
            if (bytesReceived > 4194304) {
              throw AiFailure(l10n.theResponseExceedsTheSafetyLimit);
            }
            return bytes;
          })
          .transform(utf8.decoder)
          .transform(const LineSplitter());

      await for (final line in lines) {
        cancellation.check();
        if (timedOut) {
          throw AiFailure(l10n.generationTimedOutTryAgainRequestsAre);
        }
        if (line.isNotEmpty) {
          if (line.startsWith('data:')) {
            var value = line.substring(5);
            if (value.startsWith(' ')) value = value.substring(1);
            eventBytes += value.length;
            if (eventBytes > 262144) {
              throw AiFailure(l10n.theServiceReturnedAnEventThatIs);
            }
            dataLines.add(value);
          }
          continue;
        }
        if (dataLines.isEmpty) continue;
        final data = dataLines.join('\n');
        dataLines.clear();
        eventBytes = 0;
        final map = jsonDecode(data) as Map<String, dynamic>;
        final type = map['type'];
        if (type == 'error') {
          throw AiFailure(l10n.theModelServiceReturnedAnErrorCheck);
        }
        if (type == 'message_start') {
          final message = map['message'];
          final usage = message is Map ? message['usage'] : null;
          if (usage is Map) {
            final input = usage['input_tokens'];
            summary?.usage(input: input);
            final read = usage['cache_read_input_tokens'] ?? 0;
            final created = usage['cache_creation_input_tokens'] ?? 0;
            if (input is int &&
                read is int &&
                created is int &&
                input >= 0 &&
                read >= 0 &&
                created >= 0) {
              inputTokens = input + read + created;
            }
          }
          continue;
        }
        if (type == 'content_block_delta') {
          final delta = map['delta'];
          if (delta is! Map) {
            throw AiFailure(
              l10n.theServiceReturnedIncompatibleStreamingContent,
            );
          }
          if (delta['type'] != 'text_delta') {
            // Ignore documented non-text deltas, but never execute tools.
            continue;
          }
          final text = delta['text'];
          if (text is! String) {
            throw AiFailure(l10n.theModelDidNotReturnPlainText);
          }
          outputLength += text.length;
          if (outputLength > aiMaximumOutputCharacters) {
            throw AiFailure(l10n.theOutputExceedsTheSafetyLimitAnd);
          }
          if (text.isNotEmpty) yield AiStreamEvent(text: text);
          continue;
        }
        if (type == 'message_delta') {
          final delta = map['delta'];
          if (delta is Map) stopReason = delta['stop_reason'] as String?;
          final usage = map['usage'];
          if (usage is Map && usage['output_tokens'] is int) {
            outputTokens = usage['output_tokens'] as int;
            summary?.usage(output: outputTokens);
            yield AiStreamEvent(totalTokens: reportedTotal());
          }
          continue;
        }
        if (type == 'message_stop') {
          sawStop = true;
          break;
        }
        // ping and future event types are deliberately ignored.
      }
      cancellation.check();
      if (timedOut) throw AiFailure(l10n.generationTimedOutTryAgainRequestsAre);
      if (stopReason == 'max_tokens') {
        throw AiFailure(l10n.theModelReachedItsOutputLimitThe);
      }
      if (!sawStop ||
          outputLength == 0 ||
          !['end_turn', 'stop_sequence'].contains(stopReason)) {
        throw AiFailure(l10n.theResponseWasEmptyOrEndedEarly);
      }
      yield AiStreamEvent(totalTokens: reportedTotal(), finished: true);
    } on AiFailure {
      rethrow;
    } catch (_) {
      cancellation.check();
      throw AiFailure(
        timedOut
            ? l10n.generationTimedOutTryAgain
            : l10n.aNetworkOrResponseErrorOccurredCheck,
      );
    } finally {
      deadline.cancel();
      transport.close();
    }
  }
}
