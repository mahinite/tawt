import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' hide SystemSoundType;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../core/constants/app_constants.dart';
import '../../../core/theme/tawt_theme.dart';
import '../../../core/theme/tokens.dart';
import '../../../shared/background/background_control_client.dart';
import 'settings_notifier.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  late final TextEditingController _pomodoroCtrl;
  late final TextEditingController _shortBreakCtrl;
  late final TextEditingController _longBreakCtrl;
  late final TextEditingController _intervalCtrl;

  final _pomodoroFocus = FocusNode();
  final _shortBreakFocus = FocusNode();
  final _longBreakFocus = FocusNode();
  final _intervalFocus = FocusNode();
  final BackgroundControlClient _controlClient = BackgroundControlClient();
  SystemSoundType? _pickingSoundType;

  @override
  void initState() {
    super.initState();
    final s = ref.read(settingsProvider);
    _pomodoroCtrl = TextEditingController(text: '${s.pomodoroLength}');
    _shortBreakCtrl = TextEditingController(text: '${s.shortBreakLength}');
    _longBreakCtrl = TextEditingController(text: '${s.longBreakLength}');
    _intervalCtrl = TextEditingController(text: '${s.longBreakInterval}');

    _pomodoroFocus.addListener(() {
      if (!_pomodoroFocus.hasFocus) _commitPomodoro();
    });
    _shortBreakFocus.addListener(() {
      if (!_shortBreakFocus.hasFocus) _commitShortBreak();
    });
    _longBreakFocus.addListener(() {
      if (!_longBreakFocus.hasFocus) _commitLongBreak();
    });
    _intervalFocus.addListener(() {
      if (!_intervalFocus.hasFocus) _commitInterval();
    });
  }

  int _clampDuration(String raw) {
    final parsed = int.tryParse(raw.trim());
    if (parsed == null) return AppConstants.minDurationMinutes;
    return parsed.clamp(
      AppConstants.minDurationMinutes,
      AppConstants.maxDurationMinutes,
    );
  }

  void _commitPomodoro() {
    final safe = _clampDuration(_pomodoroCtrl.text);
    _pomodoroCtrl.text = '$safe';
    ref.read(settingsProvider.notifier).updateSettings(pomodoroLength: safe);
  }

  void _commitShortBreak() {
    final safe = _clampDuration(_shortBreakCtrl.text);
    _shortBreakCtrl.text = '$safe';
    ref.read(settingsProvider.notifier).updateSettings(shortBreakLength: safe);
  }

  void _commitLongBreak() {
    final safe = _clampDuration(_longBreakCtrl.text);
    _longBreakCtrl.text = '$safe';
    ref.read(settingsProvider.notifier).updateSettings(longBreakLength: safe);
  }

  void _commitInterval() {
    final parsed = int.tryParse(_intervalCtrl.text.trim());
    final safe = (parsed == null || parsed < 0) ? 0 : parsed;
    _intervalCtrl.text = '$safe';
    ref.read(settingsProvider.notifier).updateSettings(longBreakInterval: safe);
  }

  @override
  void dispose() {
    _pomodoroFocus.dispose();
    _shortBreakFocus.dispose();
    _longBreakFocus.dispose();
    _intervalFocus.dispose();
    _pomodoroCtrl.dispose();
    _shortBreakCtrl.dispose();
    _longBreakCtrl.dispose();
    _intervalCtrl.dispose();
    super.dispose();
  }

  Future<void> _openFeedback() async {
    final uri = Uri.parse(AppConstants.feedbackUrl);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  String _formatSoundValue(String? uri) {
    if (uri == null || uri.trim().isEmpty) return 'Default';
    if (uri == BackgroundControlConstants.silentSoundUri) return 'Silent';
    return 'Custom';
  }

  Future<void> _pickSystemSound(SystemSoundType type) async {
    if (_pickingSoundType != null) return;
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return;
    }
    setState(() => _pickingSoundType = type);
    try {
      final result = await _controlClient.pickSystemSound(type);
      if (!mounted) return;
      final notifier = ref.read(settingsProvider.notifier);
      if (type == SystemSoundType.notification) {
        notifier.updateSettings(
          notificationSoundUri: result.uri,
          clearNotificationSoundUri: result.uri == null,
        );
      } else {
        notifier.updateSettings(
          alarmSoundUri: result.uri,
          clearAlarmSoundUri: result.uri == null,
        );
      }
    } on BackgroundControlException catch (e) {
      if (!mounted) return;
      if (e.errorCode == BackgroundControlErrorCode.soundPickerCancelled ||
          e.errorCode == BackgroundControlErrorCode.soundPickerBusy) {
        return;
      }
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Sound picker unavailable')),
      );
    } finally {
      if (mounted) {
        setState(() => _pickingSoundType = null);
      } else {
        _pickingSoundType = null;
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = ref.watch(settingsProvider);
    final notifier = ref.read(settingsProvider.notifier);
    final colors = context.tawtColors;

    return Scaffold(
      backgroundColor: colors.background,
      appBar: AppBar(
        title: Text(
          'Settings',
          style: TextStyle(
            fontFamily: 'Geist',
            fontSize: 20,
            fontWeight: FontWeight.w500,
            color: colors.textPrimary,
          ),
        ),
        backgroundColor: colors.background,
        elevation: 0,
        leading: IconButton(
          icon: Icon(Icons.arrow_back_rounded, color: colors.textPrimary),
          onPressed: () => Navigator.of(context).pop(),
        ),
      ),
      body: SafeArea(
        child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _SectionHeading(label: 'Durations (minutes)', colors: colors),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _DurationField(
                        label: 'Work',
                        controller: _pomodoroCtrl,
                        focusNode: _pomodoroFocus,
                        onSubmitted: _commitPomodoro,
                        colors: colors,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _DurationField(
                        label: 'Short Break',
                        controller: _shortBreakCtrl,
                        focusNode: _shortBreakFocus,
                        onSubmitted: _commitShortBreak,
                        colors: colors,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _DurationField(
                        label: 'Long Break',
                        controller: _longBreakCtrl,
                        focusNode: _longBreakFocus,
                        onSubmitted: _commitLongBreak,
                        colors: colors,
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 20),
                Divider(height: 1, thickness: 1, color: colors.borderSubtle),
                const SizedBox(height: 18),

                _SectionHeading(label: 'Cycles', colors: colors),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: colors.surfaceSubtle,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: colors.border),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Expanded(
                        child: Text(
                          'Long break interval',
                          style: TextStyle(
                            fontFamily: 'Geist',
                            fontSize: 14,
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      SizedBox(
                        width: 64,
                        child: TextField(
                          controller: _intervalCtrl,
                          focusNode: _intervalFocus,
                          keyboardType: TextInputType.number,
                          inputFormatters: [
                            FilteringTextInputFormatter.digitsOnly,
                          ],
                          textAlign: TextAlign.center,
                          onSubmitted: (_) => _commitInterval(),
                          style: TextStyle(
                            fontFamily: 'Geist',
                            fontSize: 14,
                            fontFeatures: const [
                              FontFeature.tabularFigures(),
                            ],
                            color: colors.textPrimary,
                          ),
                          decoration: const InputDecoration(
                            contentPadding: EdgeInsets.symmetric(
                              horizontal: 8,
                              vertical: 8,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 20),
                Divider(height: 1, thickness: 1, color: colors.borderSubtle),
                const SizedBox(height: 18),

                _SectionHeading(label: 'Theme', colors: colors),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: _ThemeOptionButton(
                        label: 'Dark',
                        isSelected: settings.themeId == TawtTheme.darkId,
                        colors: colors,
                        onTap: () => notifier.updateSettings(
                          themeId: TawtTheme.darkId,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _ThemeOptionButton(
                        label: 'Light',
                        isSelected: settings.themeId == TawtTheme.lightId,
                        colors: colors,
                        onTap: () => notifier.updateSettings(
                          themeId: TawtTheme.lightId,
                        ),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 20),
                Divider(height: 1, thickness: 1, color: colors.borderSubtle),
                const SizedBox(height: 18),

                _SectionHeading(label: 'Options', colors: colors),
                const SizedBox(height: 12),
                _ToggleRow(
                  label: 'Auto Advance',
                  value: settings.autoAdvance,
                  colors: colors,
                  onChanged: (v) =>
                      notifier.updateSettings(autoAdvance: v),
                ),
                const SizedBox(height: 8),
                _ToggleRow(
                  label: 'Auto Complete Task',
                  value: settings.autoAdvanceTask,
                  colors: colors,
                  onChanged: (v) =>
                      notifier.updateSettings(autoAdvanceTask: v),
                ),
                const SizedBox(height: 8),
                _ToggleRow(
                  label: 'Sound effects',
                  value: settings.soundEnabled,
                  colors: colors,
                  onChanged: (v) => notifier.updateSettings(soundEnabled: v),
                ),
                if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) ...[
                  const SizedBox(height: 8),
                  _ValueRow(
                    label: 'Notification sound',
                    value: _formatSoundValue(settings.notificationSoundUri),
                    colors: colors,
                    onTap: () => _pickSystemSound(SystemSoundType.notification),
                  ),
                  const SizedBox(height: 8),
                  _ValueRow(
                    label: 'Alarm sound',
                    value: _formatSoundValue(settings.alarmSoundUri),
                    colors: colors,
                    onTap: () => _pickSystemSound(SystemSoundType.alarm),
                  ),
                ],

                const SizedBox(height: 20),
                Divider(height: 1, thickness: 1, color: colors.borderSubtle),
                const SizedBox(height: 18),

                _SectionHeading(label: "What's New", colors: colors),
                const SizedBox(height: 12),
                for (final entry in AppConstants.changelog) ...[
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Expanded(
                        child: Text(
                          entry.title,
                          style: TextStyle(
                            fontFamily: 'Geist',
                            fontSize: 13.5,
                            fontWeight: FontWeight.w500,
                            color: colors.textSecondary,
                          ),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        entry.version,
                        style: TextStyle(
                          fontFamily: 'Geist',
                          fontSize: 12,
                          fontFeatures: const [FontFeature.tabularFigures()],
                          color: colors.textMuted,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  for (final change in entry.changes)
                    Padding(
                      padding: const EdgeInsets.only(left: 10, bottom: 4),
                      child: Text(
                        '• $change',
                        style: TextStyle(
                          fontFamily: 'Geist',
                          fontSize: 12.5,
                          color: colors.textMuted,
                        ),
                      ),
                    ),
                  const SizedBox(height: 12),
                ],

                const SizedBox(height: 20),

                // Footer
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Text(
                      '${AppConstants.appName} ${AppConstants.appVersion}',
                      style: TextStyle(
                        fontFamily: 'CourierPrime',
                        fontSize: 12,
                        color: colors.textMuted,
                      ),
                    ),
                    InkWell(
                      borderRadius: BorderRadius.circular(8),
                      onTap: _openFeedback,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 4,
                        ),
                        child: Text(
                          'Send Feedback',
                          style: TextStyle(
                            fontFamily: 'Geist',
                            fontSize: 12.5,
                            color: colors.textMuted,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
              ],
            ),
          ),
      ),
    );
  }
}

class _SectionHeading extends StatelessWidget {
  const _SectionHeading({required this.label, required this.colors});

  final String label;
  final TawtColors colors;

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        fontFamily: 'Geist',
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        color: colors.textMuted,
      ),
    );
  }
}

class _DurationField extends StatelessWidget {
  const _DurationField({
    required this.label,
    required this.controller,
    required this.focusNode,
    required this.onSubmitted,
    required this.colors,
  });

  final String label;
  final TextEditingController controller;
  final FocusNode focusNode;
  final VoidCallback onSubmitted;
  final TawtColors colors;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontFamily: 'Geist',
            fontSize: 12,
            fontWeight: FontWeight.w500,
            color: colors.textMuted,
          ),
        ),
        const SizedBox(height: 6),
        TextField(
          controller: controller,
          focusNode: focusNode,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          textAlign: TextAlign.center,
          onSubmitted: (_) => onSubmitted(),
          style: TextStyle(
            fontFamily: 'Geist',
            fontSize: 14,
            fontFeatures: const [FontFeature.tabularFigures()],
            color: colors.textPrimary,
          ),
          decoration: const InputDecoration(
            contentPadding: EdgeInsets.symmetric(horizontal: 10, vertical: 10),
          ),
        ),
      ],
    );
  }
}

class _ThemeOptionButton extends StatelessWidget {
  const _ThemeOptionButton({
    required this.label,
    required this.isSelected,
    required this.colors,
    required this.onTap,
  });

  final String label;
  final bool isSelected;
  final TawtColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: isSelected ? colors.pillActiveBackground : colors.surfaceSubtle,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          height: 44,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: isSelected ? colors.pillActiveBackground : colors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontFamily: 'Geist',
              fontSize: 14,
              fontWeight: FontWeight.w500,
              color: isSelected
                  ? colors.pillActiveText
                  : colors.textSecondary,
            ),
          ),
        ),
      ),
    );
  }
}

