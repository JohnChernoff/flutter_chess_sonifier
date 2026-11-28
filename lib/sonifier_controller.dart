import 'package:chess/chess.dart' as dc;
import 'package:flutter/foundation.dart';
import 'package:wp_chessboard/wp_chessboard.dart';
import 'package:xpgn_reader/xpgn_reader.dart';
import 'package:zug_music/playback_clock.dart';
import 'package:zug_music/sequencer.dart';
import 'chess_sonifier.dart';
import 'game_feel.dart';
import 'midi_export.dart';

typedef PlyCallback = void Function(int ply, XMove? lastMove);

/// Owns everything that used to live in _SonifierAppState: loading a game,
/// keeping the board in step with whatever is keeping time, and telling the
/// outside world what is going on. UI-free, so a game screen can drive it.
///
/// The clock is normally the sonifier's own MIDI sequencer. Pass `clock:` to
/// [load] (e.g. an AudioFileClock) to let an audio file drive the board
/// instead; the game is then not sonified.
class SonifierController extends ChangeNotifier {
  SonifierController(
      this.sonifier, {
        this.onLoaded,
        this.onPly,
        this.onFinished,
      });

  final ChessSonifier sonifier;
  final WPChessboardController board = WPChessboardController();

  /// A game has been loaded and the board reset (before playback starts).
  VoidCallback? onLoaded;

  /// The displayed position changed. [ply] is 0 for the start position;
  /// [lastMove] is null then. Fires on scrubbing as well as normal playback.
  PlyCallback? onPly;

  /// The clock reached the end. Fires once per play-through; scrub back and
  /// let it run again and it fires again.
  VoidCallback? onFinished;

  dc.Chess _chess = dc.Chess();
  List<XMove> _moves = [];
  GameFeel? _feel;
  int? _seed;
  int _shown = 0;
  bool _finished = false;
  bool _disposed = false;
  bool _muted = false;
  PlaybackClock? _external;
  PlaybackClock? _attached;

  /// Whatever is keeping time right now.
  PlaybackClock get clock => _external ?? sonifier.sequencer;
  MidiSequencer get sequencer => sonifier.sequencer;
  bool get usesExternalClock => _external != null;

  bool get hasGame => _moves.isNotEmpty;
  int get plyCount => _moves.length;
  int get currentPly => _shown;
  bool get isFinished => _finished;
  bool get isPlaying => clock.isPlaying;
  double get speed => clock.speed;
  bool get muted => _muted;
  List<XMove> get moves => List.unmodifiable(_moves);

  /// Parse a PGN and load it. Returns false if the PGN is invalid.
  /// [analysis] is ignored if its ply count doesn't match the game.
  Future<bool> loadPgn(
      String pgn, {
        XpgnGame? analysis,
        bool autoPlay = true,
        PlaybackClock? clock,
      }) async {
    final tmp = dc.Chess();
    if (!tmp.load_pgn(pgn)) return false;
    if (analysis != null && analysis.moveCount != tmp.history.length) analysis = null;
    await load(
      analysis?.movelist ?? tmp.history.map((m) => XMove.fromMove(m.move)).toList(),
      feel: analysis == null ? null : GameFeel.fromGame(analysis),
      autoPlay: autoPlay,
      clock: clock,
    );
    return true;
  }

  /// Load [moves] from the standard starting position. With no [clock] the
  /// game is sonified and the MIDI sequencer keeps time; with one, that clock
  /// (already loaded with its audio) keeps time and nothing is sonified.
  Future<void> load(
      List<XMove> moves, {
        GameFeel? feel,
        int? seed,
        bool autoPlay = true,
        PlaybackClock? clock,
      }) async {
    await sonifier.ready;
    if (_disposed) return;

    // Nothing should react to a clock while things are rebuilt.
    _detach();
    final old = _external;
    if (old != null && old != clock) old.stop();
    _external = clock;

    _moves = moves;
    _feel = feel;
    _seed = seed;
    if (clock == null) {
      sonifier
        ..seedWith(seed ?? gameSeed(moves.map((m) => m.fromAlgebraic + m.toAlgebraic)))
        ..feel = feel
        ..sonifyGame(moves); // also stops the sequencer and clears its tracks
    } else {
      sonifier.sequencer.stop();
      clock.speed = sonifier.speed;
    }
    this.clock.muted = _muted;

    _chess = dc.Chess();
    _shown = 0;
    _finished = false;
    board.setFen(_chess.fen);

    _attach();
    onLoaded?.call();
    notifyListeners();

    if (clock == null) {
      if (autoPlay) await sonifier.play();
    } else {
      clock.seek(0);
      if (autoPlay) clock.play();
    }
  }

  /// Reload the current game, e.g. after settings changed. Keeps playing if
  /// it was playing (unless [autoPlay] says otherwise).
  Future<void> reload({bool? autoPlay}) {
    final play = autoPlay ?? clock.isPlaying;
    return load(_moves, feel: _feel, seed: _seed, autoPlay: play, clock: _external);
  }

  /// The current game as a Standard MIDI File, or null if nothing is loaded
  /// or an audio file (not the sonifier) is driving the game.
  Uint8List? exportMidi() => hasGame && _external == null ? sonifier.toMidiBytes() : null;

  /// Change playback speed (1 = one ply per second), keeping the position.
  void setSpeed(double s) {
    sonifier.speed = s;
    _external?.speed = s;
    notifyListeners();
  }

  void setMuted(bool m, {bool notify = true}) {
    _muted = m;
    clock.muted = m;
    if (notify) notifyListeners();
  }

  void restart() {
    _finished = false;
    clock.seek(0);
    clock.play();
  }

  void stop() => clock.stop();

  void _attach() {
    _attached = clock..addListener(_sync);
  }

  void _detach() {
    _attached?.removeListener(_sync);
    _attached = null;
  }

  void _sync() {
    if (_moves.isEmpty || _disposed) return;
    final c = clock;

    final atEnd = c.duration > 0 && c.currentTime >= c.duration;
    final int target;
    if (atEnd) {
      target = _moves.length;                     // parked at the end
    } else if (c.isPlaying || c.currentTime > 0) {
      target = c.currentTime.floor() + 1;         // time 0 = move 1 while playing
    } else {
      target = 0;                                 // paused at 0 = start position
    }
    final ply = target.clamp(0, _moves.length).toInt();

    if (ply != _shown) {
      if (ply < _shown) {
        _chess = dc.Chess();
        _shown = 0;
      }
      while (_shown < ply) {
        _chess.make_move(_moves[_shown]);
        _shown++;
      }
      board.setFen(_chess.fen);
      onPly?.call(_shown, _shown == 0 ? null : _moves[_shown - 1]);
      notifyListeners();
    }

    if (atEnd && !_finished) {
      _finished = true;
      onFinished?.call();
      notifyListeners();
    } else if (!atEnd && _finished) {
      _finished = false;                          // scrubbed back
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _detach();
    clock.stop();
    super.dispose();
  }
}
