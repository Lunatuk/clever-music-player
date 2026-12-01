import 'package:flutter/material.dart';

import 'android_exact_copies.dart';
import 'android_import_controller.dart';

final class AndroidExactCopiesScreen extends StatelessWidget {
  const AndroidExactCopiesScreen(
      {super.key, required this.copies, required this.importer});

  final AndroidExactCopies copies;
  final AndroidImportController importer;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('Точные копии')),
        body: SafeArea(
          top: false,
          child: ListenableBuilder(
            listenable: Listenable.merge([copies, importer]),
            builder: (context, _) => ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
              children: [
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Показывать точные копии'),
                  value: copies.showCopies,
                  onChanged: copies.setShowCopies,
                ),
                const Padding(
                  padding: EdgeInsets.symmetric(vertical: 12),
                  child: Text(
                      'Файлы одинакового размера проверяются автоматически. Здесь можно проверить их повторно. Версии с разными тегами можно сравнить через «Сравнить аудио».',
                      textAlign: TextAlign.start),
                ),
                if (copies.busy) ...[
                  LinearProgressIndicator(
                      value: copies.total == 0
                          ? null
                          : copies.processed / copies.total),
                  const SizedBox(height: 8),
                  Text('Обработано ${copies.processed} из ${copies.total}'),
                  TextButton(
                      onPressed: copies.cancel,
                      child: const Text('Остановить проверку')),
                ] else
                  FilledButton.icon(
                    onPressed: importer.busy ? null : copies.check,
                    icon: const Icon(Icons.fact_check_outlined),
                    label: const Text('Проверить точные копии'),
                  ),
                if (copies.message case final message?)
                  Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(message)),
              ],
            ),
          ),
        ),
      );
}
