import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/post_transcription.dart';
import 'package:momentai/core/models/local_model_manager.dart';
import 'package:momentai/core/session/audio_import_gateway.dart';
import 'package:momentai/core/session/session_transfer_gateway.dart';
import 'package:momentai/domain/speaker/speaker_diarization.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/product/speaker_localization.dart';

void main() {
  tearDown(() => setApplicationLanguage('zh'));

  for (final language in ['zh', 'en']) {
    test('model alerts hide file paths and diagnostics in $language', () {
      setApplicationLanguage(language);
      expect(
        localModelFailureMessage(
          const FileSystemException('private details', 'private.bin'),
        ),
        l10n.modelStorageFailed,
      );
      expect(
        localModelFailureMessage(
          const LocalModelIntegrityException('private.bin'),
        ),
        l10n.modelIntegrityFailed,
      );
      expect(
        localModelFailureMessage(
          StateError('private details'),
          fallback: l10n.recordModelRepairFailed,
        ),
        l10n.recordModelRepairFailed,
      );
    });

    test(
      'transfer failures use stable codes and action defaults in $language',
      () {
        setApplicationLanguage(language);
        const importing = SessionTransferFailure.importFile;
        for (final entry in {
          'transfer_busy': l10n.transferBusy,
          'recording_active': l10n.transferRecordingActive,
          'transfer_cancelled': l10n.transferCancelled,
          'transfer_closed': l10n.transferCancelled,
          'transfer_space': l10n.audioImportNoSpace,
          'transfer_too_large': l10n.transferArchiveTooLarge,
          'transfer_audio_boundary': l10n.transferImportFailed,
          'transfer_invalid': l10n.transferInvalidArchive,
          'transfer_unsupported': l10n.transferUnsupportedArchive,
          'transfer_expired': l10n.audioImportExpired,
          'transfer_conflict': l10n.transferConflict,
          'transfer_unavailable': l10n.transferUnavailable,
          'transfer_failed': l10n.transferImportFailed,
          'SessionTransferError': l10n.transferImportFailed,
          'session_transfer_failed': l10n.transferImportFailed,
        }.entries) {
          final error = PlatformException(
            code: entry.key,
            message: 'raw failure',
            details: 'diagnostic',
          );
          expect(
            SessionTransferFailure.from(error, importing).message,
            entry.value,
          );
        }
        expect(
          SessionTransferFailure.from(
            PlatformException(code: 'transfer_too_large', message: 'raw error'),
            SessionTransferFailure.exportFile,
          ).message,
          l10n.transferArchiveTooLarge,
        );
        for (final operation in [
          SessionTransferFailure.exportFile,
          SessionTransferFailure.share,
        ]) {
          expect(
            SessionTransferFailure.from(
              PlatformException(
                code: 'transfer_audio_boundary',
                message: 'raw error',
              ),
              operation,
            ).message,
            l10n.transferAudioBoundary,
          );
        }
        final unknown = PlatformException(
          code: 'unknown',
          message: 'raw error',
        );
        expect(
          SessionTransferFailure.from(
            unknown,
            SessionTransferFailure.exportFile,
          ).message,
          l10n.transferExportFailed,
        );
        expect(
          SessionTransferFailure.from(
            unknown,
            SessionTransferFailure.share,
          ).message,
          l10n.homeShareFailed,
        );
        expect(audioImportError(unknown), l10n.audioImportUnreadable);
        expect(
          audioImportError(PlatformException(code: 'audioSpace')),
          l10n.audioImportNoSpace,
        );
      },
    );

    test(
      'post-transcription and speaker errors isolate diagnostics in $language',
      () {
        setApplicationLanguage(language);
        for (final failure in [
          StateError('private details'),
          const FormatException('private details'),
          PlatformException(code: 'error', message: 'private details'),
        ]) {
          expect(
            postTranscriptionMessage(failure, gap: false),
            l10n.postRunFailed,
          );
          expect(
            postTranscriptionMessage(failure, gap: true),
            l10n.postGapFailed,
          );
          expect(
            SpeakerIssue.from(
              failure,
              fallback: SpeakerIssue.editFailed,
            ).message,
            l10n.changesWereNotSavedTryAgainShortly,
          );
        }
        expect(
          postTranscriptionMessage(
            const PostTranscriptionCancelled(),
            gap: false,
          ),
          l10n.postTranscriptionCancelled,
        );
        expect(
          postTranscriptionMessage(
            PostTranscriptionError(PostTranscriptionIssue.gapChanged),
            gap: true,
          ),
          l10n.gapSourceChanged,
        );
        expect(
          postTranscriptionMessage(
            PostTranscriptionError(PostTranscriptionIssue.noGapSpeech),
            gap: true,
          ),
          l10n.gapNoSpeech,
        );
        expect(
          postTranscriptionMessage(
            PostTranscriptionError(PostTranscriptionIssue.missingModel),
            gap: false,
          ),
          l10n.postMissingModel,
        );
        expect(
          SpeakerIssue.from(
            SpeakerOperationError(SpeakerIssue.staleEdit),
            fallback: SpeakerIssue.editFailed,
          ).message,
          l10n.speakerResultsHaveChangedReopenThemBefore,
        );
      },
    );
  }

  test('failures follow the current language even after a task finishes', () {
    setApplicationLanguage('zh');
    final failure = SessionTransferFailure.from(
      PlatformException(code: 'transfer_invalid'),
      SessionTransferFailure.importFile,
    );
    final error = PostTranscriptionError(PostTranscriptionIssue.busy);
    expect(failure.message, contains('文件'));
    setApplicationLanguage('en');
    expect(failure.message, contains('damaged'));
    expect(
      postTranscriptionMessage(error, gap: false),
      l10n.manualRefinementBusy,
    );
  });
}
