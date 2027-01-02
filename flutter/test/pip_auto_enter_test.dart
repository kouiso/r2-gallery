import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/playback/mobile_playback.dart';
import 'package:r2_gallery/src/playback/playback_session.dart';
import 'package:r2_gallery/src/state/app_state.dart';
import 'package:r2_gallery/src/store/lock_platform.dart';
import 'package:r2_gallery/src/ui/theme.dart';
import 'package:r2_gallery/src/ui/video_view.dart';

import 'support/fake_playback.dart';
import 'support/fake_video.dart';

const _rect = Rect.fromLTWH(0, 0, 320, 180);

PlaybackSession _make(
  FakePlaybackPort port,
  FakeVideo video, {
  bool Function()? locked,
  bool Function()? canEnter,
}) => PlaybackCoordinator(port).create(
  controller: video,
  authorize: () async => true,
  backgroundBudget: () async => null,
  onRelock: () {},
  canEnterPip: canEnter,
  isLocked: locked,
);

/// エンジンと同じく、前の通知の処理を待たずに続けて送る。
Future<void> _send(PlaybackSession session, List<AppLifecycleState> states) =>
    Future.wait([for (final state in states) session.lifecycle(state)]);

/// 小窓の返事を [answer] まで返さない。
class _SlowPip extends FakePlaybackPort {
  final answer = Completer<void>();
  @override
  Future<bool> enterPip(PlaybackSession session, Rect rect) async {
    await answer.future;
    return super.enterPip(session, rect);
  }
}

bool _everArmed(FakePlaybackPort port) => port.arms.any((a) => a.$1);

class _Gated extends FakeVideo {
  _Gated(this.gate);
  final Completer<void> gate;
  @override
  Future<void> initialize() async {
    await gate.future;
    await super.initialize();
  }
}

class _Clock implements LockClock {
  int now = 0;
  @override
  Future<ClockReading> read() async => (boot: now, mono: now, wall: now);
}

class _App extends AppState {
  _App(_Clock clock) : super(clock: clock, bakedEndpoint: '', bakedToken: '');
  @override
  String? get offlineAccountId => 'synthetic';
  @override
  bool canReadOffline(String lib) => connected && !locked && lib == 'lib';
}

