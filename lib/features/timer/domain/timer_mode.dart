enum TimerMode {
  pomodoro('pomodoro', 'Pomodoro'),
  shortBreak('shortBreak', 'Short Break'),
  longBreak('longBreak', 'Long Break');

  const TimerMode(this.id, this.label);

  final String id;
  final String label;

  static TimerMode fromId(String? id) {
    return switch (id) {
      'shortBreak' => TimerMode.shortBreak,
      'longBreak' => TimerMode.longBreak,
      _ => TimerMode.pomodoro,
    };
  }
}
