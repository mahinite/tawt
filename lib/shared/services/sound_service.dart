import 'package:audioplayers/audioplayers.dart';

abstract interface class SoundService {
  Future<void> playCompletionChime();
  void dispose();
}

class NoopSoundService implements SoundService {
  const NoopSoundService();

  @override
  Future<void> playCompletionChime() async {}

  @override
  void dispose() {}
}

class AudioPlayersSoundService implements SoundService {
  AudioPlayersSoundService() : _player = AudioPlayer();

  final AudioPlayer _player;

  @override
  Future<void> playCompletionChime() async {
    try {
      await _player.stop();
      await _player.play(AssetSource('sounds/chime.wav'));
    } catch (_) {
      // Fail quietly on platforms/environments without audio output
    }
  }

  @override
  void dispose() {
    _player.dispose();
  }
}
