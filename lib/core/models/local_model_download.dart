import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:momentai/l10n/app_localization.dart';

import 'local_model_failure.dart';

class LocalModelDownloadPaused implements Exception {
  const LocalModelDownloadPaused();
}

class LocalModelCancellation {
  bool _cancelled = false;
  final List<VoidCallback> _listeners = [];

  bool get isCancelled => _cancelled;

  void addListener(VoidCallback listener) {
    if (_cancelled) {
      listener();
    } else {
      _listeners.add(listener);
    }
  }

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    for (final listener in List<VoidCallback>.from(_listeners)) {
      listener();
    }
    _listeners.clear();
  }
}

abstract interface class LocalModelArtifactDownloader {
  Future<void> download({
    required Uri uri,
    required File destination,
    required int expectedBytes,
    required LocalModelCancellation cancellation,
    required ValueChanged<int> onProgress,
  });
}

class LocalModelHttpResponse {
  const LocalModelHttpResponse({
    required this.statusCode,
    required this.body,
    this.redirectLocation,
    this.contentRange,
    this.contentLength = -1,
  });

  final int statusCode;
  final Stream<List<int>> body;
  final Uri? redirectLocation;
  final String? contentRange;
  final int contentLength;
}

abstract interface class LocalModelHttpTransport {
  Future<LocalModelHttpResponse> get(Uri uri, {required int? rangeStart});

  void close({bool force = false});
}

class IoLocalModelHttpTransport implements LocalModelHttpTransport {
  IoLocalModelHttpTransport()
    : _client = HttpClient()
        ..connectionTimeout = const Duration(seconds: 60)
        ..idleTimeout = const Duration(seconds: 30)
        ..userAgent = 'MomentAI-ModelCenter/1';

  final HttpClient _client;

  @override
  Future<LocalModelHttpResponse> get(
    Uri uri, {
    required int? rangeStart,
  }) async {
    final request = await _client.getUrl(uri);
    request.followRedirects = false;
    request.maxRedirects = 0;
    request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
    if (rangeStart != null) {
      request.headers.set(HttpHeaders.rangeHeader, 'bytes=$rangeStart-');
    }
    final response = await request.close();
    final location = response.headers.value(HttpHeaders.locationHeader);
    return LocalModelHttpResponse(
      statusCode: response.statusCode,
      body: response,
      redirectLocation: location == null ? null : uri.resolve(location),
      contentRange: response.headers.value(HttpHeaders.contentRangeHeader),
      contentLength: response.contentLength,
    );
  }

  @override
  void close({bool force = false}) => _client.close(force: force);
}

class HttpLocalModelArtifactDownloader implements LocalModelArtifactDownloader {
  HttpLocalModelArtifactDownloader({
    LocalModelHttpTransport Function()? transportFactory,
  }) : _transportFactory = transportFactory ?? IoLocalModelHttpTransport.new;

  static const _maximumRedirects = 5;
  final LocalModelHttpTransport Function() _transportFactory;

