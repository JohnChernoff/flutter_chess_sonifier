import 'dart:async';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:just_audio/just_audio.dart';
import 'package:zug_music/playback_clock.dart';

/// Plays a wav/mp3 and lets the file's position drive the board.
///
/// The file is assumed to be a recording that lines up with the game:
///   game time (plies) = (position - [startOffset]) / [secondsPerPly]
/// and [speed] sets the player's playback rate, so the board advances at
/// `speed / secondsPerPly` plies per real second.
///
/// Optional dependency: this is the only file that needs `just_audio`
/// (plus `just_audio_media_kit` or similar on Windows/Linux), so keep it
/// out of the library's barrel file.
class AudioFileClock extends ChangeNotifier implements PlaybackClock {
  AudioFileClock({this.secondsPerPly = 1.0, this.startOffset = 0.0}) {
    _pos = _player
        .createPositionStream(
      minPeriod: const Duration(milliseconds: 40),
      maxPeriod: const Duration(milliseconds: 100),
    )
        .listen((p) {
      _media = p.inMicroseconds / 1e6;
      notifyListeners();
    });
    _state = _player.playerStateStream.listen((s) {
      final done = s.processingState == ProcessingState.completed;
      final playing = s.playing && !done;
      if (done) _media = _mediaDuration;
      if (done || playing != _playing) {
        _playing = playing;
        notifyListeners();
      }
    });
  }

  /// Seconds of audio per ply at speed 1.
  final double secondsPerPly;

  /// Seconds of audio before the first move starts.
  final double startOffset;

  final AudioPlayer _player = AudioPlayer();
  StreamSubscription<Duration>? _pos;
  StreamSubscription<PlayerState>? _state;
  double _media = 0, _mediaDuration = 0, _speed = 1;
  bool _playing = false, _muted = false;

  Future<void> loadAsset(String asset) => _load(() => _player.setAsset(asset));
  Future<void> loadUrl(String url) => _load(() => _player.setUrl(url));
  Future<void> loadFile(String path) => _load(() => _player.setFilePath(path));

  Future<void> _load(Future<Duration?> Function() open) async {
    final d = await open();
    _mediaDuration = (d ?? _player.duration ?? Duration.zero).inMicroseconds / 1e6;
    _media = 0;
    await _player.setSpeed(_speed);
    notifyListeners();
  }

  @override
  double get currentTime =>
      ((_media - startOffset) / secondsPerPly).clamp(0.0, duration).toDouble();

  @override
  double get duration => max(0.0, (_mediaDuration - startOffset) / secondsPerPly);

  @override
  bool get isPlaying => _playing;

  @override
  double get speed => _speed;
  @override
  set speed(double s) {
    _speed = s.clamp(0.25, 4.0).toDouble();
    _player.setSpeed(_speed);
    notifyListeners();
  }

  @override
  bool get muted => _muted;
  @override
  set muted(bool m) {
    _muted = m;
    _player.setVolume(m ? 0 : 1);
  }

  @override
  void play() {
    () async {
      if (_player.processingState == ProcessingState.completed) {
        await _player.seek(Duration.zero);
      }
      unawaited(_player.play()); // completes only when playback ends
    }();
  }

  @override
  void pause() => _player.pause();

  @override
  void stop() {
    _player.pause();
    seek(0);
  }

  @override
  void seek(double time) {
    final t = time.clamp(0.0, duration) * secondsPerPly + startOffset;
    _media = t;
    _player.seek(Duration(microseconds: (t * 1e6).round()));
    notifyListeners();
  }

  @override
  void dispose() {
    _pos?.cancel();
    _state?.cancel();
    _player.dispose();
    super.dispose();
  }
}
