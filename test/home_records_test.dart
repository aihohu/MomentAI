import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:momentai/core/asr/full_text_refinement_service.dart';
import 'package:momentai/core/capture/capture_gateway.dart';
import 'package:momentai/core/session/session_experience_gateway.dart';
import 'package:momentai/core/session/session_repository.dart';
import 'package:momentai/core/system/product_system_gateway.dart';
import 'package:momentai/domain/session/session_summary.dart';
import 'package:momentai/domain/timeline/timeline_item.dart';
import 'package:momentai/domain/transcript/refined_full_text.dart';
import 'package:momentai/l10n/app_localization.dart';
import 'package:momentai/poc/poc_bridge.dart';
import 'package:momentai/product/app_coordinator.dart';
import 'package:momentai/product/home_preferences.dart';
import 'package:momentai/product/local_search.dart';
import 'package:momentai/product/pages/home_page.dart';
import 'package:momentai/product/product_formatters.dart';
import 'package:momentai/product/product_theme.dart';

class _Repository extends Fake implements SessionRepository {
  final items = List.generate(
    8,
    (i) => SessionSummary.fromMap({
      'sessionId': 'record-$i',
      'directory': 'dir-$i',
      'state': 'completed',
      'title': '访谈 $i',
      'startedAtWall': '2026-12-01T10:00:00Z',
      'durationMs': 61000,
      'durationSamples': 976000,
      'transcriptCount': i < 3 ? 0 : 1,
      'isAudioImport': i == 0,
    }),
  );
  String? failId;
  @override
  Future<List<SessionSummary>> listSessions() async => List.of(items);
  @override
  Future<StorageOverview> storageOverview() async =>
      const StorageOverview.empty();
  @override
  Future<void> deleteSession(String id) async {
    if (id == failId) throw StateError('busy');
    items.removeWhere((r) => r.sessionId == id);
  }
}

class _Capture extends Fake implements CaptureGateway {
  PoCSnapshot current = PoCSnapshot.idle();
  List<RecoveryCandidate> candidates = [];
  @override
  Future<List<TimelineItem>> timeline(String directory) async => [];

  @override
  Future<PoCSnapshot> snapshot() async => current;
  @override
  Future<List<RecoveryCandidate>> scanRecovery() async => candidates;
}

class _System extends Fake implements ProductSystemGateway {
  @override
  Future<ProductSystemOverview> overview() async =>
      const ProductSystemOverview.empty();
}

class _Experience extends Fake implements SessionExperienceGateway {
  @override
  bool isTranscriptionFinishing(String id) => false;
  @override
  Future<List<TimelineItem>> timeline(String directory) async =>
      directory == 'dir-6'
      ? [
          TimelineItem.fromMap({
            'kind': 'captureEvent',
            'type': 'thought',
            'captureState': 'committed',
            'sampleOffset': 896000,
            'eventId': 'thought_at_56',
            'text': '复核新设置和配置',
            'payload': {'text': '复核新设置和配置'},
          }),
        ]
      : [];
  @override
  Future<FullTextRefinementSnapshot> fullTextRefinement(
    String directory,
  ) async {
    if (!['dir-0', 'dir-1'].contains(directory)) {
      return const FullTextRefinementSnapshot.unavailable();
    }
    return FullTextRefinementSnapshot(
      status: FullTextRefinementStatus.ready,
      document: RefinedFullTextDocument(
        sessionId: directory.replaceFirst('dir', 'record'),
        modelId: 'local',
        fullText: '录后的水彩',
        sourceAudioSamples: 976000,
        sampleRate: 16000,
        createdAt: DateTime.utc(2026, 11),
        initializationMs: 0,
        decodeMs: 2,
        realTimeFactor: .1,
        peakRssBytes: 1,
        sourceTimelineFingerprint: sourceTimelineFingerprint(const []),
        segments: const [
          RefinedFullTextSegment(
            startSample: 32000,
            endSample: 64000,
            text: '录后的水彩',
            language: 'zh',
            emotion: '',
            event: '',
          ),
        ],
      ),
    );
  }
}

