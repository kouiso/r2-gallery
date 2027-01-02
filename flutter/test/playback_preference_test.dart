import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:r2_gallery/src/playback/mobile_playback.dart';
import 'package:r2_gallery/src/playback/playback_session.dart';

import 'support/fake_playback.dart';
import 'support/fake_video.dart';

/// アプリを開き直した時と同じく、端末の控えだけを引き継いだ新しい coordinator。
Future<PlaybackCoordinator> _launch() async {
  final owner = PlaybackCoordinator(
    FakePlaybackPort(),
    offStore: const KvBackgroundOffStore(),
  );
  await owner.restoreBackgroundPreferences();
  return owner;
}

PlaybackBinding _open(PlaybackCoordinator owner, String key) =>
    PlaybackBinding.attach(
      controller: FakeVideo(),
      app: null,
      library: 'a',
      mediaKey: key,
      coordinator: owner,
    )!;

Future<void> _set(PlaybackCoordinator owner, String key, bool allowed) async {
  final binding = _open(owner, key);
  await binding.session.initialize();
  await binding.session.setBackgroundAllowed(allowed);
  await owner.preferencesSaved;
  await binding.close();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('切った背景再生は、アプリを開き直しても切れたまま', () async {
    await _set(await _launch(), 'one.mp4', false);

    final next = await _launch();
    expect(_open(next, 'one.mp4').session.backgroundAllowed, isFalse);
    expect(_open(next, 'other.mp4').session.backgroundAllowed, isTrue);
  });

  test('入れ直した背景再生は、アプリを開き直しても入ったまま', () async {
    await _set(await _launch(), 'one.mp4', false);
    await _set(await _launch(), 'one.mp4', true);

    final next = await _launch();
    expect(_open(next, 'one.mp4').session.backgroundAllowed, isTrue);
  });

  test('控えが壊れていても、起動は続いて既定に戻る', () async {
    FlutterSecureStorage.setMockInitialValues({
      'r2g.playback.backgroundOff': '{not json',
    });
    final owner = await _launch();
    expect(_open(owner, 'one.mp4').session.backgroundAllowed, isTrue);
  });
}
