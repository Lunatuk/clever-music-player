import 'package:clever_music_player/src/domain/models/genre_filter.dart';
import 'package:clever_music_player/src/domain/models/track.dart';
import 'package:clever_music_player/src/library/genre_preferences.dart';
import 'package:clever_music_player/src/ui/genre_filter_button.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_audio_folders.dart';

void main() {
  Finder row(String genre) => find.byKey(ValueKey('genre-row-$genre'));
  final tracks = [
    _track(1, 'Rock'),
    _track(2, 'Rock; Jazz'),
    _track(3, 'Jazz'),
    _track(4, 'Electronic'),
    _track(5, null),
  ];

  Future<void> showPicker(
      WidgetTester tester, GenrePreferences preferences, GenreScope scope,
      {double textScale = 1}) async {
    await tester.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Center(
          child: GenreFilterButton(
            preferences: preferences,
            scope: scope,
            loadTracks: () async => tracks,
            compact: true,
          ),
        ),
      ),
    ));
    await tester.tap(find.byTooltip('Жанры'));
    await tester.pumpAndSettle();
  }

  Future<void> tapVisible(WidgetTester tester, Finder finder) async {
    if (finder.evaluate().isEmpty) {
      final scrollable = find
          .descendant(
            of: find.byKey(const ValueKey('genre-scroll')),
            matching: find.byType(Scrollable),
          )
          .first;
      await tester.scrollUntilVisible(finder, 100, scrollable: scrollable);
    }
    await tester.ensureVisible(finder);
    await tester.pumpAndSettle();
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  testWidgets('rows select genres directly for all three Wave actions',
      (tester) async {
    final settings = TestFolderSettings();
    final preferences = GenrePreferences(settings);
    addTearDown(preferences.close);
    await preferences.update(
        GenreScope.library, const GenreFilter(included: {'jazz'}));
    await showPicker(tester, preferences, GenreScope.wave);
    await tapVisible(
        tester, find.descendant(of: row('rock'), matching: find.text('rock')));
    expect(find.text('Подходит треков: 2'), findsOneWidget);
    expect(tester.widget<CheckboxListTile>(row('rock')).value, isTrue);
    await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Исключить'));
    await tapVisible(tester, row('jazz'));
    expect(find.text('Подходит треков: 1'), findsOneWidget);
    await tapVisible(tester, find.widgetWithText(ChoiceChip, 'Играть чаще'));
    await tapVisible(tester, row('electronic'));
    await tapVisible(
        tester, find.widgetWithText(FilterChip, 'Только отмеченные (3)'));
    expect(find.text('Включён · треков: 2'), findsOneWidget);
    expect(find.text('Исключён · треков: 2'), findsOneWidget);
    expect(find.text('Играть чаще · треков: 1'), findsOneWidget);
    expect(preferences[GenreScope.wave].configured, isFalse);
    await tapVisible(tester, find.text('Применить'));
    final saved = preferences[GenreScope.wave];
    expect(saved.included, {'rock'});
    expect(saved.excluded, {'jazz'});
    expect(saved.preferred, {'electronic'});
    expect(preferences[GenreScope.library].included, {'jazz'});
    final reopened = GenrePreferences(settings);
    addTearDown(reopened.close);
    await reopened.restore();
    expect(reopened[GenreScope.wave].encode(), saved.encode());
  });

  testWidgets('reset is reversible until applied and retains empty selections',
      (tester) async {
    final preferences = GenrePreferences(null);
    addTearDown(preferences.close);
    const saved = GenreFilter(
      included: {'rock', 'old-genre'},
      excluded: {'electronic'},
      matchAll: true,
      untagged: true,
      subgenres: true,
    );
    await preferences.update(GenreScope.library, saved);
    await showPicker(tester, preferences, GenreScope.library);
    expect(find.widgetWithText(ChoiceChip, 'Играть чаще'), findsNothing);
    await tapVisible(tester, row('old-genre'));
    await tapVisible(tester, find.text('Параметры'));
    expect(
        tester
            .widget<SwitchListTile>(find.widgetWithText(
                SwitchListTile, 'Требовать все включённые жанры'))
            .value,
        isTrue);
    await tapVisible(tester, find.text('Сбросить'));
    expect(find.text('Подходит треков: 5'), findsOneWidget);
    await tapVisible(tester, find.byTooltip('Закрыть выбор жанров'));
    expect(preferences[GenreScope.library].encode(), saved.encode());

    await showPicker(tester, preferences, GenreScope.library);
    await tapVisible(tester, find.text('Сбросить'));
    await tapVisible(tester, find.text('Применить'));
    expect(
        preferences[GenreScope.library].encode(), const GenreFilter().encode());
  });

  for (final (size, keyboard) in [
    (const Size(320, 568), 300.0),
    (const Size(700, 390), 265.0),
  ]) {
    testWidgets('genre search and apply fit at $size with large text',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetViewInsets);
      final preferences = GenrePreferences(null);
      addTearDown(preferences.close);
      await showPicker(tester, preferences, GenreScope.wave, textScale: 2);
      await tester.enterText(find.byType(TextField), 'рок');
      tester.view.viewInsets = FakeViewPadding(bottom: keyboard);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      tester.view.resetViewInsets();
      await tester.pumpAndSettle();
      expect(row('jazz'), findsNothing);
      await tapVisible(tester, row('rock'));
      await tapVisible(tester, find.text('Применить'));
      expect(preferences[GenreScope.wave].included, {'rock'});
      expect(tester.takeException(), isNull);
    });
  }
}

Track _track(int id, String? genre) => Track(
      id: id,
      filePath: '/tracks/$id.flac',
      title: 'Track $id',
      genre: genre,
      addedAt: DateTime.utc(2026),
      updatedAt: DateTime.utc(2026),
    );