class _UiPreferences extends HomePreferences {
  final _ids = <String>{};
  bool visible = true;
  bool left = false;
  double y = 1;
  @override
  bool isPinned(String id) => _ids.contains(id);
  @override
  Iterable<String> get pinnedIds => _ids.toList().reversed;
  @override
  bool get showRecorder => visible;
  @override
  bool get recorderOnLeft => left;
  @override
  double get recorderY => y;
  @override
  Future<void> setPinned(String id, bool value) async {
    if (value) {
      _ids.add(id);
    } else {
      _ids.remove(id);
    }
    notifyListeners();
  }

  @override
  Future<void> setShowRecorder(bool value) async {
    visible = value;
    notifyListeners();
  }

  @override
  Future<void> moveRecorder({required bool left, required double y}) async {
    this.left = left;
    this.y = y;
    notifyListeners();
  }
}

void main() {
  test('archive origin survives reopening an archived audio import', () {
    final local = SessionSummary.fromMap({});
    final audio = SessionSummary.fromMap({'isAudioImport': true});
    final archive = SessionSummary.fromMap({
      'importedFromSessionId': 'interview',
    });
    final archivedAudio = SessionSummary.fromMap({
      'importedFromSessionId': 'interview',
      'isAudioImport': true,
    });
    expect(sessionSourceLabel(local), l10n.homeLocalRecording);
    expect(sessionSourceLabel(audio), l10n.homeImportedAudio);
    expect(sessionSourceLabel(archive), l10n.homeArchiveOrigin);
    expect(sessionSourceLabel(archivedAudio), l10n.homeArchiveOrigin);
    expect(sessionDateLabel(archivedAudio), sessionDateLabel(local));
    expect(sessionDateLabel(audio), isNot(sessionDateLabel(local)));
  });

  test(
    'Home preferences serialize concurrent changes and survive restart',
    () async {
      final dir = await Directory.systemTemp.createTemp('momentai-home-test');
      addTearDown(() => dir.delete(recursive: true));
      final first = HomePreferences(directory: () async => dir);
      await Future.wait([
        first.setPinned('a', true),
        first.setPinned('b', true),
        first.setShowRecorder(false),
        first.moveRecorder(left: true, y: .35),
      ]);
      first.dispose();
      final next = HomePreferences(directory: () async => dir);
      await next.initialize();
      expect(next.showRecorder, isFalse);
      expect(next.recorderOnLeft, isTrue);
      expect(next.recorderY, .35);
      expect(next.isPinned('a'), isTrue);
      expect(next.pinnedIds, ['b', 'a']);
      await next.setPinned('a', false);
      expect(next.isPinned('a'), isFalse);
      next.dispose();
    },
  );
  late _Repository repository;
  late AppCoordinator coordinator;
  late HomePreferences preferences;
  late List<String> asked, shared;
  SearchNavigationTarget? target;
  String? hitSession;
  Future<void> home(WidgetTester tester, {_Capture? capture}) async {
    repository = _Repository();
    coordinator = AppCoordinator(
      captureGateway: capture ?? _Capture(),
      sessionRepository: repository,
      systemGateway: _System(),
    );
    await coordinator.refresh();
    preferences = _UiPreferences();
    asked = [];
    shared = [];
    target = null;
    hitSession = null;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildProductTheme(),
        home: Scaffold(
          body: ProductHomePage(
            coordinator: coordinator,
            preferences: preferences,
            gateway: _Experience(),
            onOpenCapture: () {},
            onImport: () {},
            onOpenStorage: () {},
            onOpenSession: (_) {},
            onOpenRecovery: (_) {},
            onOpenPrivacy: () {},
            onOpenModels: () {},
            onOpenSearchHit: (record, hit) {
              hitSession = record.sessionId;
              target = hit;
            },
            onAskAi: (rows) {
              asked = rows.map((r) => r.sessionId).toList();
              return true;
            },
            onShareSelection: (rows) async {
              shared = rows.map((r) => r.sessionId).toList();
            },
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'home prioritizes live and paused capture, then restores older recovery notices',
    (tester) async {
      RecoveryCandidate candidate(String id, String dir) => RecoveryCandidate(
        sessionId: id,
        directory: dir,
        state: 'recording',
        committedMs: 105000,
        rpoMs: 0,
        rpoPass: true,
      );
      final own = candidate('live', '/private/recordings/live');
      final older = candidate('orphan', '/recordings/orphan');
      final capture = _Capture()..candidates = [own, older];
      PoCSnapshot snap(String state) => PoCSnapshot.fromMap({
        'state': state,
        'sessionId': 'live',
        'directory': '/recordings/live',
        'capturedMs': 120000,
        'committedMs': 120000,
      });
      capture.current = snap('recording');
      await home(tester, capture: capture);
      for (final state in ['recording', 'paused', 'interrupted']) {
        capture.current = snap(state);
        await coordinator.refresh();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('home-active-recording')), findsOneWidget);
        expect(find.text(l10n.unfinishedRecordingFound), findsNothing);
        expect(coordinator.recoveryCandidates, [older]);
        await expectLater(coordinator.recoverSession(own), throwsStateError);
        coordinator.clearError();
      }
      capture.current = PoCSnapshot.idle();
      capture.candidates = [older];
      await coordinator.refresh();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('home-active-recording')), findsNothing);
      expect(find.text(l10n.unfinishedRecordingFound), findsOneWidget);
      expect(coordinator.recoveryCandidates, [older]);
    },
  );

  Finder row(int i) => find.byKey(ValueKey('product-session-record-$i'));

  testWidgets(
    'home search stays aligned when the clear button appears and disappears',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(402, 874);
      addTearDown(tester.view.reset);
      await home(tester);
      final field = find.byKey(const Key('records-search-field'));
      final bounds = tester.getRect(field);
      final minimum =
          Theme.of(tester.element(field)).platform == TargetPlatform.iOS
          ? 44
          : 48;
      expect(bounds.height, greaterThanOrEqualTo(minimum));
      await tester.enterText(field, '访谈');
      await tester.pumpAndSettle();
      expect(tester.getRect(field), bounds);
      await tester.tap(find.byTooltip(l10n.clearSearch));
      await tester.pumpAndSettle();
      expect(tester.getRect(field), bounds);
      expect(row(0), findsOneWidget);
    },
    variant: TargetPlatformVariant({
      TargetPlatform.android,
      TargetPlatform.iOS,
    }),
  );

  Future<void> multi(WidgetTester tester) async {
    await tester.longPress(row(0));
    await tester.pumpAndSettle();
    expect(find.text(l10n.homePin), findsOneWidget);
    await tester.tap(find.text(l10n.homeSelectRecords));
    await tester.pumpAndSettle();
    await tester.tap(row(2));
    await tester.pumpAndSettle();
    expect(find.text(l10n.homeSelectedCount(2)), findsOneWidget);
  }

  testWidgets('records share local-day headings and pinning preserves dates', (
    tester,
  ) async {
    await home(tester);
    final now = DateTime.now();
    final yesterday = DateTime(now.year, now.month, now.day - 1, 9);
    final old = DateTime(now.year - 2, 12, 14);
    final times = [now, DateTime(now.year, now.month, now.day), yesterday, old];
    repository.items.clear();
    repository.items.addAll([
      for (final (index, date) in times.indexed)
        SessionSummary.fromMap({
          'sessionId': 'record-$index',
          'directory': 'dir-$index',
          'state': 'completed',
          'title': index == 1 ? defaultSessionTitle(date) : '访谈 $index',
          'transcriptCount': 1,
          'startedAtWall': date.toUtc().toIso8601String(),
        }),
    ]);
    await coordinator.refreshSessions();
    await tester.pumpAndSettle();
    expect(find.text(l10n.homeToday), findsOneWidget);
    expect(find.text(l10n.homeRecordingAtTime('00:00')), findsOneWidget);
    expect(repository.items[1].title, defaultSessionTitle(times[1]));
    expect(
      homeDayLabel(DateTime(2025, 12, 31), DateTime(2026)),
      l10n.yesterday,
    );
    expect(find.text(homeDayLabel(yesterday, now)), findsOneWidget);
    expect(find.textContaining(old.year.toString()), findsOneWidget);
    expect(find.byKey(const ValueKey('home-group-record-1')), findsNothing);
    expect(
      tester.getBottomLeft(find.text(l10n.homeToday)).dy,
      lessThanOrEqualTo(tester.getTopLeft(row(0)).dy),
    );
    await preferences.setPinned('record-2', true);
    await tester.pumpAndSettle();
    expect(find.text(l10n.homePinned), findsOneWidget);
    expect(
      tester.getTopLeft(row(2)).dy,
      lessThan(tester.getTopLeft(row(0)).dy),
    );
    expect(
      find.descendant(
        of: row(2),
        matching: find.textContaining(
          formatSessionDate(yesterday, includeYear: yesterday.year != now.year),
        ),
      ),
      findsOneWidget,
    );
    expect(find.text(l10n.homeToday), findsOneWidget);
  });

  testWidgets(
    'home and its search results show only saved annotations and update after refresh',
    (tester) async {
      await home(tester);
      Finder icon(IconData value) =>
          find.descendant(of: row(0), matching: find.byIcon(value));
      const photo = Icons.camera_alt_outlined;
      const thought = Icons.edit_note_rounded;
      const highlight = Icons.outlined_flag_rounded;
      for (final value in [photo, thought, highlight]) {
        expect(icon(value), findsNothing);
      }
      final archived = {
        'sessionId': 'record-0',
        'directory': 'dir-0',
        'title': '访谈 0',
        'state': 'completed',
        'startedAtWall': '2026-12-01T10:00:00Z',
        'importedFromSessionId': 'interview',
        'imageCount': 3,
        'thoughtCount': 2,
        'bookmarkCount': 1,
      };
      repository.items[0] = SessionSummary.fromMap(archived);
      await coordinator.refreshSessions();
      await tester.pumpAndSettle();
      void expectAnnotations() {
        for (final entry in [(photo, 3), (thought, 2), (highlight, 1)]) {
          final indicator = find
              .ancestor(of: icon(entry.$1), matching: find.byType(Row))
              .first;
          expect(
            find.descendant(of: indicator, matching: find.text('${entry.$2}')),
            findsOneWidget,
          );
        }
        final label = tester.getSemantics(row(0)).label;
        expect(label, contains(l10n.photos858('3')));
        expect(label, contains(l10n.notes('2')));
        expect(label, contains(l10n.highlights('1')));
      }

      expectAnnotations();
      await tester.enterText(
        find.byKey(const Key('records-search-field')),
        '访谈 0',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('search-session-record-0')), findsOneWidget);
      expectAnnotations();
      repository.items[0] = SessionSummary.fromMap({
        ...archived,
        'thoughtCount': 0,
      });
      await coordinator.refreshSessions();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      expect(icon(thought), findsNothing);
      expect(icon(photo), findsOneWidget);
      expect(icon(highlight), findsOneWidget);
    },
  );

  testWidgets(
    'file-only and microphone recordings with post text are searchable and do not appear pending',
    (tester) async {
      await home(tester);
      for (final i in [0, 1]) {
        expect(
          find.descendant(
            of: row(i),
            matching: find.textContaining(l10n.homeAwaitingTranscript),
          ),
          findsNothing,
        );
      }
      expect(
        find.descendant(
          of: row(2),
          matching: find.textContaining(l10n.homeAwaitingTranscript),
        ),
        findsOneWidget,
      );
      await tester.enterText(
        find.byKey(const Key('records-search-field')),
        '水彩',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      for (final i in [0, 1]) {
        final result = find.byKey(
          ValueKey('search-hit-record-$i-post-32000-0:3'),
        );
        await tester.ensureVisible(result);
        await tester.tap(result);
        await tester.pumpAndSettle();
        expect(hitSession, 'record-$i');
        expect(target?.playbackId, 'post-32000-0');
        expect(target?.matchStart, 3);
      }
    },
  );
  testWidgets(
    'pin order, draggable shortcut and last record remain usable at 320pt and 2x',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(320, 640);
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await home(tester);
      await tester.longPress(row(1));
      await tester.pumpAndSettle();
      await tester.tap(find.text(l10n.homePin));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(row(1)).dy,
        lessThan(tester.getTopLeft(row(0)).dy),
      );
      final fab = find.byKey(const Key('product-primary-action'));
      final topRight = tester.getCenter(fab);
      await tester.drag(fab, const Offset(-210, -150));
      await tester.pumpAndSettle();
      expect(preferences.recorderOnLeft, isTrue);
      expect(preferences.recorderY, lessThan(1));
      expect(tester.getCenter(fab).dx, lessThan(topRight.dx));
      expect(tester.getCenter(fab).dy, lessThan(topRight.dy));
      await preferences.setShowRecorder(false);
      await tester.pumpAndSettle();
      expect(fab, findsNothing);
      expect(
        find.byKey(const Key('home-record')).hitTestable(),
        findsOneWidget,
      );
      await preferences.moveRecorder(left: false, y: 1);
      await preferences.setShowRecorder(true);
      await tester.pumpAndSettle();
      final list = find.byKey(const PageStorageKey('product-home'));
      await tester.fling(list, const Offset(0, -1200), 2200);
      await tester.pumpAndSettle();
      expect(row(7).hitTestable(), findsOneWidget);
      expect(
        tester.getBottomLeft(row(7)).dy,
        lessThan(tester.getTopLeft(fab).dy),
      );
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'home swipe follows touch; only confirmed deletion mutates storage',
    (tester) async {
      await home(tester);
      final original = tester.getTopLeft(row(0));
      final gesture = await tester.startGesture(tester.getCenter(row(0)));
      await gesture.moveBy(const Offset(-24, 0));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      expect(tester.getTopLeft(row(0)).dx, lessThan(original.dx - 15));
      expect(repository.items.length, 8);
      await gesture.moveBy(const Offset(-85, 0));
      await gesture.up();
      await tester.pumpAndSettle();
      final del = find.byKey(const ValueKey('home-delete-record-0'));
      await tester.tap(del);
      await tester.pumpAndSettle();
      expect(repository.items.length, 8);
      await tester.tap(find.text(l10n.cancel));
      await tester.pumpAndSettle();
      expect(row(0), findsOneWidget);
      await tester.drag(row(0), const Offset(-150, 0));
      await tester.pumpAndSettle();
      await tester.tap(del);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home-confirm-delete')));
      await tester.pumpAndSettle();
      expect(repository.items.length, 7);
      expect(row(0), findsNothing);
    },
  );
  testWidgets(
    'only explicitly selected records reach share or AI; partial deletes are retryable',
    (tester) async {
      await home(tester);
      await multi(tester);
      await tester.tap(find.text(l10n.homeShare));
      await tester.pumpAndSettle();
      expect(shared, isEmpty);
      await tester.tap(find.byKey(const Key('home-confirm-share')));
      await tester.pumpAndSettle();
      expect(shared, ['record-0', 'record-2']);
      await tester.tap(find.text(l10n.homeAskAi));
      await tester.pumpAndSettle();
      expect(asked, shared);
      await multi(tester);
      repository.failId = 'record-2';
      await tester.tap(find.text(l10n.delete353));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home-confirm-delete')));
      await tester.pumpAndSettle();
      expect(repository.items.any((r) => r.sessionId == 'record-0'), isFalse);
      expect(find.text(l10n.homeSelectedCount(1)), findsOneWidget);
      expect(find.text(l10n.homeDeletePartial(1, 1)), findsOneWidget);
      repository.failId = null;
      await tester.tap(find.text(l10n.delete353));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('home-confirm-delete')));
      await tester.pumpAndSettle();
      expect(repository.items.length, 6);
      expect(find.byKey(const Key('home-record')), findsOneWidget);
    },
  );
  testWidgets(
    'search on Home finds a note outside the initial viewport and hands its anchor to detail',
    (tester) async {
      await home(tester);
      await tester.enterText(
        find.byKey(const Key('records-search-field')),
        '配置',
      );
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pumpAndSettle();
      final hit = find.byKey(
        const ValueKey('search-hit-record-6-thought_at_56:6'),
      );
      expect(hit, findsOneWidget);
      await tester.tap(hit);
      await tester.pumpAndSettle();
      expect(hitSession, 'record-6');
      expect(target?.playbackId, 'thought_at_56');
      expect(target?.query, '配置');
      expect(target?.matchStart, 6);
    },
  );
}