class _ToggleRow extends StatelessWidget {
  const _ToggleRow({
    required this.label,
    required this.value,
    required this.colors,
    required this.onChanged,
  });

  final String label;
  final bool value;
  final TawtColors colors;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: colors.surfaceSubtle,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () => onChanged(!value),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontFamily: 'Geist',
                    fontSize: 14,
                    color: colors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              _TawtCheckbox(checked: value, colors: colors),
            ],
          ),
        ),
      ),
    );
  }
}

class _ValueRow extends StatelessWidget {
  const _ValueRow({
    required this.label,
    required this.value,
    required this.colors,
    required this.onTap,
  });

  final String label;
  final String value;
  final TawtColors colors;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: colors.surfaceSubtle,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: colors.border),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  label,
                  style: TextStyle(
                    fontFamily: 'Geist',
                    fontSize: 14,
                    color: colors.textSecondary,
                  ),
                ),
              ),
              const SizedBox(width: 12),
              Text(
                value,
                style: TextStyle(
                  fontFamily: 'Geist',
                  fontSize: 13.5,
                  color: colors.textMuted,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TawtCheckbox extends StatelessWidget {
  const _TawtCheckbox({required this.checked, required this.colors});

  final bool checked;
  final TawtColors colors;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      duration: const Duration(milliseconds: 120),
      width: 20,
      height: 20,
      decoration: BoxDecoration(
        color: checked ? colors.pillActiveBackground : Colors.transparent,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(
          color: checked ? colors.pillActiveBackground : colors.borderStrong,
        ),
      ),
      child: checked
          ? Icon(
              Icons.check_rounded,
              size: 14,
              color: colors.pillActiveText,
            )
          : null,
    );
  }
}