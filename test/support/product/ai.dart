import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/ai/ai_models.dart';
import 'package:momentai/core/ai/ai_ports.dart';
import 'package:momentai/core/ai/ai_provider.dart';
import 'package:momentai/core/ai/ai_request.dart';

class UnusedProvider extends Fake implements AiProvider {}

class InterviewAiProvider implements AiProvider {
  InterviewAiProvider(this.answers, {this.gate});
  final Completer<void>? gate;
  final Iterator<String> answers;
  String lastPayload = '';
  @override
  Stream<AiStreamEvent> generate(
    AiCredentials credentials,
    List<AiMessage> messages,
    AiCancellation cancellation, {
    SummaryInvocation? summary,
  }) async* {
    lastPayload = messages.map((m) => m.content).join('\n');
    if (!answers.moveNext()) throw StateError('Unexpected extra question');
    await gate?.future;
    cancellation.check();
    yield AiStreamEvent(text: answers.current);
    yield const AiStreamEvent(finished: true);
  }
}

class ShellCredentials extends Fake implements AiCredentialStore {
  ShellCredentials([this.catalog]);
  AiCredentialCatalog? catalog;
  @override
  Future<AiCredentialCatalog> read() async =>
      catalog ?? AiCredentialCatalog.empty();
}

class ShellAiDocument implements AiDocumentStore {
  AiDocument? last;
  @override
  Future<AiDocument> read(String sessionId) async =>
      last ?? AiDocument(sessionId, []);
  @override
  Future<void> save(AiDocument value) async => last = value;
}
