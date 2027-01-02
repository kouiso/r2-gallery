import 'dart:async';
import 'package:audio_session/audio_session.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/playback/mobile_playback.dart';
import 'package:r2_gallery/src/playback/playback_session.dart';
import 'support/fake_video.dart';

// 実物 AndroidAudioManager.kt 345-387 と同じ返し方。osGrant=false は着信中。
class A extends Fake implements AudioSession {
  final log = <String>[];
  bool osGrant = true;
  bool held = false;
  @override
  Future<void> configure(AudioSessionConfiguration c) async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  @override
  Future<bool> setActive(bool active,
      {AVAudioSessionSetActiveOptions? avAudioSessionSetActiveOptions,
      AndroidAudioFocusGainType? androidAudioFocusGainType,
      AndroidAudioAttributes? androidAudioAttributes,
      bool? androidWillPauseWhenDucked,
      AudioSessionConfiguration fallbackConfiguration =
          const AudioSessionConfiguration.music()}) async {
    await Future<void>.delayed(const Duration(milliseconds: 1));
    if (!active) { held = false; log.add('abandon'); return true; }
    if (held) { log.add('request->true(OSに聞かない)'); return true; }
    held = true; log.add('request->$osGrant'); return osGrant;
  }
}
class V extends FakeVideo {
  V(this.ms); final int ms;
  @override
  Future<void> pause() async {
    await super.pause();
    await Future<void>.delayed(Duration(milliseconds: ms));
  }
}
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final pauseMs in [0, 1, 5, 20]) {
    for (final tapMs in [-1, 0, 2, 10, 40]) {
      test('pause $pauseMs ms, tap $tapMs ms', () async {
        const ch = MethodChannel('com.r2gallery.app/playback');
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(ch, (c) async =>
                c.method == 'bind' ? {'pip': true, 'background': true} : true);
        final a = A();
        final port = NativePlaybackPort(a);
        final o = PlaybackCoordinator(port);
        port.coordinator = o;
        final v = V(pauseMs);
        final s = o.create(controller: v, authorize: () async => true,
            backgroundBudget: () async => null, onRelock: () {});
        await s.initialize();
        await s.play();
        a.osGrant = false; // 着信。lossTransient では held は残る
        a.log.clear();
        final i = s.interrupt(begin: true);
        if (tapMs >= 0) await Future<void>.delayed(Duration(milliseconds: tapMs));
        final p = s.play();
        await Future.wait([i, p]);
        await Future<void>.delayed(const Duration(milliseconds: 50));
        // ignore: avoid_print
        print('RESULT pause=$pauseMs tap=$tapMs playing=${v.value.isPlaying} ${a.log}');
      });
    }
  }
}