void main() {
  group('自動で小窓に入る条件（native へ知らせる armed）', () {
    test('再生中だけ入る設定になり、一時停止で外れ、再生でまた入る', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      expect(_everArmed(port), isFalse, reason: '読み込み後・再生前は入らない');
      await session.play();
      expect(port.arms.last, (true, 16, 9));
      await session.pause();
      expect(port.arms.last.$1, isFalse);
      await session.play();
      expect(port.arms.last, (true, 16, 9));
      await session.close();
    });

    test('読み込み中（initialize が終わる前）は入る設定にならない', () async {
      final port = FakePlaybackPort();
      final gate = Completer<void>();
      final video = _Gated(gate);
      final session = _make(port, video);
      final loading = session.initialize();
      await Future<void>.delayed(Duration.zero);
      expect(video.value.isInitialized, isFalse);
      expect(_everArmed(port), isFalse, reason: '読み込み中は入らない');
      gate.complete();
      await loading;
      await session.play();
      expect(_everArmed(port), isTrue, reason: '読み込みが終わって再生すれば入る');
      await session.close();
    });

    test('ロック中は入る設定にならない', () async {
      final port = FakePlaybackPort();
      final session = _make(port, FakeVideo(), locked: () => true);
      await session.initialize();
      await session.play();
      expect(_everArmed(port), isFalse);
      await session.close();
    });

    test('毎回ロックは入る設定にならない', () async {
      final port = FakePlaybackPort();
      final session = _make(port, FakeVideo(), canEnter: () => false);
      await session.initialize();
      await session.play();
      expect(_everArmed(port), isFalse);
      await session.close();
    });

    test('非対応の端末は入る設定にならない', () async {
      final port = FakePlaybackPort()..supported = false;
      final session = _make(port, FakeVideo());
      await session.initialize();
      await session.play();
      expect(_everArmed(port), isFalse);
      await session.close();
    });

    test('背景再生を切ると入る設定が外れ、戻すと付き直す', () async {
      final port = FakePlaybackPort();
      final session = _make(port, FakeVideo());
      await session.initialize();
      await session.play();
      expect(port.arms.last, (true, 16, 9));
      await session.setBackgroundAllowed(false);
      expect(port.arms.last.$1, isFalse);
      await session.setBackgroundAllowed(true);
      expect(port.arms.last, (true, 16, 9));
      await session.close();
    });

    test('背景再生を切った動画は自動小窓へ入らず、inactive で止まる', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      await session.lifecycle(AppLifecycleState.inactive);
      expect(video.value.isPlaying, isFalse);
      expect(session.pip, isFalse);
      expect(session.pipPending, isFalse);
      await session.close();
    });

    test('背景再生を切っても、ボタンで頼んだ小窓には入れる', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      expect(await session.enterPip(_rect), isTrue);
      session.pipChanged(true);
      expect(session.pip, isTrue);
      expect(video.value.isPlaying, isTrue);
      await session.close();
    });

    test('終了後・失敗後は入る設定が外れる', () async {
      for (final failed in [false, true]) {
        final port = FakePlaybackPort();
        final video = FakeVideo();
        final session = _make(port, video);
        await session.initialize();
        await session.play();
        expect(port.arms.last.$1, isTrue);
        video.value = failed
            ? video.value.copyWith(isPlaying: false, errorDescription: 'x')
            : video.value.copyWith(isPlaying: false, isCompleted: true);
        await Future<void>.delayed(Duration.zero);
        expect(port.arms.last.$1, isFalse, reason: failed ? '失敗後' : '終了後');
        await session.close();
      }
    });

    test('画面が裏に回ると外れ、戻って再生中ならまた入る', () async {
      final port = FakePlaybackPort();
      final session = _make(port, FakeVideo());
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      expect(port.arms.last.$1, isFalse);
      await session.lifecycle(AppLifecycleState.resumed);
      expect(port.arms.last.$1, isTrue);
      await session.close();
    });

    test('一時停止中にボタンで入っても、勝手に再生を始めない', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.pause();
      final plays = video.plays;
      expect(await session.enterPip(_rect), isTrue);
      session.pipChanged(true);
      expect(video.value.isPlaying, isFalse);
      expect(video.plays, plays);
      await session.close();
    });
  });

  group('ホームへ出た時', () {
    testWidgets('自動で入る設定なら、小窓の通知より先に inactive が来ても止めない', (tester) async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      expect(video.value.isPlaying, isTrue);
      session.pipChanged(true);
      expect(session.pip, isTrue);
      expect(video.value.isPlaying, isTrue);
      expect(port.exits, 0, reason: '頼んでいない小窓でも、入る設定の間は閉じない');
      await tester.pump(const Duration(seconds: 3));
      expect(video.value.isPlaying, isTrue);
      await session.close();
    });

    testWidgets('OS に断られても待ちの後は音声の背景再生へ残り、エラーは出さない', (tester) async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      expect(video.value.isPlaying, isTrue);
      await tester.pump(const Duration(seconds: 3));
      expect(video.value.isPlaying, isTrue);
      expect(session.message, isNull);
      expect(session.pip, isFalse);
      await session.close();
    });

    testWidgets('自動の小窓の通知が 2 秒より遅れても、閉じずに受け入れる', (tester) async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      await tester.pump(const Duration(milliseconds: 2500));
      session.pipChanged(true);
      expect(session.pip, isTrue);
      expect(port.exits, 0);
      expect(video.value.isPlaying, isTrue);
      await session.close();
    });

    test('背景再生を切って小窓を頼んだ後に画面が消えたら止まり、点け直せば小窓で再生できる', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      await session.enterPip(_rect);
      session.pipChanged(true);
      await session.lifecycle(AppLifecycleState.inactive);
      expect(video.value.isPlaying, isTrue);
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      expect(video.value.isPlaying, isFalse);
      expect(port.focus, isFalse);
      await session.play();
      expect(video.value.isPlaying, isFalse, reason: '画面が消えている間は鳴らさない');
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
      ]);
      await session.play();
      expect(video.value.isPlaying, isTrue);
      await session.close();
    });

    test('背景再生を切った小窓で画面を2回消しても、アプリへ戻れば再生を続ける', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      await session.enterPip(_rect);
      session.pipChanged(true);
      await session.lifecycle(AppLifecycleState.inactive);
      for (var i = 0; i < 2; i++) {
        await _send(session, [
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
        ]);
        expect(video.value.isPlaying, isFalse);
        await _send(session, [
          AppLifecycleState.hidden,
          AppLifecycleState.inactive,
        ]);
      }
      session.pipChanged(false, restoring: true);
      await session.lifecycle(AppLifecycleState.resumed);
      expect(video.value.isPlaying, isTrue);
      await session.close();
    });

    test('小窓を頼んだ直後に画面が消えても、小窓は閉じずに音だけ止める', () async {
      final port = _SlowPip();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      final entered = session.enterPip(_rect);
      await Future<void>.delayed(Duration.zero);
      await _send(session, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      port.answer.complete();
      expect(await entered, isTrue);
      expect(port.exits, 0);
      expect(video.value.isPlaying, isFalse);
      expect(port.focus, isFalse);
      session.pipChanged(true);
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
      ]);
      await session.play();
      expect(video.value.isPlaying, isTrue);
      await session.close();
    });

    test('画面が消えている間に小窓を断られても、戻れば続きから再生する', () async {
      final port = _SlowPip()..refuse = true;
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      final entered = session.enterPip(_rect);
      await Future<void>.delayed(Duration.zero);
      await _send(session, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      port.answer.complete();
      expect(await entered, isFalse);
      expect(video.value.isPlaying, isFalse);
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      expect(video.value.isPlaying, isTrue);
      expect(session.message, isNull);
      await session.close();
    });

    testWidgets('小窓の開始通知が画面の消えた間に遅れても、小窓は閉じない', (tester) async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      await session.enterPip(_rect);
      await _send(session, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      await tester.pump(const Duration(seconds: 4));
      expect(port.exits, 0);
      expect(session.pipPending, isTrue);
      session.pipChanged(true);
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
      ]);
      await session.play();
      expect(video.value.isPlaying, isTrue);
      expect(port.exits, 0);
      await session.close();
    });

    testWidgets('小窓の開始通知が来ないままアプリへ戻ったら、待ちを終えて操作ボタンへ戻す', (tester) async {
      final port = FakePlaybackPort();
      final session = _make(port, FakeVideo());
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      await session.enterPip(_rect);
      await _send(session, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      await tester.pump(const Duration(seconds: 4));
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await tester.pump(const Duration(seconds: 4));
      expect(session.pipPending, isFalse, reason: '操作ボタンを隠す待ちを残さない');
      expect(port.exits, 1);
      await session.close();
    });

    testWidgets('開始通知が来ないまま resumed まで戻ると、画面の操作ボタンが出る', (tester) async {
      final port = FakePlaybackPort();
      final owner = PlaybackCoordinator(port);
      final video = FakeVideo();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: VideoView(
              url: 'https://fixture.invalid/pending-pip.mp4',
              controllerFactory: (_) => video,
              playbackCoordinator: owner,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      final session = owner.current!;
      await session.setBackgroundAllowed(false);
      expect(find.byKey(const ValueKey('pip-button')), findsOneWidget);
      await session.enterPip(_rect);
      await tester.pump();
      expect(session.pipPending, isTrue);
      expect(find.byKey(const ValueKey('pip-button')), findsNothing);
      await _send(session, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      await tester.pump(const Duration(seconds: 4));
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(session.pipPending, isFalse);
      expect(find.byKey(const ValueKey('video-gestures')), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('video-gestures')));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byKey(const ValueKey('pip-button')), findsOneWidget);
    });

    test('画面が消えて戻るまでの通知が続けて届いても、戻れば再生を続ける', () async {
      final video = FakeVideo();
      final session = _make(FakePlaybackPort(), video);
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      await session.enterPip(_rect);
      session.pipChanged(true);
      await session.lifecycle(AppLifecycleState.inactive);
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      expect(video.value.isPlaying, isFalse);
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      expect(video.value.isPlaying, isTrue);
      await _send(session, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      expect(video.value.isPlaying, isTrue);
      await session.close();
    });

    test('背景再生を切った動画は、裏へ回る通知が続けて届いても止まる', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      await _send(session, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      expect(video.value.isPlaying, isFalse);
      expect(port.focus, isFalse);
      await session.close();
    });

    test('iOS の小窓は paused になるので、背景再生を切っていても止めない', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final video = FakeVideo();
      final session = _make(FakePlaybackPort(), video);
      await session.initialize();
      await session.play();
      await session.setBackgroundAllowed(false);
      await session.enterPip(_rect);
      session.pipChanged(true);
      await session.lifecycle(AppLifecycleState.inactive);
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      expect(video.value.isPlaying, isTrue);
      await session.close();
    });

    testWidgets('毎回ロックは、裏に回り切った時点で停止してロックする', (tester) async {
      // 猶予が無制限の偽物では実際の動きにならないので、AppState の猶予をそのまま使う
      final app = _App(_Clock())
        ..connected = true
        ..hasPin = true
        ..relockGraceMs = 0;
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final binding = PlaybackBinding.attach(
        controller: video,
        app: app,
        library: 'lib',
        coordinator: PlaybackCoordinator(port),
      )!;
      final session = binding.session;
      try {
        await session.initialize();
        await session.play();
        await session.lifecycle(AppLifecycleState.inactive);
        expect(video.value.isPlaying, isTrue, reason: 'inactive だけでは止めない');
        app.onBackground();
        await session.lifecycle(AppLifecycleState.paused);
        await tester.pump(const Duration(milliseconds: 2));
        await tester.pump();
        expect(app.locked, isTrue);
        expect(video.value.isPlaying, isFalse);
      } finally {
        await binding.close();
        app.dispose();
      }
    });

    test('頼んでいない小窓は、入る設定でなければ閉じる', () async {
      final port = FakePlaybackPort();
      final session = _make(port, FakeVideo());
      await session.initialize();
      await session.play();
      await session.pause();
      session.pipChanged(true);
      expect(session.pip, isFalse);
      expect(port.exits, 1);
      await session.close();
    });

    testWidgets('自動で入った小窓でも、猶予は入った時点から数えて超過で停止し再生を拒否する', (tester) async {
      final clock = _Clock();
      final app = _App(clock)
        ..connected = true
        ..hasPin = true
        ..relockGraceMs = 1000;
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final binding = PlaybackBinding.attach(
        controller: video,
        app: app,
        library: 'lib',
        coordinator: PlaybackCoordinator(port),
      )!;
      final session = binding.session;
      try {
        await session.initialize();
        await session.play();
        await session.lifecycle(AppLifecycleState.inactive);
        session.pipChanged(true);
        clock.now = 700;
        app.onBackground();
        clock.now = 1001;
        await tester.pump(const Duration(milliseconds: 1001));
        await tester.pump();
        expect(app.locked, isTrue);
        expect(video.value.isPlaying, isFalse);
        expect(session.pip, isFalse);
        await session.play();
        expect(video.value.isPlaying, isFalse);
      } finally {
        await binding.close();
        app.dispose();
      }
    });
  });

  group('小窓が閉じた理由（項目11）', () {
    test('native が「元に戻す」と決めたら、時間差を待たず止めない', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      session.pipChanged(true);
      session.pipChanged(false, restoring: true);
      await session.lifecycle(AppLifecycleState.resumed);
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(video.value.isPlaying, isTrue);
      expect(session.pip, isFalse);
      await session.close();
    });

    testWidgets('「元に戻す」と決めた後に resumed が届かなくても、3 秒で止めない', (tester) async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      session.pipChanged(true);
      session.pipChanged(false, restoring: true);
      await tester.pump(const Duration(seconds: 4));
      expect(video.value.isPlaying, isTrue, reason: '値がある時は時間で決めない');
      expect(video.pauses, 0);
      await session.close();
    });

    test('native が「×」と決めたら、すぐ止める。背景再生の選択は変えない', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      session.pipChanged(true);
      session.pipChanged(false, restoring: false);
      await Future<void>.delayed(Duration.zero);
      expect(video.value.isPlaying, isFalse);
      expect(port.bound, isNull);
      expect(session.backgroundAllowed, isTrue);
      await session.close();
    });

    for (final allowed in [false, true]) {
      testWidgets(
        allowed
            ? '背景再生を入れた動画は、小窓を戻す途中に画面を消しても鳴り続ける'
            : '背景再生を切った動画は、小窓を戻す途中に画面を消すと止まる',
        (tester) async {
          final port = FakePlaybackPort();
          final video = FakeVideo();
          final session = _make(port, video);
          await session.initialize();
          await session.play();
          await session.setBackgroundAllowed(allowed);
          await session.enterPip(_rect);
          await session.lifecycle(AppLifecycleState.inactive);
          session.pipChanged(true);
          session.pipChanged(false, restoring: true);
          await _send(session, [
            AppLifecycleState.hidden,
            AppLifecycleState.paused,
          ]);
          expect(video.value.isPlaying, allowed);
          await _send(session, [
            AppLifecycleState.hidden,
            AppLifecycleState.inactive,
            AppLifecycleState.resumed,
          ]);
          expect(video.value.isPlaying, isTrue);
          await session.close();
        },
      );
    }

    testWidgets('古い経路（値が無い）は従来の 250ms 判定を保険に残す', (tester) async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      session.pipChanged(true);
      session.pipChanged(false);
      await tester.pump(const Duration(milliseconds: 300));
      expect(video.value.isPlaying, isFalse);
      expect(session.backgroundAllowed, isTrue);
      await session.close();
    });
  });

  group('入れない理由（項目13・23）', () {
    test('ロック中・毎回ロック・その他で文言が分かれる', () async {
      final locked = _make(FakePlaybackPort(), FakeVideo(), locked: () => true);
      await locked.initialize();
      await locked.play();
      expect(await locked.enterPip(_rect), isFalse);
      expect(locked.message, 'ロック中は小窓で再生できません');
      await locked.close();

      final every = _make(
        FakePlaybackPort(),
        FakeVideo(),
        canEnter: () => false,
      );
      await every.initialize();
      await every.play();
      expect(await every.enterPip(_rect), isFalse);
      expect(every.message, '画面ロックの猶予が「毎回ロック」のため、小窓では再生できません');
      await every.close();

      final port = FakePlaybackPort()..refuse = true;
      final other = _make(port, FakeVideo());
      await other.initialize();
      await other.play();
      expect(await other.enterPip(_rect), isFalse);
      expect(other.message, '小窓再生はこの端末または設定では利用できません');
      expect(other.pipSettingsNeeded, isFalse);
      await other.close();
    });

    test('設定で未許可なら理由と「設定を開く」の元を持つ', () async {
      final port = FakePlaybackPort()..pipAllowed = false;
      final session = _make(port, FakeVideo());
      await session.initialize();
      await session.play();
      expect(await session.enterPip(_rect), isFalse);
      expect(session.message, '端末の設定で、このアプリの小窓表示が許可されていません');
      expect(session.pipSettingsNeeded, isTrue);
      await session.openPipSettings();
      expect(port.settingsOpened, 1);
      await session.close();
    });
  });

  group('小窓の中で終わる（項目24）', () {
    test('終わってもアプリごと閉じず、入る設定は外れ、小窓は残る', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      session.pipChanged(true);
      video.value = video.value.copyWith(isPlaying: false, isCompleted: true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(port.exits, 0);
      expect(port.arms.last.$1, isFalse);
      expect(session.pip, isTrue);
      await session.close();
    });

    test('ロックでは小窓ごと閉じる', () async {
      final port = FakePlaybackPort();
      final session = _make(port, FakeVideo());
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      session.pipChanged(true);
      session.authorizationChanged(connectionChanged: false, locked: true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(port.exits, greaterThanOrEqualTo(1));
      expect(session.pip, isFalse);
      await session.close();
    });

    test('小窓の中で終わった後にロックされても、小窓を閉じる依頼が native に受けられる', () async {
      final port = FakePlaybackPort();
      final video = FakeVideo();
      final session = _make(port, video);
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      session.pipChanged(true);
      video.value = video.value.copyWith(isPlaying: false, isCompleted: true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(
        port.bound,
        isNull,
        reason: '終了で clear 済み（native の snapshot は null）',
      );
      expect(port.pipSession, session.id);
      session.authorizationChanged(connectionChanged: false, locked: true);
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(port.droppedExits, 0, reason: 'session ガードで捨てられない');
      expect(port.exits, 1);
      expect(session.pip, isFalse);
      await session.close();
    });

    test('閉じない停止が走っている間にロックされても、小窓を閉じ忘れない', () async {
      final port = FakePlaybackPort();
      final session = _make(port, FakeVideo());
      await session.initialize();
      await session.play();
      await session.lifecycle(AppLifecycleState.inactive);
      session.pipChanged(true);
      final soft = session.stop(closePip: false);
      final hard = session.stop();
      await Future.wait([soft, hard]);
      expect(port.exits, 1);
      await session.close();
    });
  });

  group('画面の動き', () {
    Future<(PlaybackCoordinator, FakePlaybackPort, FakeVideo)> pumpView(
      WidgetTester tester,
    ) async {
      final port = FakePlaybackPort();
      final owner = PlaybackCoordinator(port);
      final video = FakeVideo();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(),
          home: Scaffold(
            body: VideoView(
              url: 'https://fixture.invalid/a.mp4',
              controllerFactory: (_) => video,
              playbackCoordinator: owner,
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      return (owner, port, video);
    }

    testWidgets('小窓に入ると上のシート・ダイアログが畳まれる', (tester) async {
      final (owner, _, video) = await pumpView(tester);
      final context = tester.element(find.byType(VideoView));
      showModalBottomSheet<void>(
        context: context,
        builder: (_) => const SizedBox(height: 80, child: Text('sheet-a')),
      );
      await tester.pumpAndSettle();
      showDialog<void>(
        context: context,
        builder: (_) => const AlertDialog(content: Text('dialog-b')),
      );
      await tester.pumpAndSettle();
      expect(find.text('sheet-a'), findsOneWidget);
      expect(find.text('dialog-b'), findsOneWidget);
      owner.current!.pipChanged(true);
      await tester.pumpAndSettle();
      expect(find.text('sheet-a'), findsNothing);
      expect(find.text('dialog-b'), findsNothing);
      expect(find.byType(VideoView), findsOneWidget);
      expect(video.value.isPlaying, isTrue);
    });

    testWidgets('いま見ていないページ（active: false）は再生しても入る設定にならない', (tester) async {
      final port = FakePlaybackPort();
      final owner = PlaybackCoordinator(port);
      final video = FakeVideo();
      Widget page(bool active) => MaterialApp(
        theme: buildAppTheme(),
        home: Scaffold(
          body: VideoView(
            url: 'https://fixture.invalid/a.mp4',
            active: active,
            controllerFactory: (_) => video,
            playbackCoordinator: owner,
          ),
        ),
      );
      await tester.pumpWidget(page(false));
      await tester.pump();
      await tester.pump();
      expect(_everArmed(port), isFalse, reason: '裏のページは入らない');
      await tester.pumpWidget(page(true));
      await tester.pump();
      await tester.pump();
      expect(_everArmed(port), isTrue, reason: '見ているページになれば入る');
    });

    testWidgets('小窓の中では終了表示を出さず、戻すと出る', (tester) async {
      final (owner, _, video) = await pumpView(tester);
      final session = owner.current!;
      session.pipChanged(true);
      await tester.pump();
      video.value = video.value.copyWith(isPlaying: false, isCompleted: true);
      await tester.pump();
      await tester.pump();
      expect(find.text('再生が終了しました'), findsNothing);
      session.pipChanged(false, restoring: true);
      await session.lifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(find.text('再生が終了しました'), findsOneWidget);
    });

    testWidgets('開始通知が来ないまま画面が消えて再生が終わっても、戻るとリプレイが出る', (tester) async {
      final (owner, _, video) = await pumpView(tester);
      final session = owner.current!;
      await session.enterPip(_rect);
      await tester.pump();
      expect(find.byTooltip('再生方法'), findsNothing);
      await _send(session, [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]);
      video.value = video.value.copyWith(
        isPlaying: false,
        isCompleted: true,
        position: video.value.duration,
      );
      await tester.pump(const Duration(seconds: 4));
      await _send(session, [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]);
      await tester.pump(const Duration(seconds: 4));
      await tester.pump();
      expect(session.pipPending, isFalse);
      // 終了表示の時は操作バーでなくリプレイが出る。
      expect(find.text('再生が終了しました'), findsOneWidget);
      expect(find.byIcon(Icons.replay), findsOneWidget);
    });

    testWidgets('許可が無い時は理由と「設定を開く」を出し、押すと設定へ行く', (tester) async {
      final (_, port, _) = await pumpView(tester);
      port.pipAllowed = false;
      await tester.tap(find.byTooltip('再生方法'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('小窓で再生'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('端末の設定で、このアプリの小窓表示が許可されていません'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('設定を開く'));
      await tester.pump();
      expect(port.settingsOpened, 1);
    });

    testWidgets('許可の問題でない失敗では「設定を開く」を出さない', (tester) async {
      final (_, port, _) = await pumpView(tester);
      port.refuse = true;
      await tester.tap(find.byTooltip('再生方法'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('小窓で再生'));
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: find.byType(SnackBar),
          matching: find.text('小窓再生はこの端末または設定では利用できません'),
        ),
        findsOneWidget,
      );
      expect(find.text('設定を開く'), findsNothing);
    });
  });
}
