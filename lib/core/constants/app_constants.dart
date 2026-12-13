class ChangelogEntry {
  const ChangelogEntry({
    required this.version,
    required this.title,
    required this.changes,
  });

  final String version;
  final String title;
  final List<String> changes;
}

class AppConstants {
  AppConstants._();

  static const String appName = 'TAWT';
  static const String appVersion = '0.2.0';
  static const String feedbackUrl = 'https://forms.gle/umPB23UqTPCzZmvJA';

  static const int minDurationMinutes = 1;
  static const int maxDurationMinutes = 90;
  static const int minInterval = 0;
  static const int defaultTaskMinutes = 60;

  static const double compactWidthBreakpoint = 640;
  static const double wideWidthBreakpoint = 1024;
  static const double ultraWideWidthBreakpoint = 1440;
  static const double compactHeightBreakpoint = 600;

  static const List<ChangelogEntry> changelog = [
    ChangelogEntry(
      version: '0.2.0',
      title: 'Flutter Rebuild (Android MVP)',
      changes: [
        'Native Flutter engine with drift-free wall-clock timekeeping',
        'Compact inline active task display with progress indicator',
        'Dark & Light monochromatic themes',
        'Scheduled completion notifications & lifecycle catch-up',
      ],
    ),
    ChangelogEntry(
      version: '0.1.0',
      title: 'Legacy MVP',
      changes: [
        'Pomodoro timer engine',
        'Task tracking system',
        'Cycle system & settings panel',
      ],
    ),
  ];
}
