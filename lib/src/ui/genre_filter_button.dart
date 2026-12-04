import 'package:flutter/material.dart';

import '../appearance/appearance_theme.dart';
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
    final duration = AppearanceTokens.of(context).duration(context);
    final chosen = await showDialog<GenreFilter>(
      context: context,
      animationStyle:
          AnimationStyle(duration: duration, reverseDuration: duration),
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
  include('Включить', 'Включён'),
  exclude('Исключить', 'Исключён'),
  prefer('Играть чаще', 'Играть чаще');

  const _GenreChoice(this.label, this.status);
  final String label;
  final String status;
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
  static const _maxSelections = 200;
  final _search = TextEditingController();
  _GenreChoice _mode = _GenreChoice.include;
  bool _onlySelected = false;
  bool _optionsExpanded = false;
  late bool _all = widget.filter.matchAll;
  late bool _untagged = widget.filter.untagged;
  late bool _subgenres = widget.filter.subgenres;
  late final _choices = <String, _GenreChoice>{
    if (widget.wave)
      for (final key in widget.filter.preferred) key: _GenreChoice.prefer,
    for (final key in widget.filter.included) key: _GenreChoice.include,
    for (final key in widget.filter.excluded) key: _GenreChoice.exclude,
  };
  late final _tagCounts = _countTags();
  late final _raw = _GenreCatalogue(_tagCounts, subgenres: false);
  late final _expanded = _GenreCatalogue(_tagCounts, subgenres: true);

  Map<String?, int> _countTags() {
    final counts = <String?, int>{};
    for (final track in widget.tracks) {
      counts.update(track.genre, (value) => value + 1, ifAbsent: () => 1);
    }
    return counts;
  }

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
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

  void _reset() => setState(() {
        _choices.clear();
        _mode = _GenreChoice.include;
        _onlySelected = false;
        _optionsExpanded = false;
        _all = false;
        _untagged = false;
        _subgenres = false;
        _search.clear();
      });

  @override
  Widget build(BuildContext context) {
    final current = _selection();
    final catalogue = _subgenres ? _expanded : _raw;
    final counts = catalogue.counts;
    final query = normalizeGenre(_search.text);
    final keys = (_onlySelected
            ? _choices.keys
            : {...counts.keys, ..._choices.keys})
        .where((key) => key.contains(query))
        .toList()
      ..sort();
    final matches = catalogue.matchingTracks(current);
    final theme = Theme.of(context);
    final size = MediaQuery.sizeOf(context);
    final fullScreen = size.width < 600 || size.height < 480;
    final content = LayoutBuilder(builder: (context, constraints) {
      final compact = constraints.maxHeight < 280;
      final pinChrome = constraints.maxHeight >= 160;
      final header = _header(context);
      final footer =
          _footer(context, current, matches: compact ? null : matches);
      return Column(
        children: [
          if (pinChrome) header,
          Expanded(
            key: const ValueKey('genre-list-area'),
            child: CustomScrollView(
              key: const ValueKey('genre-scroll'),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              slivers: [
                if (!pinChrome) SliverToBoxAdapter(child: header),
                SliverPadding(
                  key: const ValueKey('genre-controls'),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  sliver: SliverToBoxAdapter(child: _controls()),
                ),
                if (keys.isEmpty)
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 24),
                    sliver: SliverToBoxAdapter(
                      child: Text(
                        query.isNotEmpty
                            ? 'Жанры по запросу не найдены.'
                            : _onlySelected
                                ? 'Жанры пока не отмечены.'
                                : 'У треков пока нет жанров.',
                        style: theme.textTheme.bodyMedium,
                      ),
                    ),
                  ),
                SliverList.builder(
                  itemCount: keys.length,
                  itemBuilder: (context, index) =>
                      _genreRow(keys[index], counts[keys[index]] ?? 0),
                ),
                if (!pinChrome) SliverToBoxAdapter(child: footer),
              ],
            ),
          ),
          if (pinChrome) footer,
        ],
      );
    });
    return fullScreen
        ? Dialog.fullscreen(child: content)
        : Dialog(
            insetPadding:
                const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            clipBehavior: Clip.antiAlias,
            child: SizedBox(width: 560, height: 660, child: content),
          );
  }

  Widget _header(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 8, 8, 4),
        child: Row(
          children: [
            Expanded(
              child: Semantics(
                header: true,
                child: Text('Жанры',
                    style: Theme.of(context).textTheme.headlineSmall),
              ),
            ),
            IconButton(
              tooltip: 'Закрыть выбор жанров',
              onPressed: () => Navigator.pop(context),
              icon: const Icon(Icons.close),
            ),
          ],
        ),
      );

  Widget _footer(BuildContext context, GenreFilter current, {int? matches}) =>
      Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Divider(height: 1),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 6, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (matches != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 4),
                    child: Semantics(
                      liveRegion: true,
                      child: Text('Подходит треков: $matches',
                          style: Theme.of(context).textTheme.bodyMedium),
                    ),
                  ),
                OverflowBar(
                  spacing: 8,
                  overflowSpacing: 4,
                  alignment: MainAxisAlignment.end,
                  overflowAlignment: OverflowBarAlignment.end,
                  children: [
                    TextButton(
                      onPressed: current.configured || _all || _subgenres
                          ? _reset
                          : null,
                      child: const Text('Сбросить'),
                    ),
                    FilledButton(
                      onPressed: () => Navigator.pop(context, current),
                      child: const Text('Применить'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      );

  Widget _controls() => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          TextField(
            controller: _search,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              labelText: 'Найти жанр',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _search.text.isEmpty
                  ? null
                  : IconButton(
                      tooltip: 'Очистить поиск жанров',
                      onPressed: () => setState(_search.clear),
                      icon: const Icon(Icons.clear),
                    ),
            ),
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              for (final mode in _GenreChoice.values)
                if (widget.wave || mode != _GenreChoice.prefer)
                  ChoiceChip(
                    label: Text(mode.label),
                    selected: _mode == mode,
                    onSelected: (_) => setState(() => _mode = mode),
                  ),
            ],
          ),
          if (_mode == _GenreChoice.prefer)
            const Padding(
              padding: EdgeInsets.only(top: 2, bottom: 4),
              child: Text('Повышает шанс жанра при подборе.'),
            )
          else if (_choices.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 2, bottom: 4),
              child: Text('Нажми на строку жанра, чтобы отметить её.'),
            ),
          Wrap(
            spacing: 8,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilterChip(
                label: Text('Только отмеченные (${_choices.length})'),
                selected: _onlySelected,
                onSelected: (selected) =>
                    setState(() => _onlySelected = selected),
              ),
              TextButton.icon(
                onPressed: () =>
                    setState(() => _optionsExpanded = !_optionsExpanded),
                icon: Icon(
                    _optionsExpanded ? Icons.expand_less : Icons.expand_more),
                label: const Text('Параметры'),
              ),
            ],
          ),
          if (_optionsExpanded) ...[
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Требовать все включённые жанры'),
              value: _all,
              onChanged: (value) => setState(() => _all = value),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Без жанра'),
              subtitle: Text(_choices.containsValue(_GenreChoice.include)
                  ? 'Добавить к включённым жанрам.'
                  : 'Оставить только треки без жанра.'),
              value: _untagged,
              onChanged: (value) => setState(() => _untagged = value),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Учитывать поджанры'),
              value: _subgenres,
              onChanged: (value) => setState(() => _subgenres = value),
            ),
          ],
          if (_choices.length >= _maxSelections)
            const Text('Можно отметить до 200 жанров.'),
        ],
      );

  Widget _genreRow(String name, int count) {
    final choice = _choices[name];
    final display =
        choice == null ? 'Треков: $count' : '${choice.status} · треков: $count';
    return CheckboxListTile(
      key: ValueKey('genre-row-$name'),
      controlAffinity: ListTileControlAffinity.leading,
      value: choice == _mode,
      selected: choice == _mode,
      title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
      subtitle: Text(display),
      onChanged: choice != null || _choices.length < _maxSelections
          ? (checked) => setState(() {
                if (checked == true) {
                  _choices[name] = _mode;
                } else {
                  _choices.remove(name);
                }
              })
          : null,
    );
  }
}

final class _GenreCatalogue {
  _GenreCatalogue(Map<String?, int> tags, {required bool subgenres}) {
    for (final entry in tags.entries) {
      final keys = genreKeys(entry.key, subgenres: subgenres);
      _groups.add((keys: keys, tracks: entry.value));
      for (final key in keys) {
        counts.update(key, (value) => value + entry.value,
            ifAbsent: () => entry.value);
      }
    }
  }

  final counts = <String, int>{};
  final _groups = <({Set<String> keys, int tracks})>[];

  int matchingTracks(GenreFilter filter) => _groups.fold(
      0,
      (total, group) =>
          filter.matchesKeys(group.keys) ? total + group.tracks : total);
}
