import 'package:flutter/material.dart';

import '../player/playback_transitions.dart';
import '../player/replay_gain.dart';

class PlaybackTransitionSettings extends StatefulWidget {
  const PlaybackTransitionSettings({super.key, required this.transitions});
  final PlaybackTransitions transitions;

  @override
  State<PlaybackTransitionSettings> createState() =>
      _PlaybackTransitionSettingsState();
}

class _PlaybackTransitionSettingsState
    extends State<PlaybackTransitionSettings> {
  bool _saving = false;
  String? _error;
  double? _previewSeconds;

  Future<void> _save(double seconds) async {
    if (_saving) return;
    final duration = Duration(seconds: seconds.round());
    setState(() {
      _saving = true;
      _previewSeconds = seconds;
      _error = null;
    });
    try {
      if (duration != widget.transitions.crossfadeDuration) {
        await widget.transitions.setCrossfadeDuration(duration);
      }
    } on Object {
      if (mounted) {
        setState(() => _error = 'Не удалось сохранить настройку перехода.');
      }
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _previewSeconds = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final playback = widget.transitions;
    final replayGain =
        playback is ReplayGainControls ? playback as ReplayGainControls : null;
    return StreamBuilder<Duration>(
      stream: widget.transitions.crossfadeDurationStream,
      initialData: widget.transitions.crossfadeDuration,
      builder: (context, snapshot) {
        final committed = snapshot.data ?? widget.transitions.crossfadeDuration;
        final seconds = _previewSeconds ?? committed.inMilliseconds / 1000;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Следующий трек подготавливается заранее.'),
            const SizedBox(height: 8),
            Text(seconds == 0
                ? 'Плавный переход выключен'
                : 'Плавный переход: ${seconds.toStringAsFixed(0)} с'),
            Slider(
              key: const ValueKey('crossfade-duration-slider'),
              value: seconds.clamp(0, 10),
              min: 0,
              max: 10,
              divisions: 10,
              label: seconds == 0 ? 'Выкл.' : '${seconds.toStringAsFixed(0)} с',
              onChanged: _saving
                  ? null
                  : (value) => setState(() {
                        _previewSeconds = value;
                        _error = null;
                      }),
              onChangeEnd: _saving ? null : _save,
            ),
            const Text('0 с — без наложения. Предзагрузка остаётся включённой. '
                'Плавный переход применяется при автоматической смене трека.'),
            if (_error != null)
              Text(_error!,
                  style: TextStyle(color: Theme.of(context).colorScheme.error)),
            if (replayGain != null) _ReplayGainSettings(controls: replayGain),
          ],
        );
      },
    );
  }
}

class _ReplayGainSettings extends StatefulWidget {
  const _ReplayGainSettings({required this.controls});
  final ReplayGainControls controls;

  @override
  State<_ReplayGainSettings> createState() => _ReplayGainSettingsState();
}

class _ReplayGainSettingsState extends State<_ReplayGainSettings> {
  bool _saving = false;
  double? _draftDb;
  bool _failed = false;

  Future<void> _save(ReplayGainSettings settings) async {
    if (_saving) return;
    setState(() {
      _saving = true;
      _failed = false;
    });
    try {
      await widget.controls.setReplayGain(settings);
    } on Object {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) {
        setState(() {
          _saving = false;
          _draftDb = null;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<ReplayGainSettings>(
        stream: widget.controls.replayGainStream,
        initialData: widget.controls.replayGain,
        builder: (context, snapshot) {
          final value = snapshot.data ?? widget.controls.replayGain;
          final db = _draftDb ?? value.preampDb;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 16),
              InputDecorator(
                decoration: const InputDecoration(
                  labelText: 'Нормализация громкости ReplayGain',
                  floatingLabelBehavior: FloatingLabelBehavior.always,
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<ReplayGainMode>(
                    key: const ValueKey('replaygain-mode'),
                    isExpanded: true,
                    value: value.mode,
                    items: [
                      for (final mode in ReplayGainMode.values)
                        DropdownMenuItem(value: mode, child: Text(mode.label)),
                    ],
                    onChanged: _saving
                        ? null
                        : (mode) {
                            if (mode != null) _save((mode: mode, preampDb: db));
                          },
                  ),
                ),
              ),
              if (value.mode != ReplayGainMode.off) ...[
                const SizedBox(height: 8),
                Text('Предусиление: ${db.toStringAsFixed(0)} дБ'),
                Slider(
                  value: db,
                  min: -12,
                  max: 12,
                  divisions: 24,
                  label: '${db.toStringAsFixed(0)} дБ',
                  onChanged: _saving
                      ? null
                      : (next) => setState(() => _draftDb = next),
                  onChangeEnd: _saving
                      ? null
                      : (next) => _save((mode: value.mode, preampDb: next)),
                ),
                const Text('Учитываются теги громкости и пикового уровня. '
                    'Треки без ReplayGain сохраняют исходный уровень.'),
              ],
              if (_failed) const Text('Не удалось сохранить ReplayGain.'),
            ],
          );
        },
      );
}
