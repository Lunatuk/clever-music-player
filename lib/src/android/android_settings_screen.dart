import 'package:flutter/material.dart';

import '../appearance/appearance_controller.dart';
import '../appearance/appearance_settings_screen.dart';
import '../appearance/appearance_theme.dart';
import '../player/playback_transitions.dart';
import '../ui/app_version_info.dart';
import '../ui/design_preview/design_preview_screen.dart';
import '../ui/playback_transition_settings.dart';
import 'android_folders_screen.dart';
import 'android_import_controller.dart';

final class AndroidSettingsScreen extends StatelessWidget {
  const AndroidSettingsScreen({
    super.key,
    required this.importer,
    required this.refreshLibrary,
    this.appearance,
    this.playback,
    this.queueScreen,
    this.copiesScreen,
    this.sourceSettings,
    this.diagnosticsScreen,
  });

  final AndroidImportController importer;
  final VoidCallback refreshLibrary;
  final AppearanceController? appearance;
  final PlaybackTransitions? playback;
  final WidgetBuilder? queueScreen;
  final WidgetBuilder? copiesScreen;
  final WidgetBuilder? sourceSettings;
  final WidgetBuilder? diagnosticsScreen;

  void _open(BuildContext context, WidgetBuilder page) =>
      Navigator.of(context).push(appearanceRoute<void>(context, page));

  void _about(BuildContext context) => showDialog<void>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: const Text('Clever Music Player'),
          content: const SingleChildScrollView(child: AppVersionInfo()),
          actions: [
            TextButton(
              onPressed: () {
                Navigator.pop(dialogContext);
                _open(context,
                    (_) => DesignPreviewScreen(appearance: appearance));
              },
              child: const Text('Варианты дизайна'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Закрыть'),
            ),
          ],
        ),
      );

  @override
  Widget build(BuildContext context) {
    final bookmarks = importer.bookmarks;
    return Scaffold(
      appBar: AppBar(title: const Text('Настройки')),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.symmetric(vertical: 8),
          children: [
            if (bookmarks != null) ...[
              ListTile(
                leading: const Icon(Icons.folder_open_outlined),
                title: const Text('Папки библиотеки'),
                onTap: () => _open(
                    context,
                    (_) => AndroidFoldersScreen(
                        bookmarks: bookmarks, importer: importer)),
              ),
              ListenableBuilder(
                listenable: Listenable.merge([importer, bookmarks]),
                builder: (context, _) => ListTile(
                  leading: const Icon(Icons.sync_rounded),
                  title: const Text('Обновить библиотеку'),
                  subtitle: const Text('Пересканировать сохранённые папки'),
                  onTap: importer.busy ||
                          !bookmarks.loaded ||
                          bookmarks.folders.isEmpty
                      ? null
                      : () {
                          Navigator.pop(context);
                          refreshLibrary();
                        },
                ),
              ),
            ],
            if (copiesScreen case final builder?)
              ListTile(
                leading: const Icon(Icons.content_copy_rounded),
                title: const Text('Точные копии'),
                onTap: () => _open(context, builder),
              ),
            if (sourceSettings case final builder?)
              ListTile(
                leading: const Icon(Icons.cloud_sync_outlined),
                title: const Text('Яндекс Музыка'),
                subtitle: const Text('Коллекции, скачивание и расписание'),
                onTap: () => _open(context, builder),
              ),
            if (diagnosticsScreen case final builder?)
              ListTile(
                leading: const Icon(Icons.monitor_heart_outlined),
                title: const Text('Диагностика'),
                onTap: () => _open(context, builder),
              ),
            if (appearance case final controller?)
              ListTile(
                leading: const Icon(Icons.palette_outlined),
                title: const Text('Внешний вид'),
                onTap: () => _open(context,
                    (_) => AppearanceSettingsScreen(controller: controller)),
              ),
            if (playback case final transitions?)
              ListTile(
                leading: const Icon(Icons.tune_rounded),
                title: const Text('Звук'),
                subtitle: const Text('Плавный переход и ReplayGain'),
                onTap: () => _open(
                    context,
                    (_) => Scaffold(
                          appBar: AppBar(title: const Text('Звук')),
                          body: SafeArea(
                            top: false,
                            child: ListView(
                              padding: const EdgeInsets.all(16),
                              children: [
                                PlaybackTransitionSettings(
                                    transitions: transitions)
                              ],
                            ),
                          ),
                        )),
              ),
            if (queueScreen case final builder?)
              ListTile(
                leading: const Icon(Icons.queue_music_rounded),
                title: const Text('Очередь воспроизведения'),
                onTap: () => _open(context, builder),
              ),
            ListTile(
              leading: const Icon(Icons.info_outline_rounded),
              title: const Text('О версии'),
              onTap: () => _about(context),
            ),
          ],
        ),
      ),
    );
  }
}
