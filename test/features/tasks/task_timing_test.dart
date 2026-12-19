import 'package:flutter_test/flutter_test.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/tasks/domain/task_timing.dart';
import 'package:tawt/shared/services/clock.dart';

class _FakeClock implements Clock {
  _FakeClock([DateTime? initial])
      : _now = initial ?? DateTime.utc(2026, 1, 1, 12, 0, 0);

  DateTime _now;

  void advance(Duration duration) {
    _now = _now.add(duration);
  }

  void setNow(DateTime next) {
    _now = next;
  }

  @override
  DateTime now() => _now;

  @override
  int nowMs() => _now.millisecondsSinceEpoch;
}

TaskTimingEntry _entry(
  String id, {
  required int targetMinutes,
  int focusedMs = 0,
}) {
  return TaskTimingEntry(
    id: id,
    targetMinutes: targetMinutes,
    focusedMs: focusedMs,
  );
}

void main() {
  group('Time representation & clock guards', () {
    test('completedSeconds is derived from authoritative focusedMs via integer division', () {
      expect(TaskTiming.completedSecondsFromMs(-500), 0);
      expect(TaskTiming.completedSecondsFromMs(0), 0);
      expect(TaskTiming.completedSecondsFromMs(999), 0);
      expect(TaskTiming.completedSecondsFromMs(1000), 1);
      expect(TaskTiming.completedSecondsFromMs(2999), 2);

      final entry = _entry('a', targetMinutes: 5, focusedMs: 4999);
      expect(entry.focusedMs, 4999);
      expect(entry.completedSeconds, 4);
      expect(entry.targetMs, 300000);
    });

    test('sub-second focusedMs accumulates accurately across multiple steps', () {
      var queue = [_entry('a', targetMinutes: 1)];
      var anchor = 1000;

      for (var i = 0; i < 4; i++) {
        final now = anchor + 400;
        final result = TaskTiming.applyTimestamps(
          activeQueue: queue,
          mode: TaskTimerMode.stopwatch,
          autoAdvanceTask: false,
          anchorMs: anchor,
          nowMs: now,
        );
        queue = result.updatedQueue;
        anchor = result.nextAnchorMs;
      }

      expect(queue.single.focusedMs, 1600);
      expect(queue.single.completedSeconds, 1);
    });

    test('computeElapsedMs clamps negative deltas when system clock moves backwards', () {
      expect(TaskTiming.computeElapsedMs(anchorMs: 1000, nowMs: 1750), 750);
      expect(TaskTiming.computeElapsedMs(anchorMs: 1000, nowMs: 1000), 0);
      expect(TaskTiming.computeElapsedMs(anchorMs: 5000, nowMs: 3000), 0);
    });

    test('normalizes negative stored focusedMs and negative elapsedMs safely', () {
      final result = TaskTiming.applyElapsedMs(
        activeQueue: [_entry('a', targetMinutes: 5, focusedMs: -1200)],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
        elapsedMs: -500,
        nextAnchorMs: 2000,
      );

      expect(result.elapsedMs, 0);
      expect(result.updatedQueue.single.focusedMs, 0);
      expect(result.activeSnapshot!.focusedMs, 0);
      expect(result.activeSnapshot!.remainingMs, 300000);
    });
  });

  group('Invalid configuration rejection', () {
    test('Stopwatch + Auto Advance throws ArgumentError across all entry points', () {
      final task = _entry('a', targetMinutes: 10);
      final clock = _FakeClock();

      expect(
        () => TaskTiming.validateConfig(
          mode: TaskTimerMode.stopwatch,
          autoAdvanceTask: true,
        ),
        throwsArgumentError,
      );
      expect(
        () => TaskTiming.evaluateTask(
          task: task,
          mode: TaskTimerMode.stopwatch,
          autoAdvanceTask: true,
        ),
        throwsArgumentError,
      );
      expect(
        () => TaskTiming.evaluateTaskAt(
          task: task,
          mode: TaskTimerMode.stopwatch,
          autoAdvanceTask: true,
          anchorMs: 0,
          nowMs: 1000,
        ),
        throwsArgumentError,
      );
      expect(
        () => TaskTiming.applyElapsedMs(
          activeQueue: [task],
          mode: TaskTimerMode.stopwatch,
          autoAdvanceTask: true,
          elapsedMs: 1000,
        ),
        throwsArgumentError,
      );
      expect(
        () => TaskTiming.applyTimestamps(
          activeQueue: [task],
          mode: TaskTimerMode.stopwatch,
          autoAdvanceTask: true,
          anchorMs: 0,
          nowMs: 1000,
        ),
        throwsArgumentError,
      );
      expect(
        () => TaskTiming.applyWithClock(
          activeQueue: [task],
          mode: TaskTimerMode.stopwatch,
          autoAdvanceTask: true,
          anchorMs: clock.nowMs(),
          clock: clock,
        ),
        throwsArgumentError,
      );
    });
  });

  group('Timer + Auto Advance', () {
    test('credits partial progress without completing or entering overtime', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [
          _entry('a', targetMinutes: 2),
          _entry('b', targetMinutes: 3),
        ],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 0,
        nowMs: 45500,
      );

      expect(result.completedTasks, isEmpty);
      expect(result.newlyExpiredTaskIds, isEmpty);
      expect(result.activeTaskChanged, isFalse);
      expect(result.remainingUnassignedMs, 0);
      expect(result.updatedQueue[0].focusedMs, 45500);
      expect(result.updatedQueue[1].focusedMs, 0);
      expect(result.activeSnapshot!.remainingMs, 74500);
      expect(result.activeSnapshot!.overtimeMs, 0);
      expect(result.activeSnapshot!.isExpired, isFalse);
      expect(result.activeSnapshot!.isInOvertime, isFalse);
      expect(result.activeSnapshot!.progress, closeTo(45500 / 120000, 1e-9));
    });

    test('completes task at exact allocation and promotes next task', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [
          _entry('a', targetMinutes: 1, focusedMs: 20000),
          _entry('b', targetMinutes: 2),
        ],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 1000,
        nowMs: 41000,
      );

      expect(result.completedTasks, [_entry('a', targetMinutes: 1, focusedMs: 60000)]);
      expect(result.newlyExpiredTaskIds, ['a']);
      expect(result.activeTaskChanged, isTrue);
      expect(result.remainingUnassignedMs, 0);
      expect(result.updatedQueue, [_entry('b', targetMinutes: 2, focusedMs: 0)]);
      expect(result.activeSnapshot!.taskId, 'b');
      expect(result.activeSnapshot!.remainingMs, 120000);
    });

    test('completes multiple tasks in one elapsed interval and rolls over millisecond remainder', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [
          _entry('a', targetMinutes: 1, focusedMs: 15250), // needs 44750ms
          _entry('b', targetMinutes: 2), // needs 120000ms
          _entry('c', targetMinutes: 1), // needs 60000ms
          _entry('d', targetMinutes: 5), // should receive 25250ms
        ],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 0,
        nowMs: 250000,
      );

      expect(result.completedTasks, [
        _entry('a', targetMinutes: 1, focusedMs: 60000),
        _entry('b', targetMinutes: 2, focusedMs: 120000),
        _entry('c', targetMinutes: 1, focusedMs: 60000),
      ]);
      expect(result.newlyExpiredTaskIds, ['a', 'b', 'c']);
      expect(result.activeTaskChanged, isTrue);
      expect(result.remainingUnassignedMs, 0);
      expect(result.updatedQueue, [
        _entry('d', targetMinutes: 5, focusedMs: 25250),
      ]);
      expect(result.activeSnapshot!.taskId, 'd');
      expect(result.activeSnapshot!.remainingMs, 274750);
    });

    test('stops assigning time when queue is exhausted and reports leftover', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [
          _entry('a', targetMinutes: 1),
          _entry('b', targetMinutes: 2),
        ],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 0,
        nowMs: 240500,
      );

      expect(result.completedTasks, [
        _entry('a', targetMinutes: 1, focusedMs: 60000),
        _entry('b', targetMinutes: 2, focusedMs: 120000),
      ]);
      expect(result.newlyExpiredTaskIds, ['a', 'b']);
      expect(result.updatedQueue, isEmpty);
      expect(result.hasActiveTask, isFalse);
      expect(result.activeTaskChanged, isTrue);
      expect(result.activeSnapshot, isNull);
      expect(result.remainingUnassignedMs, 60500);
    });

    test('handles empty queue safely without inventing tasks', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: const [],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 1000,
        nowMs: 6000,
      );

      expect(result.updatedQueue, isEmpty);
      expect(result.completedTasks, isEmpty);
      expect(result.newlyExpiredTaskIds, isEmpty);
      expect(result.hasActiveTask, isFalse);
      expect(result.activeTaskChanged, isFalse);
      expect(result.activeSnapshot, isNull);
      expect(result.elapsedMs, 5000);
      expect(result.remainingUnassignedMs, 5000);
      expect(result.nextAnchorMs, 6000);
    });

    test('completes already-expired task immediately without truncating actual focusedMs', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [
          _entry('a', targetMinutes: 1, focusedMs: 75000),
          _entry('b', targetMinutes: 2),
        ],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 0,
        nowMs: 10500,
      );

      expect(result.completedTasks, [
        _entry('a', targetMinutes: 1, focusedMs: 75000),
      ]);
      expect(result.newlyExpiredTaskIds, isEmpty);
      expect(result.activeTaskChanged, isTrue);
      expect(result.updatedQueue, [
        _entry('b', targetMinutes: 2, focusedMs: 10500),
      ]);
      expect(result.remainingUnassignedMs, 0);
    });

    test('duplicate timestamp call with updated queue is idempotent', () {
      final first = TaskTiming.applyTimestamps(
        activeQueue: [
          _entry('a', targetMinutes: 1),
          _entry('b', targetMinutes: 2),
        ],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 0,
        nowMs: 90000,
      );

      final duplicate = TaskTiming.applyTimestamps(
        activeQueue: first.updatedQueue,
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: first.nextAnchorMs,
        nowMs: 90000,
      );

      expect(duplicate.completedTasks, isEmpty);
      expect(duplicate.newlyExpiredTaskIds, isEmpty);
      expect(duplicate.activeTaskChanged, isFalse);
      expect(duplicate.updatedQueue, first.updatedQueue);
    });

    test('clock rollback in Timer + Auto assigns 0ms and re-anchors to nowMs', () {
      final rolledBack = TaskTiming.applyTimestamps(
        activeQueue: [_entry('a', targetMinutes: 2, focusedMs: 30000)],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 50000,
        nowMs: 40000,
      );

      expect(rolledBack.elapsedMs, 0);
      expect(rolledBack.nextAnchorMs, 40000);
      expect(rolledBack.updatedQueue.single.focusedMs, 30000);
      expect(rolledBack.completedTasks, isEmpty);

      final resumed = TaskTiming.applyTimestamps(
        activeQueue: rolledBack.updatedQueue,
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: rolledBack.nextAnchorMs,
        nowMs: 45000,
      );

      expect(resumed.elapsedMs, 5000);
      expect(resumed.updatedQueue.single.focusedMs, 35000);
    });
  });

  group('Timer + Manual', () {
    test('reports expiry strictly once on crossing target and keeps task active during overtime', () {
      final queue0 = [
        _entry('a', targetMinutes: 1, focusedMs: 50000),
        _entry('b', targetMinutes: 2),
      ];

      // Reach target exactly (60s)
      final atExpiry = TaskTiming.applyTimestamps(
        activeQueue: queue0,
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
        anchorMs: 0,
        nowMs: 10000,
      );

      expect(atExpiry.completedTasks, isEmpty);
      expect(atExpiry.newlyExpiredTaskIds, ['a']);
      expect(atExpiry.activeTaskChanged, isFalse);
      expect(atExpiry.updatedQueue.length, 2);
      expect(atExpiry.updatedQueue[0].focusedMs, 60000);
      expect(atExpiry.updatedQueue[1].focusedMs, 0);
      expect(atExpiry.activeSnapshot!.remainingMs, 0);
      expect(atExpiry.activeSnapshot!.overtimeMs, 0);
      expect(atExpiry.activeSnapshot!.isExpired, isTrue);
      expect(atExpiry.activeSnapshot!.isInOvertime, isFalse);
      expect(atExpiry.activeSnapshot!.progress, 1.0);

      // Duplicate call at same timestamp must not re-emit expiry
      final duplicate = TaskTiming.applyTimestamps(
        activeQueue: atExpiry.updatedQueue,
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
        anchorMs: atExpiry.nextAnchorMs,
        nowMs: 10000,
      );
      expect(duplicate.newlyExpiredTaskIds, isEmpty);

      // Continue accruing into overtime
      final overtime = TaskTiming.applyTimestamps(
        activeQueue: atExpiry.updatedQueue,
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
        anchorMs: atExpiry.nextAnchorMs,
        nowMs: 25750,
      );

      expect(overtime.completedTasks, isEmpty);
      expect(overtime.newlyExpiredTaskIds, isEmpty);
      expect(overtime.updatedQueue[0].focusedMs, 75750);
      expect(overtime.updatedQueue[0].completedSeconds, 75);
      expect(overtime.activeSnapshot!.remainingMs, 0);
      expect(overtime.activeSnapshot!.overtimeMs, 15750);
      expect(overtime.activeSnapshot!.isExpired, isTrue);
      expect(overtime.activeSnapshot!.isInOvertime, isTrue);
      expect(overtime.activeSnapshot!.progress, 1.0);
    });

    test('jumping directly past target from below emits expiry once and records overtime', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [_entry('a', targetMinutes: 1, focusedMs: 45000)],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
        anchorMs: 0,
        nowMs: 30000,
      );

      expect(result.newlyExpiredTaskIds, ['a']);
      expect(result.completedTasks, isEmpty);
      expect(result.activeSnapshot!.focusedMs, 75000);
      expect(result.activeSnapshot!.overtimeMs, 15000);
      expect(result.activeSnapshot!.isInOvertime, isTrue);
    });

    test('does not emit newlyExpiredTaskIds when task starts already at or past target', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [_entry('a', targetMinutes: 1, focusedMs: 65000)],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
        anchorMs: 0,
        nowMs: 5000,
      );

      expect(result.newlyExpiredTaskIds, isEmpty);
      expect(result.activeSnapshot!.focusedMs, 70000);
      expect(result.activeSnapshot!.overtimeMs, 10000);
      expect(result.activeSnapshot!.isExpired, isTrue);
    });

    test('supports allocation edit examples via evaluateTask', () {
      // 30-min estimate with 12 min spent -> edited to 45 min leaves 33 min.
      final expanded = TaskTiming.evaluateTask(
        task: _entry('a', targetMinutes: 45, focusedMs: 12 * 60000),
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
      );
      expect(expanded.focusedMs, 12 * 60000);
      expect(expanded.remainingMs, 33 * 60000);
      expect(expanded.overtimeMs, 0);
      expect(expanded.isExpired, isFalse);

      // 30-min estimate with 12 min spent -> edited to 10 min enters 2 min overtime.
      final shrunk = TaskTiming.evaluateTask(
        task: _entry('a', targetMinutes: 10, focusedMs: 12 * 60000),
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
      );
      expect(shrunk.focusedMs, 12 * 60000);
      expect(shrunk.remainingMs, 0);
      expect(shrunk.overtimeMs, 2 * 60000);
      expect(shrunk.isExpired, isTrue);
      expect(shrunk.isInOvertime, isTrue);
    });

    test('clock rollback never reduces accumulated focus time or overtime', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [_entry('a', targetMinutes: 1, focusedMs: 70000)],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
        anchorMs: 20000,
        nowMs: 15000,
      );

      expect(result.elapsedMs, 0);
      expect(result.nextAnchorMs, 15000);
      expect(result.updatedQueue.single.focusedMs, 70000);
      expect(result.activeSnapshot!.overtimeMs, 10000);
    });
  });

  group('Stopwatch + Manual', () {
    test('accumulates actual focus time with no target countdown, expiry, or overtime', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [
          _entry('a', targetMinutes: 1, focusedMs: 50000),
          _entry('b', targetMinutes: 5),
        ],
        mode: TaskTimerMode.stopwatch,
        autoAdvanceTask: false,
        anchorMs: 0,
        nowMs: 120500,
      );

      expect(result.completedTasks, isEmpty);
      expect(result.newlyExpiredTaskIds, isEmpty);
      expect(result.activeTaskChanged, isFalse);
      expect(result.remainingUnassignedMs, 0);
      expect(result.updatedQueue[0].focusedMs, 170500);
      expect(result.updatedQueue[0].completedSeconds, 170);
      expect(result.updatedQueue[1].focusedMs, 0);

      final snapshot = result.activeSnapshot!;
      expect(snapshot.remainingMs, isNull);
      expect(snapshot.progress, isNull);
      expect(snapshot.overtimeMs, 0);
      expect(snapshot.isExpired, isFalse);
      expect(snapshot.isInOvertime, isFalse);
    });

    test('clock rollback returns 0 elapsed and preserves accumulated time', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [_entry('a', targetMinutes: 10, focusedMs: 12345)],
        mode: TaskTimerMode.stopwatch,
        autoAdvanceTask: false,
        anchorMs: 9000,
        nowMs: 4000,
      );

      expect(result.elapsedMs, 0);
      expect(result.nextAnchorMs, 4000);
      expect(result.updatedQueue.single.focusedMs, 12345);
    });
  });

  group('evaluateTaskAt, applyWithClock, and immutability', () {
    test('evaluateTaskAt matches applyTimestamps across all three valid modes', () {
      final task = _entry('a', targetMinutes: 1, focusedMs: 40000);

      final autoSnap = TaskTiming.evaluateTaskAt(
        task: task,
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 0,
        nowMs: 30000,
      );
      expect(autoSnap.focusedMs, 60000);
      expect(autoSnap.remainingMs, 0);
      expect(autoSnap.overtimeMs, 0);
      expect(autoSnap.isExpired, isTrue);
      expect(autoSnap.progress, 1.0);

      final manualSnap = TaskTiming.evaluateTaskAt(
        task: task,
        mode: TaskTimerMode.timer,
        autoAdvanceTask: false,
        anchorMs: 0,
        nowMs: 30000,
      );
      expect(manualSnap.focusedMs, 70000);
      expect(manualSnap.remainingMs, 0);
      expect(manualSnap.overtimeMs, 10000);
      expect(manualSnap.isExpired, isTrue);
      expect(manualSnap.isInOvertime, isTrue);

      final stopwatchSnap = TaskTiming.evaluateTaskAt(
        task: task,
        mode: TaskTimerMode.stopwatch,
        autoAdvanceTask: false,
        anchorMs: 0,
        nowMs: 30000,
      );
      expect(stopwatchSnap.focusedMs, 70000);
      expect(stopwatchSnap.remainingMs, isNull);
      expect(stopwatchSnap.progress, isNull);
      expect(stopwatchSnap.overtimeMs, 0);
      expect(stopwatchSnap.isExpired, isFalse);

      // Already-overtime task in Auto mode preserves actual focusedMs
      final alreadyOver = TaskTiming.evaluateTaskAt(
        task: _entry('a', targetMinutes: 1, focusedMs: 75000),
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 0,
        nowMs: 10000,
      );
      expect(alreadyOver.focusedMs, 75000);
      expect(alreadyOver.overtimeMs, 0);
      expect(alreadyOver.isExpired, isTrue);
    });

    test('applyWithClock uses injected Clock deterministically', () {
      final clock = _FakeClock();
      final anchor = clock.nowMs();
      clock.advance(const Duration(seconds: 75, milliseconds: 250));

      final result = TaskTiming.applyWithClock(
        activeQueue: [
          _entry('a', targetMinutes: 1),
          _entry('b', targetMinutes: 2),
        ],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: anchor,
        clock: clock,
      );

      expect(result.elapsedMs, 75250);
      expect(result.nextAnchorMs, clock.nowMs());
      expect(result.completedTasks, [_entry('a', targetMinutes: 1, focusedMs: 60000)]);
      expect(result.updatedQueue, [_entry('b', targetMinutes: 2, focusedMs: 15250)]);

      // Backwards clock adjustment produces 0 elapsed
      clock.setNow(clock.now().subtract(const Duration(seconds: 10)));
      final afterRollback = TaskTiming.applyWithClock(
        activeQueue: result.updatedQueue,
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: result.nextAnchorMs,
        clock: clock,
      );
      expect(afterRollback.elapsedMs, 0);
      expect(afterRollback.updatedQueue.single.focusedMs, 15250);
      expect(afterRollback.nextAnchorMs, clock.nowMs());
    });

    test('input queue is not mutated and returned lists are unmodifiable', () {
      final input = [_entry('a', targetMinutes: 1), _entry('b', targetMinutes: 2)];
      final result = TaskTiming.applyTimestamps(
        activeQueue: input,
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 0,
        nowMs: 65000,
      );

      expect(input[0].focusedMs, 0);
      expect(input[1].focusedMs, 0);
      expect(() => result.updatedQueue.add(_entry('c', targetMinutes: 1)), throwsUnsupportedError);
      expect(() => result.completedTasks.clear(), throwsUnsupportedError);
      expect(() => result.newlyExpiredTaskIds.add('x'), throwsUnsupportedError);
    });

    test('matches multi-task catch-up specification (40s / 30s / 90s with 100s interval)', () {
      final result = TaskTiming.applyTimestamps(
        activeQueue: [
          _entry('a', targetMinutes: 1, focusedMs: 20000), // 40s remaining
          _entry('b', targetMinutes: 1, focusedMs: 30000), // 30s remaining
          _entry('c', targetMinutes: 2, focusedMs: 30000), // 90s remaining
        ],
        mode: TaskTimerMode.timer,
        autoAdvanceTask: true,
        anchorMs: 0,
        nowMs: 100000,
      );

      expect(result.completedTasks, [
        _entry('a', targetMinutes: 1, focusedMs: 60000),
        _entry('b', targetMinutes: 1, focusedMs: 60000),
      ]);
      expect(result.newlyExpiredTaskIds, ['a', 'b']);
      expect(result.updatedQueue, [
        _entry('c', targetMinutes: 2, focusedMs: 60000),
      ]);
      expect(result.activeSnapshot!.taskId, 'c');
      expect(result.activeSnapshot!.remainingMs, 60000);
      expect(result.remainingUnassignedMs, 0);
    });

    test('zero elapsed time leaves active tasks unchanged across all valid modes', () {
      final input = [
        _entry('a', targetMinutes: 2, focusedMs: 15000),
        _entry('b', targetMinutes: 3, focusedMs: 5000),
      ];
      const configs = <(TaskTimerMode, bool)>[
        (TaskTimerMode.timer, true),
        (TaskTimerMode.timer, false),
        (TaskTimerMode.stopwatch, false),
      ];

      for (final (mode, autoAdvance) in configs) {
        final result = TaskTiming.applyTimestamps(
          activeQueue: input,
          mode: mode,
          autoAdvanceTask: autoAdvance,
          anchorMs: 10000,
          nowMs: 10000,
        );

        expect(result.elapsedMs, 0);
        expect(result.nextAnchorMs, 10000);
        expect(result.updatedQueue, input);
        expect(result.completedTasks, isEmpty);
        expect(result.newlyExpiredTaskIds, isEmpty);
        expect(result.activeTaskChanged, isFalse);
        expect(result.remainingUnassignedMs, 0);
      }
    });

    test('never credits time beyond the supplied accounting interval', () {
      int totalFocused(List<TaskTimingEntry> items) =>
          items.fold(0, (sum, item) => sum + item.normalizedFocusedMs);

      final scenarios = <({
        List<TaskTimingEntry> queue,
        TaskTimerMode mode,
        bool autoAdvance,
        int elapsedMs,
      })>[
        (
          queue: [_entry('a', targetMinutes: 1, focusedMs: 10000), _entry('b', targetMinutes: 2)],
          mode: TaskTimerMode.timer,
          autoAdvance: true,
          elapsedMs: 30250,
        ),
        (
          queue: [_entry('a', targetMinutes: 1), _entry('b', targetMinutes: 1), _entry('c', targetMinutes: 2)],
          mode: TaskTimerMode.timer,
          autoAdvance: true,
          elapsedMs: 155750,
        ),
        (
          queue: [_entry('a', targetMinutes: 1), _entry('b', targetMinutes: 1)],
          mode: TaskTimerMode.timer,
          autoAdvance: true,
          elapsedMs: 250000, // exceeds entire queue
        ),
        (
          queue: [_entry('a', targetMinutes: 1, focusedMs: 45000), _entry('b', targetMinutes: 2)],
          mode: TaskTimerMode.timer,
          autoAdvance: false,
          elapsedMs: 40000,
        ),
        (
          queue: [_entry('a', targetMinutes: 1, focusedMs: 5000), _entry('b', targetMinutes: 2)],
          mode: TaskTimerMode.stopwatch,
          autoAdvance: false,
          elapsedMs: 99999,
        ),
      ];

      for (final s in scenarios) {
        final beforeTotal = totalFocused(s.queue);
        final result = TaskTiming.applyTimestamps(
          activeQueue: s.queue,
          mode: s.mode,
          autoAdvanceTask: s.autoAdvance,
          anchorMs: 1000,
          nowMs: 1000 + s.elapsedMs,
        );
        final afterTotal =
            totalFocused(result.completedTasks) + totalFocused(result.updatedQueue);
        final credited = afterTotal - beforeTotal;

        expect(credited + result.remainingUnassignedMs, s.elapsedMs);
        expect(credited, lessThanOrEqualTo(s.elapsedMs));
      }
    });

    test('re-processing after advancing anchor does not double-count in Stopwatch mode', () {
      final first = TaskTiming.applyTimestamps(
        activeQueue: [_entry('a', targetMinutes: 10, focusedMs: 2000)],
        mode: TaskTimerMode.stopwatch,
        autoAdvanceTask: false,
        anchorMs: 1000,
        nowMs: 6500,
      );

      final second = TaskTiming.applyTimestamps(
        activeQueue: first.updatedQueue,
        mode: TaskTimerMode.stopwatch,
        autoAdvanceTask: false,
        anchorMs: first.nextAnchorMs,
        nowMs: 6500,
      );

      expect(first.updatedQueue.single.focusedMs, 7500);
      expect(second.elapsedMs, 0);
      expect(second.updatedQueue.single.focusedMs, 7500);
    });
  });
}
