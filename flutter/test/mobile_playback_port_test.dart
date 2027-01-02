import 'dart:async';

import 'package:audio_session/audio_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/playback/mobile_playback.dart';
import 'package:r2_gallery/src/playback/playback_session.dart';

import 'support/fake_video.dart';

class _Audio extends Fake implements AudioSession {
  final activations = <bool>[];
  bool grant = true;
  // 実物のプラグインは断られた要求も持ち続け、残っている間は OS に聞かず成功を返す。
  bool _held = false;
  @override
  Future<void> configure(AudioSessionConfiguration configuration) async {}
  @override
  Future<bool> setActive(
    bool active, {
    AVAudioSessionSetActiveOptions? avAudioSessionSetActiveOptions,
    AndroidAudioFocusGainType? androidAudioFocusGainType,
    AndroidAudioAttributes? androidAudioAttributes,
    bool? androidWillPauseWhenDucked,
    AudioSessionConfiguration fallbackConfiguration =
        const AudioSessionConfiguration.music(),
  }) async {
    activations.add(active);
    if (!active) {
      _held = false;
      return true;
    }
    if (_held) return true;
    _held = true;
    return grant;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.r2gallery.app/playback');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Audio audio;
  late NativePlaybackPort port;
  late PlaybackCoordinator owner;
  late PlaybackSession session;
  late FakeVideo video;
  late List<MethodCall> calls;
  var authorized = true;
  var failUpdate = false;

  Future<dynamic> native(String method, Map<String, dynamic> arguments) async {
    final done = Completer<ByteData?>();
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, arguments)),
      done.complete,
    );
    return channel.codec.decodeEnvelope((await done.future)!);
  }

  setUp(() async {
    authorized = true;
    failUpdate = false;
    calls = [];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'bind') return {'pip': true, 'background': true};
      if (call.method == 'update' && failUpdate) {
        throw PlatformException(code: 'unavailable');
      }
      return null;
    });
    audio = _Audio();
    port = NativePlaybackPort(audio);
    owner = PlaybackCoordinator(port);
    port.coordinator = owner;
    video = FakeVideo();
    session = owner.create(
      controller: video,
      authorize: () async => authorized,
      backgroundBudget: () async => null,
      onRelock: () {},
    );
    session.nativePlayerId = 17;
    await session.initialize();
  });
  tearDown(() async {
    await session.close();
    session.dispose();
    channel.setMethodCallHandler(null);
    messenger.setMockMethodCallHandler(channel, null);
  });

  test('OS操作は同じsessionの認証を通し、古いtokenや無効seekを拒否する', () async {
    expect(
      await native('command', {'session': 'old', 'action': 'play'}),
      isFalse,
    );
    expect(video.plays, 0);
    authorized = false;
    expect(
      await native('command', {'session': session.id, 'action': 'play'}),
      isFalse,
    );
    expect(video.plays, 0);
    authorized = true;
    expect(
      await native('command', {'session': session.id, 'action': 'play'}),
      isTrue,
    );
    expect(video.plays, 1);
    await native('command', {'session': session.id, 'action': 'forward'});
    expect(video.value.position, const Duration(seconds: 30));
    expect(
      await native('command', {
        'session': session.id,
        'action': 'seek',
        'position': double.nan,
      }),
      isFalse,
    );
    await native('command', {
      'session': session.id,
      'action': 'seek',
      'position': 999999,
    });
    expect(video.value.position, const Duration(seconds: 60));
    await native('command', {'session': session.id, 'action': 'pause'});
    expect(video.value.isPlaying, isFalse);
    expect(audio.activations.last, isFalse);
  });

  test('小窓の中で終わった後にロックされても、clear の後に exitPip が同じ session で送られる', () async {
    await session.play();
    await session.lifecycle(AppLifecycleState.inactive);
    session.pipChanged(true);
    video.value = video.value.copyWith(isPlaying: false, isCompleted: true);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    List<String> methods() => calls.map((c) => c.method).toList();
    expect(methods(), contains('clear'));
    expect(methods(), isNot(contains('exitPip')), reason: '終わっただけでは小窓を閉じない');
    session.authorizationChanged(connectionChanged: false, locked: true);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    final exit = calls.lastWhere((c) => c.method == 'exitPip');
    expect(exit.arguments, {'session': session.id});
    expect(
      methods().lastIndexOf('exitPip'),
      greaterThan(methods().indexOf('clear')),
    );
  });

  test('小窓の中のボタン（再生／一時停止）も同じ命令経路を通り、認証が切れたら再生だけ拒否される', () async {
    await session.play();
    session.pipChanged(true);
    expect(session.pip, isTrue, reason: '小窓の中の状態にしてから押す');
    // 小窓のボタンが押されると native は command(pause) を Dart へ送る
    expect(
      await native('command', {'session': session.id, 'action': 'pause'}),
      isTrue,
    );
    expect(video.value.isPlaying, isFalse);
    authorized = false;
    expect(
      await native('command', {'session': session.id, 'action': 'play'}),
      isFalse,
      reason: '猶予超過・ロック後は小窓のボタンでも再生を始めない',
    );
    expect(video.value.isPlaying, isFalse);
    // 止める側は認証に関わらず常に効く
    expect(
      await native('command', {'session': session.id, 'action': 'pause'}),
      isTrue,
    );
  });

  test('割込みの後は、通知の再生ボタンでも音の権利を取り直して鳴る', () async {
    await session.play();
    await session.interrupt(begin: true);
    audio.activations.clear();
    expect(
      await native('command', {'session': session.id, 'action': 'play'}),
      isTrue,
    );
    expect(audio.activations, [false, true]);
    expect(video.value.isPlaying, isTrue);
  });

  for (final after in [0, 1, 2]) {
    test('割込みの停止を待つ間（$after ms後）に再生を押しても、権利が無ければ鳴らない', () async {
      await session.play();
      video.pauseDelay = const Duration(milliseconds: 5);
      audio.grant = false;
      final interrupted = session.interrupt(begin: true);
      await Future<void>.delayed(Duration(milliseconds: after));
      final pressed = await native('command', {
        'session': session.id,
        'action': 'play',
      });
      await interrupted;
      expect(pressed, isFalse);
      expect(video.value.isPlaying, isFalse);
      expect(video.plays, 1);
    });
  }

  test('権利を返してから取り直す間に次の割込みが来たら、鳴らさず権利も持たない', () async {
    await session.play();
    await session.interrupt(begin: true);
    audio.activations.clear();
    final pressed = session.play();
    final again = session.interrupt(begin: true);
    await Future.wait([pressed, again]);
    expect(video.value.isPlaying, isFalse);
    expect(video.plays, 1);
    expect(audio.activations, isNot(contains(true)));
  });

  test('割込み後に断られたら何度押しても止まったままで、取れるようになったら鳴る', () async {
    await session.play();
    await session.interrupt(begin: true);
    audio.grant = false;
    for (var press = 0; press < 2; press++) {
      expect(
        await native('command', {'session': session.id, 'action': 'play'}),
        isFalse,
      );
      expect(video.value.isPlaying, isFalse);
    }
    audio.grant = true;
    expect(
      await native('command', {'session': session.id, 'action': 'play'}),
      isTrue,
    );
  });

  test('nativeへ渡す情報は匿名の状態だけで、作品名・URL・資格情報・平文パスを含めない', () async {
    await session.play();
    await session.seek(const Duration(seconds: 29));
    await session.stop();
    expect(calls.first.arguments, {'session': session.id, 'playerId': 17});
    final updates = calls.where((c) => c.method == 'update');
    expect(updates, isNotEmpty);
    for (final call in updates) {
      expect((call.arguments as Map).keys.toSet(), {
        'session',
        'playing',
        'position',
        'duration',
        'buffering',
        'ended',
        'speed',
      });
      expect((call.arguments as Map).values.whereType<String>().toList(), [
        session.id,
      ]);
    }
    expect(calls.last.method, 'clear');
  });

  test('OS情報の更新失敗は背景で音声だけを残さず停止へ収束する', () async {
    await session.play();
    await session.setBackgroundAllowed(true);
    await session.lifecycle(AppLifecycleState.paused);
    failUpdate = true;
    video.value = video.value.copyWith(position: const Duration(seconds: 25));
    for (var i = 0; i < 20 && video.value.isPlaying; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    await session.stop();
    expect(video.value.isPlaying, isFalse);
    expect(session.backgroundAllowed, isTrue);
    expect(session.backgroundSupported, isFalse);
    expect(session.message, contains('停止しました'));
    expect(audio.activations.last, isFalse);
  });

  test('入る設定は幅・高さを整数で native へ渡し、閉じた理由は native の値で分岐する', () async {
    await session.play();
    final arm = calls.lastWhere((c) => c.method == 'armPip');
    expect(arm.arguments, {
      'session': session.id,
      'armed': true,
      'width': 16,
      'height': 9,
    });
    await session.lifecycle(AppLifecycleState.inactive);
    await native('pipChanged', {'session': session.id, 'active': true});
    expect(session.pip, isTrue);
    await native('pipChanged', {
      'session': session.id,
      'active': false,
      'restoring': false,
    });
    for (var i = 0; i < 50 && calls.last.method != 'clear'; i++) {
      await Future<void>.delayed(Duration.zero);
    }
    expect(video.value.isPlaying, isFalse);
    expect(calls.last.method, 'clear');
  });
}
