import 'dart:async';
import 'dart:io';

import 'package:momentai/l10n/app_localization.dart';

class LocalModelOperationException implements Exception {
  const LocalModelOperationException(this.message);

  final String message;

  @override
  String toString() => message;
}

class LocalModelIntegrityException extends LocalModelOperationException {
  const LocalModelIntegrityException(super.message);
}

class LocalModelDownloadSourceException extends LocalModelOperationException {
  const LocalModelDownloadSourceException(super.message);
}

String localModelFailureMessage(Object error, {String? fallback}) =>
    switch (error) {
      LocalModelIntegrityException() => l10n.modelIntegrityFailed,
      LocalModelOperationException value => value.message,
      SocketException() ||
      TimeoutException() ||
      HttpException() => l10n.theModelDownloadConnectionOrTransferWas,
      FileSystemException() => l10n.modelStorageFailed,
      _ => fallback ?? l10n.modelOperationFailed,
    };
