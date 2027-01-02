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

/// 最初の [failures] 回は読めない控え。
class _FlakyStore implements BackgroundOffStore {
  _FlakyStore(this.failures);
  int failures;
  Set<String> saved = {'old'};
  @override
  Future<Set<String>> read() async {
    if (failures-- > 0) throw StateError('locked');
    return {...saved};
  }

  @override
  Future<void> write(Set<String> keys) async => saved = keys;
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

  test('起動で控えを読めなくても、次の切り替えで前に切った分を消さない', () async {
    final store = _FlakyStore(1);
    final owner = PlaybackCoordinator(FakePlaybackPort(), offStore: store);
    await owner.restoreBackgroundPreferences();
    owner.setBackgroundPreference('new', false);
    await owner.preferencesSaved;
    expect(store.saved, {'old', 'new'});
  });

  test('読み直しにも失敗したら、前の控えを上書きしない', () async {
    final store = _FlakyStore(2);
    final owner = PlaybackCoordinator(FakePlaybackPort(), offStore: store);
    await owner.restoreBackgroundPreferences();
    owner.setBackgroundPreference('new', false);
    await owner.preferencesSaved;
    expect(store.saved, {'old'});
    owner.setBackgroundPreference('next', false);
    await owner.preferencesSaved;
    expect(store.saved, {'old', 'new', 'next'});
  });

  for (final failures in [1, 2]) {
    test(
      failures == 1
          ? '起動で控えを読めなくても、動画を開く前に読み直して切った設定を効かせる'
          : '読み直しにも失敗した時は、既定のまま動画を開く',
      () async {
        final store = _FlakyStore(0)..saved = {};
        await _set(
          PlaybackCoordinator(FakePlaybackPort(), offStore: store),
          'one.mp4',
          false,
        );
        store.failures = failures;
        final owner = PlaybackCoordinator(FakePlaybackPort(), offStore: store);
        await owner.restoreBackgroundPreferences();
        final binding = _open(owner, 'one.mp4');
        await binding.session.initialize();
        expect(binding.session.controller.value.isInitialized, isTrue);
        expect(binding.session.backgroundAllowed, failures == 2);
        expect(binding.session.backgroundTurnedOff, failures == 1);
        await binding.close();
      },
    );
  }

  test('壊れた控えは、次の切り替えで書き直せる', () async {
    FlutterSecureStorage.setMockInitialValues({
      'r2g.playback.backgroundOff': '{not json',
    });
    await _set(await _launch(), 'one.mp4', false);

    final next = await _launch();
    expect(_open(next, 'one.mp4').session.backgroundAllowed, isFalse);
  });

  test('控えが壊れていても、起動は続いて既定に戻る', () async {
    FlutterSecureStorage.setMockInitialValues({
      'r2g.playback.backgroundOff': '{not json',
    });
    final owner = await _launch();
    expect(_open(owner, 'one.mp4').session.backgroundAllowed, isTrue);
  });
}
