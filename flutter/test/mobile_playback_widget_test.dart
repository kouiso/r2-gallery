import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/api/client.dart';
import 'package:r2_gallery/src/api/models.dart';
import 'package:r2_gallery/src/api/review_meta.dart';
import 'package:r2_gallery/src/playback/mobile_playback.dart';
import 'package:r2_gallery/src/playback/playback_session.dart';
import 'package:r2_gallery/src/state/app_state.dart';
import 'package:r2_gallery/src/ui/theme.dart';
import 'package:r2_gallery/src/ui/video_view.dart';
import 'package:r2_gallery/src/ui/viewer_screen.dart';

import 'support/fake_playback.dart';
import 'support/fake_video.dart';

const _captureKey = ValueKey('mobile-playback-evidence');

Future<void> _capture(WidgetTester tester, String name) async {
  const dir = String.fromEnvironment('MOBILE_PLAYBACK_EVIDENCE_DIR');
  if (dir.isEmpty) return;
  final boundary = tester.renderObject<RenderRepaintBoundary>(
    find.byKey(_captureKey),
  );
  await tester.runAsync(() async {
    final image = await boundary.toImage(pixelRatio: 1);
    try {
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File('$dir/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(data!.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  });
}

class _UnpreparedPort extends FakePlaybackPort {
  static const reason = 'システムの再生操作を準備できませんでした';
  @override
  Future<void> bind(PlaybackSession session) async {
    supported = false;
    await super.bind(session);
    session.message = reason;
  }
}

class _NoMetaApi extends ApiClient {
  @override
  Future<ReviewMeta?> meta(String libId, String key) async => null;
}

class _AccountApp extends AppState {
  _AccountApp(this.accountId) : super(bakedEndpoint: '', bakedToken: '');
  final String accountId;
  @override
  String? get offlineAccountId => accountId;
  @override
  bool canReadOffline(String lib) => connected && !locked && lib == 'a';
}

void main() {
  setUpAll(() async {
    final icons = FontLoader('MaterialIcons')
      ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf'));
    await icons.load();
    final japanese = FontLoader('R2GalleryJP');
    for (final weight in ['Regular', 'Bold']) {
      japanese.addFont(rootBundle.load('assets/fonts/R2GalleryJP-$weight.otf'));
    }
    await japanese.load();
  });

  for (final scale in [1.3, 2.0]) {
    testWidgets('日本語の再生方法・小窓・背景再生を同じ動画へ接続する $scale', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final port = FakePlaybackPort();
      final owner = PlaybackCoordinator(port);
      final video = FakeVideo();
      final chrome = <bool>[];
      await tester.pumpWidget(
        RepaintBoundary(
          key: _captureKey,
          child: MaterialApp(
            theme: buildAppTheme(),
            locale: AppTypography.locale,
            home: Scaffold(
              body: VideoView(
                url: 'https://fixture.invalid/private.mp4',
                controllerFactory: (_) => video,
                playbackCoordinator: owner,
                onControlsVisibleChange: chrome.add,
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      expect(video.value.isPlaying, isTrue);
      final session = owner.current!;
      expect(session.controller, same(video));
      await tester.tap(find.byTooltip('再生方法'));
      await tester.pumpAndSettle();
      expect(find.text('バックグラウンド再生'), findsOneWidget);
      expect(find.text('小窓で再生'), findsOneWidget);
      final title = tester.element(find.text('バックグラウンド再生'));
      expect(
        DefaultTextStyle.of(title).style.fontFamily,
        AppTypography.fontFamily,
      );
      expect(
        DefaultTextStyle.of(title).style.decoration,
        isNot(TextDecoration.underline),
      );
      expect(session.backgroundAllowed, isTrue);
      await _capture(tester, 'playback-menu-$scale');
      await tester.tap(find.byType(Switch));
      await tester.pump();
      expect(session.backgroundAllowed, isFalse);
      await tester.tap(find.text('小窓で再生'));
      await tester.pumpAndSettle();
      expect(port.pipRequests, 1);
      expect(session.pipPending, isTrue);
      expect(chrome.last, isFalse);
      session.pipChanged(true);
      await tester.pump();
      expect(find.byTooltip('再生方法'), findsNothing);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump();
      expect(video.value.isPlaying, isTrue);
      await session.seek(const Duration(seconds: 37));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      session.pipChanged(false);
      await tester.pump();
      await tester.pump();
      expect(video.value.position, const Duration(seconds: 37));
      expect(owner.current, same(session));
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
      expect(video.disposed, isTrue);
      expect(port.bound, isNull);
      expect(port.focus, isFalse);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('署名URLの差し替えで、選んだバックグラウンド再生を新しいセッションへ引き継ぐ', (tester) async {
    final port = FakePlaybackPort();
    final owner = PlaybackCoordinator(port);
    final made = <FakeVideo>[];
    Widget view(String url) => MaterialApp(
      home: Scaffold(
        body: VideoView(
          url: url,
          controllerFactory: (_) {
            final v = FakeVideo();
            made.add(v);
            return v;
          },
          playbackCoordinator: owner,
        ),
      ),
    );
    await tester.pumpWidget(view('https://fixture.invalid/a.mp4?e=1'));
    await tester.pump();
    await tester.pump();
    final first = owner.current!;
    await first.setBackgroundAllowed(true);
    expect(first.backgroundAllowed, isTrue);
    await tester.pumpWidget(view('https://fixture.invalid/a.mp4?e=2'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(made, hasLength(2));
    final second = owner.current!;
    expect(second, isNot(same(first)));
    expect(second.backgroundAllowed, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('署名URLの差し替えで、切ったバックグラウンド再生も新しいセッションへ引き継ぐ', (tester) async {
    final port = FakePlaybackPort();
    final owner = PlaybackCoordinator(port);
    final made = <FakeVideo>[];
    Widget view(String url) => MaterialApp(
      home: Scaffold(
        body: VideoView(
          url: url,
          controllerFactory: (_) {
            final v = FakeVideo();
            made.add(v);
            return v;
          },
          playbackCoordinator: owner,
        ),
      ),
    );
    await tester.pumpWidget(view('https://fixture.invalid/a.mp4?e=1'));
    await tester.pump();
    await tester.pump();
    final first = owner.current!;
    await first.setBackgroundAllowed(false);
    expect(first.backgroundAllowed, isFalse);
    await tester.pumpWidget(view('https://fixture.invalid/a.mp4?e=2'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(made, hasLength(2));
    final second = owner.current!;
    expect(second, isNot(same(first)));
    expect(second.backgroundAllowed, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  for (final restoring in [false, null]) {
    for (final turnedOff in [false, true]) {
      final route = restoring == null ? '古い経路' : 'native の判定';
      final choice = turnedOff ? '利用者が切っていればオフ' : '切っていなければオン';
      testWidgets('小窓を×で閉じて署名URLが差し替わっても、$choiceのまま（$route）', (tester) async {
        final port = FakePlaybackPort();
        final owner = PlaybackCoordinator(port);
        final made = <FakeVideo>[];
        Widget view(String url) => MaterialApp(
          home: Scaffold(
            body: VideoView(
              url: url,
              playbackLibrary: 'a',
              playbackKey: 'folder/one.mp4',
              controllerFactory: (_) {
                final v = FakeVideo();
                made.add(v);
                return v;
              },
              playbackCoordinator: owner,
            ),
          ),
        );
        addTearDown(
          () => tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          ),
        );
        await tester.pumpWidget(view('https://fixture.invalid/a.mp4?e=1'));
        await tester.pump();
        await tester.pump();
        final first = owner.current!;
        if (turnedOff) await first.setBackgroundAllowed(false);
        expect(await first.enterPip(const Rect.fromLTWH(0, 0, 9, 9)), isTrue);
        first.pipChanged(true);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.inactive,
        );
        await tester.pump();
        expect(made.single.value.isPlaying, isTrue);
        first.pipChanged(false, restoring: restoring);
        await tester.pump(const Duration(milliseconds: 300));
        await tester.pump();
        expect(made.single.value.isPlaying, isFalse, reason: '×は今の再生を止める');
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        await tester.pump();
        expect(made.single.value.isPlaying, isFalse, reason: '戻っても勝手に鳴らさない');

        await tester.pumpWidget(view('https://fixture.invalid/a.mp4?e=2'));
        await tester.pump();
        await tester.pump();
        await tester.pump();
        final second = owner.current!;
        expect(second, isNot(same(first)));
        expect(second.backgroundAllowed, !turnedOff);
        // 開き直した時に読む、覚えた選択の方も確かめる
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
        await tester.pumpWidget(view('https://fixture.invalid/a.mp4?e=3'));
        await tester.pump();
        await tester.pump();
        expect(owner.current!.backgroundAllowed, !turnedOff);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      });
    }
  }

  testWidgets('背景再生を準備できない端末では、署名URLの差し替えで理由の文言を置き換えない', (tester) async {
    final owner = PlaybackCoordinator(_UnpreparedPort());
    Widget view(String url) => MaterialApp(
      home: Scaffold(
        body: VideoView(
          url: url,
          controllerFactory: (_) => FakeVideo(),
          playbackCoordinator: owner,
        ),
      ),
    );
    await tester.pumpWidget(view('https://fixture.invalid/a.mp4?e=1'));
    await tester.pump();
    await tester.pump();
    // 再生を始めると文言は消えるので、止めた状態で差し替える
    await owner.current!.pause();
    await tester.pumpWidget(view('https://fixture.invalid/a.mp4?e=2'));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(owner.current!.message, _UnpreparedPort.reason);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  testWidgets('ページを離れて同じ動画へ戻っても、切ったバックグラウンド再生を引き継ぐ', (tester) async {
    final port = FakePlaybackPort();
    final owner = PlaybackCoordinator(port);
    final made = <FakeVideo>[];
    Widget view() => MaterialApp(
      home: Scaffold(
        body: VideoView(
          url: 'https://fixture.invalid/a.mp4',
          playbackLibrary: 'a',
          playbackKey: 'folder/one.mp4',
          controllerFactory: (_) {
            final v = FakeVideo();
            made.add(v);
            return v;
          },
          playbackCoordinator: owner,
        ),
      ),
    );
    await tester.pumpWidget(view());
    await tester.pump();
    await tester.pump();
    final first = owner.current!;
    await first.setBackgroundAllowed(false);
    expect(first.backgroundAllowed, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(view());
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(made, hasLength(2));
    final second = owner.current!;
    expect(second, isNot(same(first)));
    expect(second.backgroundAllowed, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  // VideoView へ動画の key を渡すのはビューワーの役目なので、VideoView 単体ではこの渡し忘れを拾えない
  testWidgets('ビューワーを開き直しても、切ったバックグラウンド再生を引き継ぐ', (tester) async {
    final owner = PlaybackCoordinator(FakePlaybackPort());
    MobilePlayback.coordinator = owner;
    addTearDown(() => MobilePlayback.coordinator = null);
    final app = AppState(
      api: _NoMetaApi(),
      bakedEndpoint: '',
      bakedToken: '',
      isWeb: false,
    );
    Widget view() => MaterialApp(
      home: ViewerScreen(
        app: app,
        lib: 'a',
        items: const [
          MediaItem(
            key: 'folder/one.mp4',
            type: 'video',
            url: 'https://fixture.invalid/a.mp4',
          ),
        ],
        videoFactory: (_) => FakeVideo(),
      ),
    );
    await tester.pumpWidget(view());
    await tester.pump();
    await tester.pump();
    final first = owner.current!;
    await first.setBackgroundAllowed(false);
    expect(first.backgroundAllowed, isFalse);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(view());
    await tester.pump();
    await tester.pump();
    await tester.pump();
    final second = owner.current!;
    expect(second, isNot(same(first)));
    expect(second.backgroundAllowed, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    app.dispose();
  });

  testWidgets('リトライで作り直しても、切ったバックグラウンド再生を引き継ぐ', (tester) async {
    final port = FakePlaybackPort();
    final owner = PlaybackCoordinator(port);
    final made = <FakeVideo>[];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: VideoView(
            url: 'https://fixture.invalid/a.mp4',
            playbackLibrary: 'a',
            playbackKey: 'folder/one.mp4',
            controllerFactory: (_) {
              final v = FakeVideo();
              made.add(v);
              return v;
            },
            playbackCoordinator: owner,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    final first = owner.current!;
    await first.setBackgroundAllowed(false);
    expect(first.backgroundAllowed, isFalse);

    final broken = made.single;
    broken.value = broken.value.copyWith(errorDescription: 'lost connection');
    await tester.pump();
    expect(find.text('再生できませんでした'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.replay));
    await tester.pump();
    await tester.pump();
    await tester.pump();
    expect(made, hasLength(2));
    final second = owner.current!;
    expect(second, isNot(same(first)));
    expect(second.backgroundAllowed, isFalse);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });

  test('接続先が違う同じ動画キーには、切った背景再生を混ぜない', () async {
    final port = FakePlaybackPort();
    final owner = PlaybackCoordinator(port);
    final firstApp = _AccountApp('account-a')..connected = true;
    final secondApp = _AccountApp('account-b')..connected = true;
    PlaybackBinding bind(AppState app) => PlaybackBinding.attach(
      controller: FakeVideo(),
      app: app,
      library: 'a',
      mediaKey: 'folder/one.mp4',
      coordinator: owner,
    )!;

    final first = bind(firstApp);
    await first.session.initialize();
    await first.session.setBackgroundAllowed(false);
    await first.close();

    final otherAccount = bind(secondApp);
    await otherAccount.session.initialize();
    expect(otherAccount.session.backgroundAllowed, isTrue);
    await otherAccount.close();

    final sameAccount = bind(firstApp);
    await sameAccount.session.initialize();
    expect(sameAccount.session.backgroundAllowed, isFalse);
    await sameAccount.close();
    firstApp.dispose();
    secondApp.dispose();
  });

  testWidgets('非対応のOS操作を成功表示せず、基本再生を維持する', (tester) async {
    final port = FakePlaybackPort()..supported = false;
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
    await tester.tap(find.byTooltip('再生方法'));
    await tester.pumpAndSettle();
    expect(tester.widget<Switch>(find.byType(Switch)).onChanged, isNull);
    await tester.tap(find.text('小窓で再生'));
    await tester.pump();
    expect(port.pipRequests, 0);
    expect(video.value.isPlaying, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(video.disposed, isTrue);
  });

  testWidgets('操作バーの金色小窓ボタンから小窓へ入る', (tester) async {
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
    expect(video.value.isPlaying, isTrue);
    final session = owner.current!;
    expect(session.pipSupported, isTrue);
    final button = find.byKey(const ValueKey('pip-button'));
    expect(button, findsOneWidget);
    // 金のアクセント色で描く（#197 の案）
    final icon = tester.widget<Icon>(
      find.descendant(of: button, matching: find.byType(Icon)),
    );
    expect(icon.color, AppColors.accent);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(port.pipRequests, 1);
    expect(session.pipPending, isTrue);
    session.pipChanged(true);
    await tester.pump();
    expect(session.pip, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(video.disposed, isTrue);
  });

  testWidgets('非表示ページはdecoder所有権を奪わず、再表示で位置を保つ', (tester) async {
    final owner = PlaybackCoordinator(FakePlaybackPort());
    final videos = <FakeVideo>[];
    Future<void> host(bool active) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: VideoView(
              url: 'https://fixture.invalid/a.mp4',
              active: active,
              playbackCoordinator: owner,
              controllerFactory: (_) {
                final video = FakeVideo();
                videos.add(video);
                return video;
              },
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
    }

    await host(false);
    expect(owner.current, isNull);
    expect(videos.single.value.isInitialized, isFalse);
    await host(true);
    await owner.current!.seek(const Duration(seconds: 31));
    await host(false);
    expect(videos.first.disposed, isTrue);
    expect(videos.last.value.isInitialized, isFalse);
    await host(true);
    expect(videos.last.value.isPlaying, isTrue);
    expect(videos.last.value.position, const Duration(seconds: 31));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
  });
}