  @override
  Future<void> download({
    required Uri uri,
    required File destination,
    required int expectedBytes,
    required LocalModelCancellation cancellation,
    required ValueChanged<int> onProgress,
  }) async {
    if (uri.scheme != 'https' || uri.host.isEmpty) {
      throw LocalModelDownloadSourceException(l10n.theModelDownloadUrlMustBeA);
    }
    await destination.parent.create(recursive: true);
    var existing = await destination.exists() ? await destination.length() : 0;
    if (existing < 0 || existing > expectedBytes) {
      await destination.delete();
      existing = 0;
    }
    if (existing == expectedBytes) {
      onProgress(existing);
      return;
    }

    final transport = _transportFactory();
    cancellation.addListener(() => transport.close(force: true));
    RandomAccessFile? sink;
    try {
      var target = uri;
      LocalModelHttpResponse? response;
      for (var redirectCount = 0; ; redirectCount++) {
        if (!_isSecureModelUri(target)) {
          throw LocalModelDownloadSourceException(
            l10n.theModelDownloadWasRedirectedToAn,
          );
        }
        response = await transport.get(
          target,
          rangeStart: existing > 0 ? existing : null,
        );
        if (!_isRedirectStatus(response.statusCode)) break;
        final next = response.redirectLocation;
        await response.body.drain<void>();
        if (next == null) {
          throw LocalModelDownloadSourceException(
            l10n.theModelDownloadRedirectHasNoDestination,
          );
        }
        if (redirectCount >= _maximumRedirects) {
          throw LocalModelDownloadSourceException(
            l10n.tooManyModelDownloadRedirects,
          );
        }
        target = next;
      }

      final resolvedResponse = response;
      var append = existing > 0;
      if (append && resolvedResponse.statusCode == HttpStatus.ok) {
        final contentLength = resolvedResponse.contentLength;
        if (contentLength >= 0 && contentLength != expectedBytes) {
          throw LocalModelDownloadSourceException(
            l10n.theServerIgnoredTheResumeRequestAnd,
          );
        }
        append = false;
      }
      if ((!append && resolvedResponse.statusCode != HttpStatus.ok) ||
          (append &&
              resolvedResponse.statusCode != HttpStatus.partialContent)) {
        throw LocalModelDownloadSourceException(
          l10n.modelDownloadFailedHttp(
            (resolvedResponse.statusCode).toString(),
          ),
        );
      }
      if (append &&
          !_contentRangeIsValid(
            resolvedResponse,
            expectedStart: existing,
            expectedTotal: expectedBytes,
          )) {
        throw LocalModelDownloadSourceException(
          l10n.theServerReturnedAnIncorrectByteRange,
        );
      }

      sink = await destination.open(
        mode: append ? FileMode.append : FileMode.write,
      );
      var written = append ? existing : 0;
      onProgress(written);
      await for (final chunk in resolvedResponse.body) {
        if (cancellation.isCancelled) throw const LocalModelDownloadPaused();
        written += chunk.length;
        if (written > expectedBytes) {
          throw LocalModelIntegrityException(
            l10n.theModelFileExceedsItsDeclaredSize,
          );
        }
        await sink.writeFrom(chunk);
        onProgress(written);
      }
      await sink.flush();
      if (cancellation.isCancelled) throw const LocalModelDownloadPaused();
      if (written != expectedBytes) {
        throw LocalModelDownloadSourceException(
          l10n.modelDownloadIsIncompleteBytesYouCan(
            (written).toString(),
            (expectedBytes).toString(),
          ),
        );
      }
    } on LocalModelDownloadPaused {
      rethrow;
    } on FileSystemException {
      rethrow;
    } on LocalModelOperationException {
      rethrow;
    } catch (_) {
      if (cancellation.isCancelled) throw const LocalModelDownloadPaused();
      throw LocalModelDownloadSourceException(
        l10n.theModelDownloadConnectionOrTransferWas,
      );
    } finally {
      await sink?.close();
      transport.close(force: true);
    }
  }
}

bool _isSecureModelUri(Uri uri) => uri.scheme == 'https' && uri.host.isNotEmpty;

bool _isRedirectStatus(int statusCode) => const {
  HttpStatus.movedPermanently,
  HttpStatus.found,
  HttpStatus.seeOther,
  HttpStatus.temporaryRedirect,
  HttpStatus.permanentRedirect,
}.contains(statusCode);

bool _contentRangeIsValid(
  LocalModelHttpResponse response, {
  required int expectedStart,
  required int expectedTotal,
}) {
  final value = response.contentRange;
  if (value == null) return false;
  final match = RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$').firstMatch(value);
  if (match == null) return false;
  final start = int.tryParse(match.group(1)!);
  final end = int.tryParse(match.group(2)!);
  final total = int.tryParse(match.group(3)!);
  if (start != expectedStart ||
      end == null ||
      total != expectedTotal ||
      end < expectedStart ||
      end >= expectedTotal) {
    return false;
  }
  final expectedContentLength = end - expectedStart + 1;
  return response.contentLength < 0 ||
      response.contentLength == expectedContentLength;
}
