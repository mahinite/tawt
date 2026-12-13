abstract interface class Clock {
  DateTime now();

  int nowMs() => now().millisecondsSinceEpoch;
}

class SystemClock implements Clock {
  const SystemClock();

  @override
  DateTime now() => DateTime.now();

  @override
  int nowMs() => DateTime.now().millisecondsSinceEpoch;
}
