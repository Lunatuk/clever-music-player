enum WaveMode {
  balanced,
  discovery,
  focus,
  favorites,
  deepCuts;

  String get storageKey => switch (this) {
        WaveMode.balanced => 'balanced',
        WaveMode.discovery => 'discovery',
        WaveMode.focus => 'focus',
        WaveMode.favorites => 'favorites',
        WaveMode.deepCuts => 'deep_cuts',
      };

  String get label => switch (this) {
        WaveMode.balanced => 'Сбалансированный',
        WaveMode.discovery => 'Открытия',
        WaveMode.focus => 'Фокус',
        WaveMode.favorites => 'Любимое',
        WaveMode.deepCuts => 'Редкое',
      };

  double get explorationShare => switch (this) {
        WaveMode.balanced => .25,
        WaveMode.discovery => .40,
        WaveMode.focus => .10,
        WaveMode.favorites => 0,
        WaveMode.deepCuts => .25,
      };

  static WaveMode fromStorageKey(String? value) {
    return WaveMode.values.firstWhere(
      (mode) => mode.storageKey == value,
      orElse: () => WaveMode.balanced,
    );
  }
}
