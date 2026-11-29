import 'package:flutter/material.dart';

import '../domain/models/genre_filter.dart';
import '../domain/models/track.dart';
import '../library/genre_preferences.dart';

class GenreFilterButton extends StatelessWidget {
  const GenreFilterButton({
    super.key,
    required this.preferences,
    required this.scope,
    required this.loadTracks,
    this.compact = false,
  });

  final GenrePreferences preferences;
  final GenreScope scope;
  final Future<List<Track>> Function() loadTracks;
  final bool compact;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: preferences,
        builder: (context, _) {
          final configured = preferences[scope].configured;
          final icon =
              Icon(configured ? Icons.filter_alt : Icons.filter_alt_outlined);
          return compact
              ? IconButton(
                  icon: icon,
                  tooltip: 'Жанры',
                  onPressed: () => _open(context),
                )
              : OutlinedButton.icon(
                  icon: icon,
                  label: Text(configured ? 'Жанры · фильтр включён' : 'Жанры'),
                  onPressed: () => _open(context),
                );
        },
      );

  Future<void> _open(BuildContext context) async {
    final tracks = Future<List<Track>>.sync(loadTracks);
    final current = preferences[scope];
    final chosen = await showDialog<GenreFilter>(
      context: context,
      builder: (context) => FutureBuilder<List<Track>>(
        future: tracks,
        builder: (context, snapshot) {
          if (snapshot.hasData) {
            return _GenreDialog(
              filter: current,
              tracks: snapshot.data!,
              wave: scope == GenreScope.wave,
            );
          }
          return AlertDialog(
            title: const Text('Жанры'),
            content: snapshot.hasError
                ? const Text('Не удалось загрузить список жанров.')
                : const LinearProgressIndicator(),
            actions: [
              TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('Закрыть')),
            ],
          );
        },
      ),
    );
    if (chosen == null || !context.mounted) return;
    try {
      await preferences.update(scope, chosen);
    } on Object {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Не удалось сохранить жанры.')));
      }
    }
  }
}

enum _GenreChoice {
  neutral('Любой'),
  include('Включить'),
  exclude('Исключить'),
  prefer('Предпочесть');

  const _GenreChoice(this.label);
  final String label;
}

class _GenreDialog extends StatefulWidget {
  const _GenreDialog(
      {required this.filter, required this.tracks, required this.wave});
  final GenreFilter filter;
  final List<Track> tracks;
  final bool wave;

  @override
  State<_GenreDialog> createState() => _GenreDialogState();
}

class _GenreDialogState extends State<_GenreDialog> {
  late bool _all = widget.filter.matchAll;
  late bool _untagged = widget.filter.untagged;
  late bool _subgenres = widget.filter.subgenres;
  String _query = '';
  late final _choices = <String, _GenreChoice>{
    for (final key in widget.filter.preferred) key: _GenreChoice.prefer,
    for (final key in widget.filter.included) key: _GenreChoice.include,
    for (final key in widget.filter.excluded) key: _GenreChoice.exclude,
  };
  late final _rawKeys = widget.tracks
      .map((track) => genreKeys(track.genre))
      .toList(growable: false);
  late final _extendedKeys = widget.tracks
      .map((track) => genreKeys(track.genre, subgenres: true))
      .toList(growable: false);
  late final _rawCount = _counts(_rawKeys);
  late final _extendedCount = _counts(_extendedKeys);

  static Map<String, int> _counts(List<Set<String>> tracks) {
    final counts = <String, int>{};
    for (final keys in tracks) {
      for (final key in keys) {
        counts.update(key, (value) => value + 1, ifAbsent: () => 1);
      }
    }
    return counts;
  }

  GenreFilter _selection() {
    Set<String> selected(_GenreChoice choice) =>
        Set.unmodifiable(_choices.entries
            .where((entry) => entry.value == choice)
            .map((entry) => entry.key));
    return GenreFilter(
      included: selected(_GenreChoice.include),
      excluded: selected(_GenreChoice.exclude),
      preferred: widget.wave ? selected(_GenreChoice.prefer) : const {},
      matchAll: _all,
      untagged: _untagged,
      subgenres: _subgenres,
    );
  }

  @override
  Widget build(BuildContext context) {
    final current = _selection();
    final counts = _subgenres ? _extendedCount : _rawCount;
    final query = normalizeGenre(_query);
    final keys = {...counts.keys, ..._choices.keys}
        .where((key) => key.contains(query))
        .toList()
      ..sort();
    final matches = (_subgenres ? _extendedKeys : _rawKeys)
        .where(current.matchesKeys)
        .length;
    return AlertDialog(
      title: const Text('Жанры'),
      content: SizedBox(
        width: 520,
        height: 450,
        child: CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('Треков по жанрам: $matches'),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Все выбранные жанры'),
                    value: _all,
                    onChanged: (value) => setState(() => _all = value),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Без жанра'),
                    value: _untagged,
                    onChanged: (value) => setState(() => _untagged = value),
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Учитывать поджанры'),
                    value: _subgenres,
                    onChanged: (value) => setState(() => _subgenres = value),
                  ),
                  TextField(
                    decoration: const InputDecoration(labelText: 'Найти жанр'),
                    onChanged: (value) => setState(() => _query = value),
                  ),
                ],
              ),
            ),
            SliverList.builder(
              itemCount: keys.length,
              itemBuilder: (context, index) {
                final key = keys[index];
                return ListTile(
                  contentPadding: EdgeInsets.zero,
                  title:
                      Text(key, maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: Text('Треков: ${counts[key] ?? 0}'),
                  trailing: PopupMenuButton<_GenreChoice>(
                    tooltip: 'Настроить жанр $key',
                    onSelected: (value) => setState(() {
                      if (value == _GenreChoice.neutral) {
                        _choices.remove(key);
                      } else if (_choices.length < 200 ||
                          _choices.containsKey(key)) {
                        _choices[key] = value;
                      }
                    }),
                    itemBuilder: (_) => [
                      for (final value in _GenreChoice.values)
                        if (widget.wave || value != _GenreChoice.prefer)
                          CheckedPopupMenuItem(
                            value: value,
                            checked: value ==
                                (_choices[key] ?? _GenreChoice.neutral),
                            child: Text(value.label),
                          ),
                    ],
                    child: Text((_choices[key] ?? _GenreChoice.neutral).label),
                  ),
                );
              },
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context, const GenreFilter()),
            child: const Text('Сбросить')),
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Отмена')),
        FilledButton(
            onPressed: () => Navigator.pop(context, current),
            child: const Text('Применить')),
      ],
    );
  }
}
