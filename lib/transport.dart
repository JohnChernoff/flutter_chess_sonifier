import 'package:flutter/material.dart';
import 'package:zug_music/playback_clock.dart';

class TransportBar extends StatefulWidget {
  final PlaybackClock playClock;
  const TransportBar(this.playClock, {super.key});
  @override
  State<TransportBar> createState() => _TransportBarState();
}

class _TransportBarState extends State<TransportBar> {
  bool _resumeAfterDrag = false;

  static String _fmt(double s) {
    final t = s.floor();
    return '${t ~/ 60}:${(t % 60).toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final clock = widget.playClock;
    return ListenableBuilder(
      listenable: clock,
      builder: (context, _) {
        final dur = clock.duration;
        final ready = dur > 0;
        return Row(children: [
          IconButton(
            icon: Icon(clock.isPlaying ? Icons.pause : Icons.play_arrow),
            onPressed: !ready ? null : () => clock.isPlaying ? clock.pause() : clock.play(),
          ),
          Expanded(
            child: Slider(
              value: clock.currentTime.clamp(0.0, dur).toDouble(),
              min: 0,
              max: ready ? dur : 1,
              onChangeStart: (_) {
                _resumeAfterDrag = clock.isPlaying;
                clock.pause();
              },
              onChanged: ready ? clock.seek : null,
              onChangeEnd: (_) {
                if (_resumeAfterDrag) clock.play();
              },
            ),
          ),
          Text('${_fmt(clock.currentTime)} / ${_fmt(dur)}'),
        ]);
      },
    );
  }
}
