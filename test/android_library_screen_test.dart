import 'dart:async';

import 'package:clever_music_player/src/android/android_import_controller.dart';
import 'package:clever_music_player/src/android/android_now_playing_screen.dart';
import 'package:clever_music_player/src/android/android_track_editor.dart';
import 'package:clever_music_player/src/android/android_wave_screen.dart';
import 'package:clever_music_player/src/android/android_preview_app.dart';
import 'package:clever_music_player/src/android/audio_documents.dart';
import 'package:clever_music_player/src/data/drift/app_database.dart';
import 'package:clever_music_player/src/data/repositories/drift_repositories.dart';
import 'package:clever_music_player/src/domain/models/models.dart';
import 'package:clever_music_player/src/domain/repositories/track_repository.dart';
import 'package:clever_music_player/src/library/artwork_cache_service.dart';
import 'package:clever_music_player/src/library/custom_artwork_service.dart';
import 'package:clever_music_player/src/library/library_track_variants.dart';
import 'package:clever_music_player/src/player/just_audio_player_service.dart';
import 'package:clever_music_player/src/player/transition_player_service.dart';
import 'package:clever_music_player/src/queue/playback_queue_service.dart';
import 'package:clever_music_player/src/queue/queue_state.dart';
import 'package:clever_music_player/src/recommendation/recommendation_service.dart';
import 'package:clever_music_player/src/ui/design_preview/design_preview_screen.dart';
import 'package:clever_music_player/src/ui/track_artwork.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/test_audio_engine.dart';
import 'support/library_variant_repository_fake.dart';

void main() {
  testWidgets(
      'Android editor updates playing metadata and restores original cover',
      (tester) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final tracks = f.repositories.tracks;
    final imported = f.track.copyWith(
        title: 'Исходное название', artworkPath: 'embedded-cover.png');
    final id = await tracks.upsertTrack(imported);
    final picker = _TestCoverPicker();
    final editor = AndroidTrackEditor(tracks: tracks, artwork: picker);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    await tester.pumpWidget(f.app(
        stream: tracks.watchAllTracks(),
        queue: queue,
        showManagement: true,
        trackEditor: editor));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Исходное название'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Открыть полный плеер'));
    await tester.pumpAndSettle();

    Future<void> openEditorOption(String label) async {
      await tester.tap(find.byTooltip('Действия с текущим треком'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Редактировать трек'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await openEditorOption('Редактировать метаданные');
    await tester.enterText(
        find.byKey(const Key('metadataTitleField')), 'Моё название');
    await tester.enterText(
        find.byKey(const Key('metadataArtistField')), 'Мой исполнитель');
    await tester.tap(find.text('Сохранить'));
    await tester.pumpAndSettle();
    expect(find.text('Моё название'), findsOneWidget);
    expect(find.text('Мой исполнитель'), findsOneWidget);

    picker.image = const CachedArtwork(
        path: 'selected-cover.png', hash: 'custom', mimeType: 'image/png');
    await openEditorOption('Выбрать обложку');
    Track shownTrack() =>
        tester.widget<TrackArtwork>(find.byType(TrackArtwork)).track!;
    expect(shownTrack().customArtworkPath, 'selected-cover.png');
    picker.image = null;
    await openEditorOption('Выбрать обложку');
    expect(shownTrack().customArtworkPath, 'selected-cover.png');

    await tester.runAsync(() =>
        (tracks as TrackImportRepository).upsertScannedTracks([imported]));
    await tester.pumpAndSettle();
    expect(shownTrack().title, 'Моё название');
    expect(shownTrack().customArtworkPath, 'selected-cover.png');
    expect(shownTrack().filePath, imported.filePath);
    await openEditorOption('Вернуть исходную обложку');
    expect(shownTrack().customArtworkPath, isNull);
    expect(shownTrack().artworkPath, 'embedded-cover.png');
    expect(f.player.currentTrack?.id, id);
    expect(f.player.isPlaying, isTrue);
    expect(f.engine.playCalls, 1);
    await tester.tap(find.byTooltip('Свернуть плеер'));
    await tester.pumpAndSettle();
    final miniPlayer = find.byTooltip('Открыть полный плеер');
    expect(find.descendant(of: miniPlayer, matching: find.text('Моё название')),
        findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('Wave starts on request, changes mode and navigates its history',
      (tester) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final tracks = await f.seedTracks(['Альфа', 'Бета', 'Гамма']);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    await tester
        .pumpWidget(f.app(library: tracks, queue: queue, showManagement: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Альфа'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Волна'));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidWaveScreen), findsOneWidget);
    expect(f.player.currentTrack?.id, tracks.first.id);
    expect(f.engine.playCalls, 1);
    expect(queue.state.activeSource, PlaybackSource.library);

    await tester.tap(find.byKey(const ValueKey('android-wave-settings')));
    await tester.pumpAndSettle();
    final discoveries = find.widgetWithText(ChoiceChip, 'Открытия');
    await tester.tap(discoveries);
    await tester.pumpAndSettle();
    expect(tester.widget<ChoiceChip>(discoveries).selected, isTrue);
    expect(queue.state.selectedWaveMode, WaveMode.discovery);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Запустить волну'));
    await tester.pumpAndSettle();
    final first = f.player.currentTrack!;
    expect(queue.state.activeSource, PlaybackSource.wave);
    expect(f.player.isPlaying, isTrue);
    final waveTrack = find.descendant(
        of: find.byType(AndroidWaveScreen),
        matching: find.text(first.displayTitle));
    expect(waveTrack, findsOneWidget);
    await tester.tap(find.byTooltip('Действия с текущим треком'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Почему этот трек?'));
    await tester.pumpAndSettle();
    final explanation = find.widgetWithText(AlertDialog, 'Почему этот трек?');
    expect(explanation, findsOneWidget);
    expect(
        find.descendant(
            of: explanation, matching: find.text(first.displayTitle)),
        findsOneWidget);
    expect(find.text('Этой записи пока нет в истории прослушивания.'),
        findsOneWidget);
    await tester.tap(find.text('Закрыть'));
    await tester.pumpAndSettle();
    Finder transport(String label) => find.descendant(
        of: find.byKey(const ValueKey('android-wave-controls')),
        matching: find.byTooltip(label));
    await tester.tap(transport('Следующий трек'));
    await tester.pumpAndSettle();
    final second = f.player.currentTrack!;
    expect(second.id, isNot(first.id));
    await tester.tap(transport('Предыдущий трек'));
    await tester.pumpAndSettle();
    expect(f.player.currentTrack?.id, first.id);
    await tester.tap(find.byTooltip('Действия с текущим треком'));
    await tester.pumpAndSettle();
    expect(find.text('Почему этот трек?'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(transport('Пауза'));
    await tester.pumpAndSettle();
    expect(f.player.isPlaying, isFalse);
    await tester.tap(transport('Продолжить волну'));
    await tester.pumpAndSettle();
    expect(f.player.currentTrack?.id, first.id);
    expect(f.player.isPlaying, isTrue);

    await tester.tap(waveTrack);
    await tester.pumpAndSettle();
    expect(find.byType(AndroidNowPlayingScreen), findsOneWidget);
    await tester.tap(find.byTooltip('Свернуть плеер'));
    await tester.pumpAndSettle();
    expect(queue.state.selectedWaveMode, WaveMode.discovery);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Открыть полный плеер'), findsOneWidget);
    expect(f.player.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('Wave explains an empty library with narrow large text',
      (tester) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    await tester.pumpWidget(f.app(
        library: const [], queue: queue, showManagement: true, textScale: 2));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Волна'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Запустить волну'));
    await tester.pumpAndSettle();
    expect(find.text('В библиотеке нет треков, доступных для воспроизведения.'),
        findsOneWidget);
    expect(f.player.isPlaying, isFalse);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('Android tabs keep the same player, query and scroll position',
      (tester) async {
    tester.view.physicalSize = const Size(320, 720);
    tester.view.devicePixelRatio = 1;
    tester.view.padding = const FakeViewPadding(bottom: 24);
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewInsets);
    final f = _Fixture();
    addTearDown(f.close);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    final tracks = await f.seedTracks([
      for (var i = 0; i < 40; i++) 'Запись ${i.toString().padLeft(2, '0')}',
      'Другая песня',
    ]);
    await queue.playTrackManually(tracks.first);
    await tester.pumpWidget(f.app(
        library: tracks,
        queue: queue,
        showManagement: true,
        textScale: 2,
        showComparison: true));
    await tester.pumpAndSettle();
    final search = find.byKey(const ValueKey('android-library-search'));
    await tester.enterText(search, 'Запись');
    final editor = tester.state<EditableTextState>(find.byType(EditableText));
    tester.view.viewInsets = const FakeViewPadding(bottom: 245);
    await tester.pumpAndSettle();
    expect(tester.state<EditableTextState>(find.byType(EditableText)),
        same(editor));
    expect(find.byType(NavigationBar), findsNothing);
    tester.view.resetViewInsets();
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    final library = find.byType(ListView);
    final scroll =
        find.descendant(of: library, matching: find.byType(Scrollable));
    final current = find.widgetWithText(ListTile, tracks.first.displayTitle);
    expect(tester.widget<ListTile>(current).selected, isTrue);
    await tester.drag(library, const Offset(0, -420));
    await tester.pumpAndSettle();
    final offset = tester.state<ScrollableState>(scroll).position.pixels;
    expect(offset, greaterThan(300));

    Finder destination(String label) => find.byWidgetPredicate(
        (widget) => widget is NavigationDestination && widget.label == label);
    await tester.tap(destination('Волна'));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidWaveScreen), findsOneWidget);
    final mini = find.byKey(const ValueKey('android-mini-player'));
    expect(mini, findsNothing);
    await tester.tap(destination('Плейлисты'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Создать плейлист'), findsOneWidget);
    expect(mini, findsOneWidget);
    expect(f.player.currentTrack?.id, tracks.first.id);
    expect(f.player.isPlaying, isTrue);
    expect(f.engine.playCalls, 1);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(search).controller?.text, 'Запись');
    expect(tester.state<ScrollableState>(scroll).position.pixels, offset);
    expect(tester.getBottomLeft(find.byType(NavigationBar)).dy,
        lessThanOrEqualTo(696));
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'a library drag defers background row updates until scrolling ends',
      (tester) async {
    final f = _Fixture();
    addTearDown(f.close);
    final tracks = [
      for (var i = 0; i < 3400; i++)
        f.track
            .copyWith(id: i + 1, filePath: '/music/$i.m4a', title: 'Track $i'),
    ];
    final source = StreamController<List<Track>>.broadcast();
    addTearDown(source.close);
    final scrolling = <bool>[];
    await tester.pumpWidget(
        f.app(stream: source.stream, onLibraryScroll: scrolling.add));
    source.add(tracks);
    await tester.pumpAndSettle();
    final list = find.byType(ListView);
    int? rows() =>
        tester.widget<ListView>(list).childrenDelegate.estimatedChildCount;
    expect(rows(), 3400);
    final drag = await tester.startGesture(tester.getCenter(list));
    await drag.moveBy(const Offset(0, -120));
    await tester.pump(const Duration(milliseconds: 50));
    expect(scrolling, [true]);
    // Emulate several import or grouping snapshots arriving mid-gesture.
    for (var length = 3399; length >= 3396; length--) {
      source.add(tracks.sublist(0, length));
      await tester.pump(const Duration(milliseconds: 50));
      expect(rows(), 3400);
    }
    await drag.up();
    await tester.pumpAndSettle();
    expect(scrolling, [true, false]);
    expect(rows(), 3396);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'Wave is the start tab and the player follows swipes in both directions',
      (tester) async {
    tester.view.physicalSize = const Size(390, 790);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    final tracks = await f.seedTracks(['Первый трек', 'Второй трек']);
    await tester.pumpWidget(f.app(
        library: tracks,
        queue: queue,
        showManagement: true,
        startOnWave: true,
        reducedMotion: false));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidWaveScreen), findsOneWidget);
    expect(f.player.isPlaying, isFalse);
    final mini = find.byKey(const ValueKey('android-mini-player'));
    expect(mini, findsNothing);
    await tester.tap(find.text('Медиатека'));
    await tester.pumpAndSettle();
    await tester.tap(find.text(tracks.first.displayTitle));
    await tester.pumpAndSettle();
    expect(f.player.isPlaying, isTrue);
    final progress = find.byKey(const ValueKey('android-mini-player-progress'));
    await tester.drag(progress, const Offset(45, 0));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidNowPlayingScreen), findsNothing);
    expect(f.engine.seekPositions, isNotEmpty);
    final full = find.byKey(const ValueKey('android-expanded-player'));
    final opening = await tester
        .startGesture(tester.getTopLeft(mini) + const Offset(90, 20));
    await opening.moveBy(const Offset(0, -42));
    await tester.pump();
    final midSwipe = tester.getTopLeft(full).dy;
    expect(midSwipe, greaterThan(0));
    await opening.moveBy(const Offset(0, -105));
    await tester.pump();
    expect(tester.getTopLeft(full).dy, closeTo(midSwipe - 105, .1));
    await opening.up();
    await tester.pumpAndSettle();
    expect(find.byType(AndroidNowPlayingScreen), findsOneWidget);
    expect(f.engine.playCalls, 1);
    final cover =
        find.descendant(of: full, matching: find.byType(TrackArtwork));
    final cancelled = await tester.startGesture(tester.getCenter(cover));
    await cancelled.moveBy(const Offset(0, 35));
    await tester.pump();
    expect(tester.getTopLeft(full).dy, closeTo(35, .1));
    await cancelled.cancel();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(full).dy, 0);
    final closing = await tester.startGesture(tester.getCenter(cover));
    await closing.moveBy(const Offset(0, 105));
    await tester.pump();
    expect(tester.getTopLeft(full).dy, closeTo(105, .1));
    await closing.up();
    await tester.pumpAndSettle();
    expect(full, findsNothing);
    expect(f.player.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'artist link on Wave opens the library with an exact artist filter',
      (tester) async {
    tester.view.physicalSize = const Size(390, 790);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    final tracks = await f.seedTracks(
      ['Первая запись', 'Другая запись', 'Северный свет'],
      artists: ['Северный свет', 'СЕВЕРНЫЙ СВЕТ', 'Южный свет'],
    );
    await queue.playTrackManually(tracks.first);
    await tester.pumpWidget(f.app(
        library: tracks,
        queue: queue,
        showManagement: true,
        startOnWave: true));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Треки исполнителя Северный свет'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, 'Северный свет'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Первая запись'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Другая запись'), findsOneWidget);
    expect(find.widgetWithText(ListTile, 'Южный свет'), findsNothing);
    expect(f.player.currentTrack?.id, tracks.first.id);
    await tester.tap(find.byTooltip('Сбросить фильтр исполнителя'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Южный свет'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('only the artist text opens the artist filter in a library row',
      (tester) async {
    tester.view.physicalSize = const Size(390, 790);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final tracks = await f.seedTracks(['Test song'], artists: ['Yushee']);
    await tester.pumpWidget(f.app(library: tracks));
    await tester.pumpAndSettle();
    final rowFinder = find.widgetWithText(ListTile, 'Test song');
    final author = find.descendant(
        of: rowFinder, matching: find.byTooltip('Треки исполнителя Yushee'));
    final authorRect = tester.getRect(author);
    final row = tester.getRect(rowFinder);
    final outsideAuthor = Offset(authorRect.right + 24, authorRect.center.dy);
    expect(row.contains(outsideAuthor), isTrue);
    await tester.tapAt(outsideAuthor);
    await tester.pumpAndSettle();
    expect(f.player.currentTrack?.id, tracks.first.id);
    expect(find.byType(InputChip), findsNothing);
    await tester.tap(author);
    await tester.pumpAndSettle();
    expect(find.widgetWithText(InputChip, 'Yushee'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('full player shares the queue and commits a seek only on release',
      (tester) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final tracks = await f.seedTracks(['Альфа', 'Бета']);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    await tester
        .pumpWidget(f.app(library: tracks, queue: queue, showManagement: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Альфа'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Открыть полный плеер'));
    await tester.pumpAndSettle();
    expect(find.byType(AndroidNowPlayingScreen), findsOneWidget);
    expect(find.text('Альфа'), findsOneWidget);
    expect(find.text('3:00'), findsOneWidget);
    expect(f.engine.playCalls, 1);
    expect(find.byType(Slider), findsOneWidget);
    expect(tester.getBottomLeft(find.byTooltip('Остановить')).dy,
        greaterThan(750));

    final progress = find.descendant(
        of: find.byKey(const ValueKey('android-now-playing-progress')),
        matching: find.byType(Slider));
    Slider seekBar() => tester.widget<Slider>(progress);
    seekBar().onChangeStart!(0);
    seekBar().onChanged!(42000);
    f.engine.emitPosition(const Duration(seconds: 10));
    await tester.pump();
    expect(find.text('0:42'), findsOneWidget);
    expect(f.engine.seekPositions, isEmpty);
    seekBar().onChangeEnd!(42000);
    await tester.pumpAndSettle();
    expect(f.engine.seekPositions, [const Duration(seconds: 42)]);

    await tester.tap(find.byTooltip('Пауза'));
    await tester.pumpAndSettle();
    expect(f.player.isPlaying, isFalse);
    await tester.tap(find.byTooltip('Воспроизвести'));
    await tester.pumpAndSettle();
    expect(f.player.isPlaying, isTrue);

    final oldSlider = seekBar();
    oldSlider.onChangeStart!(42000);
    oldSlider.onChanged!(90000);
    await tester.pump();
    await tester.tap(find.byTooltip('Следующий трек'));
    await tester.pumpAndSettle();
    expect(find.text('Бета'), findsOneWidget);
    oldSlider.onChangeEnd!(90000);
    await tester.pumpAndSettle();
    expect(f.engine.seekPositions, [const Duration(seconds: 42)]);

    await tester.tap(find.byTooltip('Без повтора'));
    await tester.pumpAndSettle();
    expect(queue.state.repeatMode, PlaybackRepeatMode.playlist);
    expect(find.byTooltip('Повторять медиатеку'), findsOneWidget);
    await tester.tap(find.byTooltip('Действия с текущим треком'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('В избранное'));
    await tester.pumpAndSettle();
    expect(queue.state.isCurrentTrackLiked, isTrue);
    await tester.tap(find.byTooltip('Открыть очередь'));
    await tester.pumpAndSettle();
    expect(find.text('Текущий трек'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Свернуть плеер'));
    await tester.pumpAndSettle();
    expect(f.player.currentTrack?.id, tracks[1].id);
    expect(f.player.isPlaying, isTrue);
    expect(find.byKey(const ValueKey('android-mini-player-progress')),
        findsOneWidget);
    expect(find.byTooltip('Остановить'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('full player settings store a transition while music plays',
      (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final player = TransitionPlayerService(
        first: f.player,
        second: JustAudioPlayerService(
            audioEngine: TestAudioEngine(),
            isWindows: false,
            playbackEvents: f.repositories.playbackEvents),
        settings: f.repositories.settings);
    addTearDown(player.dispose);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    final track = (await f
            .seedTracks(['Трек с длинным названием для проверки компоновки']))
        .single;
    await player.playTrack(track);
    await tester.pumpWidget(MaterialApp(
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: const TextScaler.linear(2)),
            child: child!),
        home: AndroidNowPlayingScreen(player: player, queue: queue)));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Переходы между треками'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('Переходы между треками'));
    await tester.pumpAndSettle();
    final settingsBar = find.byKey(const ValueKey('crossfade-duration-slider'));
    await tester.ensureVisible(settingsBar);
    await tester.pump();
    final slider = tester.widget<Slider>(settingsBar);
    slider.onChanged!(7);
    expect(player.crossfadeDuration, const Duration(seconds: 3));
    slider.onChangeEnd!(7);
    await tester.pumpAndSettle();
    expect(player.crossfadeDuration, const Duration(seconds: 7));
    expect(
        await f.repositories.settings
            .readString('player.crossfadeMilliseconds'),
        '7000');
    expect(player.isPlaying, isTrue);
    expect(player.currentTrack?.id, track.id);
    expect(tester.takeException(), isNull);
    Navigator.pop(tester.element(settingsBar));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets(
      'phone shares row and player ratings and keeps the filtered queue',
      (tester) async {
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final repositories =
        DriftRepositories(f.database, shareDocumentFeedback: true);
    final first = f.track.copyWith(title: 'Rated');
    final second = f.track
        .copyWith(title: 'Other', filePath: 'content://music.test/other');
    final rated =
        first.copyWith(id: await repositories.tracks.upsertTrack(first));
    final other =
        second.copyWith(id: await repositories.tracks.upsertTrack(second));
    final queue = PlaybackQueueService(
      playerService: f.player,
      tracks: repositories.tracks,
      trackUserState: repositories.trackUserState,
      playbackEvents: repositories.playbackEvents,
      recommendationService: RecommendationService(
          tracks: repositories.tracks,
          trackUserState: repositories.trackUserState,
          playbackEvents: repositories.playbackEvents),
    );
    addTearDown(queue.dispose);
    await tester.pumpWidget(f.app(library: [rated, other], queue: queue));
    await tester.pumpAndSettle();

    final ratedRow = find.widgetWithText(ListTile, 'Rated');
    await tester.tap(find.descendant(
        of: ratedRow, matching: find.byTooltip('Действия с треком')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('В избранное'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ChoiceChip, 'Избранное'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(ListTile, 'Other'), findsNothing);

    await tester.tap(ratedRow);
    await tester.pumpAndSettle();
    expect(f.lastContext?.map((t) => t.id), [rated.id]);
    expect(queue.state.isCurrentTrackLiked, isTrue);
    await tester.tap(find.byTooltip('Действия с текущим треком'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Не нравится').last);
    await tester.pumpAndSettle();
    expect(find.text('В избранном пока пусто'), findsOneWidget);
    expect(f.player.currentTrack?.id, rated.id);
    expect(f.player.isPlaying, isTrue);
    final dislikedFilter = find.widgetWithText(ChoiceChip, 'Не нравится');
    await tester.ensureVisible(dislikedFilter);
    await tester.pumpAndSettle();
    await tester.tap(dislikedFilter);
    await tester.pumpAndSettle();
    expect(ratedRow, findsOneWidget);
    expect(queue.state.isCurrentTrackDisliked, isTrue);
    await tester.tap(find.descendant(
        of: ratedRow, matching: find.byTooltip('Действия с треком')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Убрать дизлайк'));
    await tester.pumpAndSettle();
    expect(find.text('Треков с дизлайком пока нет'), findsOneWidget);
    expect(queue.state.isCurrentTrackDisliked, isFalse);
    expect(f.player.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('phone creates, edits, plays and deletes a local playlist',
      (tester) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final tracks = await f.seedTracks(['Первый трек', 'Второй трек']);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    await tester
        .pumpWidget(f.app(library: tracks, queue: queue, showManagement: true));
    await tester.pumpAndSettle();

    await _pickTrackAction(
        tester, 'Первый трек', 'Действия с треком', 'Добавить в плейлист');
    await tester.tap(find.text('Новый плейлист'));
    await tester.pumpAndSettle();
    await _enterPlaylistName(tester, '  В дорогу  ');
    await _pickTrackAction(
        tester, 'Второй трек', 'Действия с треком', 'Добавить в плейлист');
    await tester.tap(find.text('В дорогу'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Плейлисты'));
    await tester.pumpAndSettle();
    expect(find.text('2 трека'), findsOneWidget);
    await tester.tap(find.text('В дорогу'));
    await tester.pumpAndSettle();
    await _pickTrackAction(
        tester, 'Второй трек', 'Действия с треком плейлиста', 'Поднять выше');
    expect(tester.getTopLeft(find.text('Второй трек')).dy,
        lessThan(tester.getTopLeft(find.text('Первый трек')).dy));
    await tester.tap(find.byTooltip('Воспроизвести плейлист'));
    await tester.pumpAndSettle();
    expect(queue.state.activeSource, PlaybackSource.playlist);
    expect(queue.state.currentTrack?.id, tracks[1].id);
    expect(queue.state.playbackContext.tracks.map((t) => t.id),
        [tracks[1].id, tracks[0].id]);

    await _pickTrackAction(tester, 'Второй трек', 'Действия с треком плейлиста',
        'Убрать из плейлиста');
    expect(find.text('Второй трек'), findsNothing);
    expect(f.player.currentTrack?.id, tracks[1].id);
    expect(f.player.isPlaying, isTrue);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await _pickTrackAction(
        tester, 'В дорогу', 'Действия с плейлистом', 'Переименовать');
    await _enterPlaylistName(tester, 'В поездку');
    expect(find.text('В поездку'), findsOneWidget);
    expect(find.text('1 трек'), findsOneWidget);
    await _pickTrackAction(
        tester, 'В поездку', 'Действия с плейлистом', 'Удалить плейлист');
    await tester.tap(find.text('Удалить'));
    await tester.pumpAndSettle();
    expect(find.text('В поездку'), findsNothing);
    expect(await f.repositories.tracks.findById(tracks[1].id!), isNotNull);
    expect(f.player.isPlaying, isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('phone reorders and plays the manual queue during playback',
      (tester) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final tracks = await f.seedTracks(['Альфа', 'Бета', 'Гамма']);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    await tester
        .pumpWidget(f.app(library: tracks, queue: queue, showManagement: true));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Альфа'));
    await tester.pumpAndSettle();
    await _pickTrackAction(
        tester, 'Бета', 'Действия с треком', 'В конец очереди');
    await _pickTrackAction(
        tester, 'Гамма', 'Действия с треком', 'Включить следующим');
    expect(
        queue.state.manualQueue.map((t) => t.id), [tracks[2].id, tracks[1].id]);

    await tester.tap(find.byTooltip('Открыть очередь'));
    await tester.pumpAndSettle();
    await _pickTrackAction(
        tester, 'Бета', 'Действия с треком очереди', 'Поднять выше');
    expect(
        queue.state.manualQueue.map((t) => t.id), [tracks[1].id, tracks[2].id]);
    await _pickTrackAction(
        tester, 'Бета', 'Действия с треком очереди', 'Воспроизвести сейчас');
    expect(queue.state.currentTrack?.id, tracks[1].id);
    expect(queue.state.manualQueue.single.id, tracks[2].id);
    await tester.tap(find.byTooltip('Очистить очередь'));
    await tester.pumpAndSettle();
    expect(queue.state.manualQueue, isEmpty);
    expect(f.player.isPlaying, isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('phone can play another version once and choose its default',
      (tester) async {
    tester.view.physicalSize = const Size(360, 720);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final identity = ExternalTrackIdentity(
        provider: 'yandex_music', externalId: '15', variantKey: '77');
    final variants = FakeLibraryVariantRepository({
      1: {identity},
      2: {identity}
    });
    addTearDown(variants.close);
    final rich = f.track.copyWith(
        id: 1,
        title: 'Rich',
        metadataSource: MetadataSource.embeddedTags,
        album: 'Release');
    final sparse = f.track.copyWith(
        id: 2,
        title: 'Sparse',
        metadataSource: MetadataSource.embeddedTags,
        filePath: 'content://test/d/sparse');
    await tester.pumpWidget(f.app(library: [rich, sparse], variants: variants));
    await tester.pumpAndSettle();
    expect(find.text('Rich'), findsOneWidget);
    expect(find.text('Sparse'), findsNothing);
    final button = find.byTooltip('Варианты трека (2)');
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(find.byTooltip(RegExp('Сведения в карточке:')), findsNWidgets(2));
    Finder sparseAction(String tooltip) => find.descendant(
          of: find.ancestor(
              of: find.text('Sparse'), matching: find.byType(ListTile)),
          matching: find.byTooltip(tooltip),
        );
    await tester.tap(sparseAction('Воспроизвести эту версию'));
    await tester.pumpAndSettle();
    expect(f.lastContext!.map((t) => t.id), [2]);
    expect(f.player.currentTrack?.id, 2);
    expect(find.text('Rich'), findsOneWidget);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(sparseAction('Предпочитать этот файл'));
    await tester.pumpAndSettle();
    expect(find.text('Rich'), findsNothing);
    await tester.tap(button);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Выбирать автоматически'));
    await tester.pumpAndSettle();
    expect(find.text('Rich'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('phone hides coverage on library rows and in the sort menu',
      (tester) async {
    final f = _Fixture();
    addTearDown(f.close);
    final sparse =
        f.track.copyWith(id: 1, title: 'Sparse', metadataConfidence: 1);
    final rich = f.track.copyWith(
        id: 2,
        title: 'Rich',
        artist: 'Performer',
        album: 'Release',
        albumArtist: 'Album performer',
        genre: 'Rock',
        year: 2019,
        metadataConfidence: 0.95,
        filePath: 'content://test/document/rich');
    await tester.pumpWidget(f.app(library: [rich, sparse]));
    await tester.pumpAndSettle();
    expect(find.text('6/7'), findsNothing);
    expect(find.byTooltip(RegExp('Сведения в карточке:')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('android-library-sort')));
    await tester.pumpAndSettle();
    expect(find.text('Полнота сведений (сначала неполные)'), findsNothing);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sparse'));
    await tester.pumpAndSettle();
    expect(f.lastContext!.map((t) => t.id), [2, 1]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
  for (final query in [
    'SECOND',
    'второй артист',
    'ВТОРОЙ АЛЬБОМ',
    'unique-b'
  ]) {
    testWidgets('phone search finds $query and starts only its visible context',
        (tester) async {
      final f = _Fixture();
      addTearDown(f.close);
      final tracks = [
        f.track.copyWith(
            id: 1,
            title: 'First',
            artist: 'Первый артист',
            album: 'Первый альбом'),
        f.track.copyWith(
            id: 2,
            title: 'Second',
            artist: 'Второй артист',
            album: 'Второй альбом',
            filePath: 'content://test/document/unique-b')
      ];
      await tester.pumpWidget(f.app(library: tracks));
      await tester.pumpAndSettle();
      await tester.enterText(
          find.byKey(const ValueKey('android-library-search')), query);
      await tester.pumpAndSettle();
      expect(find.text('First'), findsNothing);
      expect(find.text('Second'), findsOneWidget);
      await tester.tap(find.text('Second'));
      await tester.pumpAndSettle();
      expect(f.lastContext!.map((t) => t.id), [2]);
      expect(f.player.currentTrack?.id, 2);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets('empty search result and clear leave actual playback running',
      (tester) async {
    final f = _Fixture();
    addTearDown(f.close);
    await f.player.playTrack(f.track);
    await tester.pumpWidget(f.app());
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('android-library-search')),
        'Нет такого трека');
    await tester.pumpAndSettle();
    expect(find.text('Ничего не найдено'), findsOneWidget);
    expect(f.player.isPlaying, isTrue);
    await tester.tap(find.text('Сбросить поиск'));
    await tester.pumpAndSettle();
    expect(
        find.descendant(
            of: find.byType(ListTile), matching: find.text('Тестовый трек')),
        findsOneWidget);
    expect(f.engine.playCalls, 1);
    await tester.pumpWidget(const SizedBox());
  });
  for (final choice in {
    'Название': [2, 1, 3],
    'Исполнитель': [2, 3, 1],
    'Альбом': [3, 2, 1],
    'Недавно добавленные': [3, 2, 1]
  }.entries) {
    testWidgets('phone ${choice.key} order is also used for playback context',
        (tester) async {
      final f = _Fixture();
      addTearDown(f.close);
      final tracks = [
        f.track.copyWith(
            id: 1,
            title: 'Beta',
            artist: 'Z',
            album: 'Z',
            filePath: 'content://test/document/b',
            addedAt: DateTime(2026, 1, 1)),
        f.track.copyWith(
            id: 2,
            title: 'Alpha',
            artist: 'A',
            album: 'B',
            filePath: 'content://test/document/a',
            addedAt: DateTime(2026, 1, 2)),
        f.track.copyWith(
            id: 3,
            title: 'Gamma',
            artist: 'M',
            album: 'A',
            filePath: 'content://test/document/g',
            addedAt: DateTime(2026, 1, 3))
      ];
      await tester.pumpWidget(f.app(library: tracks));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('android-library-sort')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(choice.key));
      await tester.pumpAndSettle();
      final title =
          tracks.singleWhere((t) => t.id == choice.value.first).title!;
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      expect(f.lastContext!.map((t) => t.id), choice.value);
      await tester.pumpWidget(const SizedBox());
    });
  }
  testWidgets(
      'search stays applied when library stream adds another matching song',
      (tester) async {
    final f = _Fixture();
    addTearDown(f.close);
    final stream = StreamController<List<Track>>();
    addTearDown(stream.close);
    await tester.pumpWidget(f.app(stream: stream.stream));
    stream.add([f.track.copyWith(id: 1, title: 'Alpha')]);
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('android-library-search')), 'Beta');
    await tester.pumpAndSettle();
    expect(find.text('Ничего не найдено'), findsOneWidget);
    stream.add([
      f.track.copyWith(id: 1, title: 'Alpha'),
      f.track.copyWith(id: 2, title: 'Beta')
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Alpha'), findsNothing);
    await tester.tap(find.descendant(
        of: find.byType(ListTile), matching: find.text('Beta')));
    await tester.pumpAndSettle();
    expect(f.lastContext!.single.id, 2);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets(
      'landscape keyboard and large text preserve search and ongoing audio',
      (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final f = _Fixture();
    addTearDown(f.close);
    final tracks = await f.seedTracks(['Тестовый трек']);
    final queue = f.createQueue();
    addTearDown(queue.dispose);
    await queue.playTrackManually(tracks.single);
    await tester.pumpWidget(f.app(
        textScale: 2,
        keyboard: 220,
        library: tracks,
        queue: queue,
        showManagement: true));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('android-library-search')), 'Тест');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(f.player.isPlaying, isTrue);
    expect(find.byTooltip('Пауза'), findsNothing);
    expect(find.text('Плейлисты'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
  testWidgets(
      'design gallery opens from About while real playback and search survive',
      (tester) async {
    final f = _Fixture();
    addTearDown(f.close);
    await f.player.playTrack(f.track);
    await tester.pumpWidget(f.app());
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const ValueKey('android-library-search')), 'Тест');
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Настройки'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('О версии'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Варианты дизайна'));
    await tester.pumpAndSettle();
    expect(find.byType(DesignPreviewScreen), findsOneWidget);
    await tester.tap(find.byTooltip('Пауза'));
    await tester.pumpAndSettle();
    expect(f.player.isPlaying, isTrue);
    expect(f.engine.playCalls, 1);
    await tester.tap(find.byType(BackButton).first);
    await tester.pumpAndSettle();
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(
        tester
            .widget<TextField>(
                find.byKey(const ValueKey('android-library-search')))
            .controller!
            .text,
        'Тест');
    expect(f.player.isPlaying, isTrue);
    await tester.pumpWidget(const SizedBox());
  });
  testWidgets('phone layout selects once, plays, pauses and seeks',
      (tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await tester.pumpWidget(fixture.app());
    await tester.pump();
    await tester.tap(find.text('Тестовый трек'));
    await tester.pump();
    expect(fixture.selections, 1);
    expect(fixture.engine.playCalls, 1);
    expect(fixture.engine.sources.single, fixture.track.source);
    expect(find.byType(Slider), findsOneWidget);
    await tester.tap(find.byTooltip('Пауза'));
    await tester.pump();
    expect(fixture.player.isPlaying, isFalse);
    await tester.tap(find.byTooltip('Воспроизвести'));
    await tester.pump();
    expect(fixture.player.isPlaying, isTrue);
    await tester.tap(find.byType(Slider));
    await tester.pump();
    expect(fixture.engine.seekPositions, isNotEmpty);
    await tester.tap(find.byTooltip('Следующий трек'));
    await tester.pump();
    expect(fixture.nextCalls, 1);
    expect(find.byTooltip('Остановить'), findsNothing);
    expect(fixture.player.isPlaying, isTrue);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('compact landscape and large text do not overflow',
      (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.player.playTrack(fixture.track);
    await tester.pumpWidget(fixture.app(textScale: 2));
    await tester.pump();
    expect(find.byTooltip('Пауза'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  for (final textScale in [1.0, 2.0]) {
    testWidgets('6000 phone tracks jump lazily at text scale $textScale',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = _Fixture();
      addTearDown(fixture.close);
      final tracks = List.generate(
          6000,
          (index) => fixture.track.copyWith(
              id: index + 1,
              title: 'Phone track ${index.toString().padLeft(4, '0')}'));
      await tester
          .pumpWidget(fixture.app(textScale: textScale, library: tracks));
      await tester.pumpAndSettle();
      final position = tester
          .state<ScrollableState>(find
              .descendant(
                  of: find.byType(ListView), matching: find.byType(Scrollable))
              .first)
          .position;
      final extent = position.maxScrollExtent;
      var newRows = 0;
      final previous = debugOnRebuildDirtyWidget;
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        previous?.call(element, builtOnce);
        if (!builtOnce && element.widget is ListTile) newRows++;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = previous);
      for (final fraction in [0.5, 0.9, 0.1, 1.0, 0.0]) {
        newRows = 0;
        position.jumpTo(extent * fraction);
        await tester.pumpAndSettle();
        expect(newRows, lessThan(60));
        expect(find.byType(ListTile).evaluate().length, lessThan(60));
        expect(position.maxScrollExtent, closeTo(extent, 1));
        expect(position.pixels, closeTo(extent * fraction, 1));
        expect(tester.takeException(), isNull);
        debugPrint('6000 phone tracks, scale $textScale, jump $fraction: '
            '$newRows new rows');
      }
      position.jumpTo(extent * 0.5);
      await tester.pumpAndSettle();
      final row = find.byType(ListTile).hitTestable().first;
      final title = (tester.widget<ListTile>(row).title! as Text).data;
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(fixture.player.currentTrack?.displayTitle, title);
      expect(fixture.lastContext, orderedEquals(tracks));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets(
      'phone collapses nested grant aliases before display and queue context, keeping distinct same-title songs',
      (tester) async {
    final fixture = _Fixture();
    addTearDown(fixture.close);
    final parent = fixture.track.copyWith(
        id: 1,
        filePath:
            'content://music.documents/tree/parent/document/opaque%3Asong',
        title: 'Shared song');
    final child = parent.copyWith(
        id: 2,
        filePath:
            'content://music.documents/tree/child/document/opaque%3Asong');
    final other = parent.copyWith(
        id: 3,
        filePath: 'content://music.documents/tree/child/document/other',
        title: 'Another song');
    await tester.pumpWidget(fixture.app(library: [child, parent, other]));
    await tester.pumpAndSettle();
    expect(find.text('Shared song'), findsOneWidget);
    expect(find.text('Another song'), findsOneWidget);
    await tester.tap(find.text('Shared song'));
    await tester.pumpAndSettle();
    expect(fixture.player.currentTrack?.source, parent.source);
    expect(fixture.lastContext!.map((t) => t.id), [3, 1]);
    expect(fixture.engine.sources.single, parent.source);
    await tester.pumpWidget(fixture.app(library: [child, other]));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(
        of: find.byType(ListTile), matching: find.text('Shared song')));
    await tester.pumpAndSettle();
    expect(fixture.player.currentTrack?.source, child.source);
    expect(fixture.lastContext!.map((t) => t.id), [3, 2]);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'folder button enters busy state and survives picker cancellation',
      (tester) async {
    tester.view.physicalSize = const Size(844, 390);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = _Fixture();
    addTearDown(fixture.close);
    await fixture.player.playTrack(fixture.track);
    await tester.pumpWidget(fixture.app(textScale: 2));
    await tester.pump();
    await _openFolderPicker(tester);
    await tester.pump();
    expect(fixture.documents.folderPicks, 1);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(
        tester
            .widget<PopupMenuButton>(
                find.byKey(const ValueKey('android-library-import')))
            .enabled,
        isFalse);
    expect(tester.takeException(), isNull);
    fixture.documents.picker.complete(null);
    await tester.pump();
    expect(fixture.importer.busy, isFalse);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  for (final size in [const Size(390, 844), const Size(844, 390)]) {
    testWidgets(
        'folder cancel button drains traversal with large text at $size',
        (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final fixture = _Fixture();
      addTearDown(fixture.close);
      await fixture.player.playTrack(fixture.track);
      await tester.pumpWidget(fixture.app(textScale: 2));
      await tester.pump();
      await _openFolderPicker(tester);
      fixture.documents.picker
          .complete(ContentUriAudioSource('content://test/tree/Music'));
      await tester.pump();
      expect(fixture.importer.canCancel, isTrue);
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Остановить импорт'));
      await tester.pump();
      expect(fixture.documents.closes, 1);
      expect(fixture.importer.busy, isFalse);
      expect(find.textContaining('Импорт остановлен.'), findsOneWidget);
      expect(fixture.player.isPlaying, isTrue);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }
}

Future<void> _openFolderPicker(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Добавить музыку'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Добавить папку').last);
  // Finish the menu's exit animation while the system picker is pending.
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 320));
}

Future<void> _pickTrackAction(
    WidgetTester tester, String row, String tooltip, String action) async {
  await tester.tap(find.descendant(
      of: find.widgetWithText(ListTile, row),
      matching: find.byTooltip(tooltip)));
  await tester.pumpAndSettle();
  await tester.tap(find.text(action));
  await tester.pumpAndSettle();
}

Future<void> _enterPlaylistName(WidgetTester tester, String name) async {
  await tester.enterText(find.byType(TextFormField), name);
  await tester.tap(find.text('Сохранить'));
  await tester.pumpAndSettle();
}

final class _Fixture {
  _Fixture() {
    importer = AndroidImportController(
        documents: documents,
        imports: DriftRepositories(database).tracks as TrackImportRepository,
        artworkCache: const NoopArtworkCacheService());
    player = JustAudioPlayerService(
        audioEngine: engine,
        isWindows: false,
        playbackEvents: DriftRepositories(database).playbackEvents);
  }
  final database = AppDatabase(NativeDatabase.memory());
  late final repositories =
      DriftRepositories(database, shareDocumentFeedback: true);
  final engine = TestAudioEngine();
  final documents = _Documents();
  late final AndroidImportController importer;
  late final JustAudioPlayerService player;
  int selections = 0, nextCalls = 0;
  List<Track>? lastContext;
  final track = Track.fromSource(
      source: ContentUriAudioSource('content://music.test/song'),
      title: 'Тестовый трек',
      artist: 'Исполнитель',
      duration: const Duration(minutes: 1),
      addedAt: DateTime(2026),
      updatedAt: DateTime(2026));

  Future<List<Track>> seedTracks(List<String> titles,
      {List<String>? artists}) async {
    final result = <Track>[];
    for (var index = 0; index < titles.length; index++) {
      final item = track.copyWith(
          title: titles[index],
          artist: artists?[index] ?? track.artist,
          filePath: 'content://music.test/track-$index');
      result
          .add(item.copyWith(id: await repositories.tracks.upsertTrack(item)));
    }
    return result;
  }

  PlaybackQueueService createQueue() => PlaybackQueueService(
        playerService: player,
        tracks: repositories.tracks,
        trackUserState: repositories.trackUserState,
        playbackEvents: repositories.playbackEvents,
        recommendationService: RecommendationService(
            tracks: repositories.tracks,
            trackUserState: repositories.trackUserState,
            playbackEvents: repositories.playbackEvents),
      );

  Widget app(
          {double textScale = 1,
          List<Track>? library,
          Stream<List<Track>>? stream,
          LibraryVariantRepository? variants,
          PlaybackQueueService? queue,
          AndroidTrackEditor? trackEditor,
          ValueChanged<bool>? onLibraryScroll,
          bool showManagement = false,
          bool showComparison = false,
          bool startOnWave = false,
          bool reducedMotion = true,
          double? keyboard}) =>
      MaterialApp(
        theme: ThemeData(useMaterial3: true, brightness: Brightness.dark),
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
                disableAnimations: reducedMotion,
                textScaler: TextScaler.linear(textScale),
                viewInsets: keyboard == null
                    ? null
                    : EdgeInsets.only(bottom: keyboard)),
            child: child!),
        home: AndroidLibraryScreen(
            startOnWave: startOnWave,
            importer: importer,
            tracks: stream ?? Stream.value(library ?? [track]),
            libraryVariants: variants,
            queue: queue,
            trackEditor: trackEditor,
            onLibraryScroll: onLibraryScroll,
            compareAudio: showComparison ? (_, __, ___) async {} : null,
            playlists: showManagement ? repositories.playlists : null,
            feedbackRepository: queue == null
                ? null
                : DriftTrackUserStateRepository(database,
                    shareDocumentFeedback: true),
            player: player,
            playTrack: (track, tracks) async {
              selections++;
              lastContext = tracks;
              if (queue == null) {
                await player.playTrack(track);
              } else {
                await queue.playLibraryTrack(
                    track: track, visibleTracks: tracks);
              }
            },
            previous: () async => queue?.previous(),
            next: () async {
              nextCalls++;
              await queue?.next();
            },
            stop: player.stop),
      );
  Future<void> close() async {
    await importer.close();
    importer.dispose();
    await player.dispose();
    await database.close();
  }
}

final class _TestCoverPicker implements CustomArtworkService {
  CachedArtwork? image;

  @override
  Future<CachedArtwork?> pickCustomArtwork() async => image;
}

final class _Documents implements AudioDocuments, AudioDocumentFolders {
  int folderPicks = 0;
  int closes = 0;
  final picker = Completer<ContentUriAudioSource?>();
  final page = Completer<AudioFolderPage>();
  @override
  Future<ContentUriAudioSource?> pickAudioFolder() {
    folderPicks++;
    return picker.future;
  }

  @override
  Future<int> openAudioFolder(ContentUriAudioSource tree) async => 1;
  @override
  Future<AudioFolderPage> readAudioFolderPage(int session) async => page.future;
  @override
  Future<void> closeAudioFolder(int session) async {
    closes++;
    if (!page.isCompleted) {
      page.complete(const AudioFolderPage([], visited: 0, done: true));
    }
  }

  @override
  Future<AudioDocumentSelection?> pickAudio() async => null;
  @override
  Future<AudioDocumentMetadata> readAudio(ContentUriAudioSource source) async =>
      const AudioDocumentMetadata();
}
