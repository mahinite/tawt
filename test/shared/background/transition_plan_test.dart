import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:tawt/features/settings/domain/settings.dart';
import 'package:tawt/features/timer/domain/timer_mode.dart';
import 'package:tawt/features/timer/domain/timer_state.dart';
import 'package:tawt/shared/background/transition_plan.dart';
import 'package:tawt/shared/background/transition_plan_generator.dart';

TimerState _runningState({
  TimerMode mode = TimerMode.pomodoro,
  int startMs = 1767268800000,
  int durationSeconds = 1500,
  int cycleCount = 0,
}) {
  return TimerState(
    mode: mode,
    remainingSeconds: durationSeconds,
    running: true,
    cycleCount: cycleCount,
    startTimestampMs: startMs,
    endTimestampMs: startMs + durationSeconds * 1000,
  );
}

void main() {
  group('TransitionPlanGenerator unified progression & semantics', () {
    test('unified autoStartNextSession == false emits only current segment and ignores legacy settings flags', () {
      const settings = Settings(
        pomodoroLength: 25,
        shortBreakLength: 5,
        longBreakLength: 15,
        longBreakInterval: 4,
        autoStartBreak: true,
        autoStartPomodoro: true,
        soundEnabled: true,
      );
      final running = _runningState(
        mode: TimerMode.pomodoro,
        startMs: 100000,
        durationSeconds: 754, // Resumed mid-session
        cycleCount: 1,
      );

      final plan = TransitionPlanGenerator.generate(
        runningState: running,
        settings: settings,
        autoStartNextSession: false,
        planId: 'plan-disabled',
        planGeneration: 7,
        createdAtMs: 100000,
        sourceAggregateRevision: 12,
      );

      expect(plan.schemaVersion, TransitionPlan.currentSchemaVersion);
      expect(plan.planId, 'plan-disabled');
      expect(plan.planGeneration, 7);
      expect(plan.createdAtMs, 100000);
      expect(plan.sourceAggregateRevision, 12);
      expect(plan.soundEnabled, isTrue);

      expect(plan.segments, hasLength(1));
      final first = plan.segments.single;
      expect(first.segmentIndex, 0);
      expect(first.segmentId, 'plan-disabled:0');
      expect(first.mode, TimerMode.pomodoro);
      expect(first.cycleCount, 1);
      expect(first.startMs, 100000);
      expect(first.endMs, 854000);
      expect(first.durationSeconds, 754);
      expect(first.autoStartNext, isFalse);

      expect(
        plan.terminalState,
        const TerminalPausedState(
          mode: TimerMode.shortBreak,
          cycleCount: 1,
          remainingSeconds: 5 * 60,
          stopReason: TransitionPlanStopReason.autoStartDisabled,
        ),
      );
      expect(TransitionPlan.validate(plan), isNull);
    });

    test('unified autoStartNextSession == true ignores false legacy flags and progresses Pomodoro -> Break -> Pomodoro', () {
      const settings = Settings(
        pomodoroLength: 25,
        shortBreakLength: 5,
        longBreakLength: 15,
        longBreakInterval: 4,
        autoStartBreak: false,
        autoStartPomodoro: false,
        soundEnabled: false,
      );
      final plan = TransitionPlanGenerator.generate(
        runningState: _runningState(startMs: 0, durationSeconds: 25 * 60),
        settings: settings,
        autoStartNextSession: true,
        planId: 'plan-enabled',
        planGeneration: 1,
        createdAtMs: 0,
        sourceAggregateRevision: 0,
      );

      expect(plan.soundEnabled, isFalse);
      expect(plan.segments.length, greaterThan(4));

      // Verify first cycle sequence and contiguous timestamps.
      expect(plan.segments[0].mode, TimerMode.pomodoro);
      expect(plan.segments[0].cycleCount, 0);
      expect(plan.segments[0].autoStartNext, isTrue);

      expect(plan.segments[1].mode, TimerMode.shortBreak);
      expect(plan.segments[1].cycleCount, 0);
      expect(plan.segments[1].durationSeconds, 5 * 60);
      expect(plan.segments[1].startMs, plan.segments[0].endMs);
      expect(plan.segments[1].autoStartNext, isTrue);

      expect(plan.segments[2].mode, TimerMode.pomodoro);
      expect(plan.segments[2].cycleCount, 1);
      expect(plan.segments[2].durationSeconds, 25 * 60);
      expect(plan.segments[2].startMs, plan.segments[1].endMs);
      expect(plan.segments[2].autoStartNext, isTrue);

      expect(plan.segments.last.autoStartNext, isFalse);
      expect(
        plan.terminalState.stopReason,
        TransitionPlanStopReason.planExhausted,
      );
      expect(TransitionPlan.validate(plan), isNull);
    });

    test('starting from running Break transitions back to Pomodoro and increments cycleCount once', () {
      const settings = Settings(
        pomodoroLength: 25,
        shortBreakLength: 5,
        longBreakLength: 15,
        longBreakInterval: 4,
      );
      final shortBreakPlan = TransitionPlanGenerator.generate(
        runningState: _runningState(
          mode: TimerMode.shortBreak,
          startMs: 5000,
          durationSeconds: 300,
          cycleCount: 2,
        ),
        settings: settings,
        autoStartNextSession: false,
        planId: 'from-short-break',
        planGeneration: 0,
        createdAtMs: 5000,
        sourceAggregateRevision: 3,
      );
      expect(shortBreakPlan.segments.single.mode, TimerMode.shortBreak);
      expect(shortBreakPlan.segments.single.cycleCount, 2);
      expect(shortBreakPlan.terminalState.mode, TimerMode.pomodoro);
      expect(shortBreakPlan.terminalState.cycleCount, 3);
      expect(shortBreakPlan.terminalState.remainingSeconds, 25 * 60);

      final longBreakPlan = TransitionPlanGenerator.generate(
        runningState: _runningState(
          mode: TimerMode.longBreak,
          startMs: 5000,
          durationSeconds: 900,
          cycleCount: 3,
        ),
        settings: settings,
        autoStartNextSession: false,
        planId: 'from-long-break',
        planGeneration: 2,
        createdAtMs: 5000,
        sourceAggregateRevision: 4,
      );
      expect(longBreakPlan.terminalState.mode, TimerMode.pomodoro);
      expect(longBreakPlan.terminalState.cycleCount, 4);
      expect(longBreakPlan.terminalState.remainingSeconds, 25 * 60);
    });

    test('selects Long Break at configured interval and handles longBreakInterval == 0', () {
      const interval2 = Settings(
        pomodoroLength: 25,
        shortBreakLength: 5,
        longBreakLength: 15,
        longBreakInterval: 2,
      );
      final plan2 = TransitionPlanGenerator.generate(
        runningState: _runningState(startMs: 0, cycleCount: 0),
        settings: interval2,
        autoStartNextSession: true,
        planId: 'interval-2',
        planGeneration: 1,
        createdAtMs: 0,
        sourceAggregateRevision: 1,
        maxSegments: 6,
      );

      expect(plan2.segments.map((s) => s.mode).toList(), [
        TimerMode.pomodoro, // cycle 0
        TimerMode.shortBreak, // cycle 0
        TimerMode.pomodoro, // cycle 1
        TimerMode.longBreak, // cycle 1 -> (1+1) % 2 == 0
        TimerMode.pomodoro, // cycle 2
        TimerMode.shortBreak, // cycle 2
      ]);
      expect(plan2.segments.map((s) => s.cycleCount).toList(), [
        0,
        0,
        1,
        1,
        2,
        2,
      ]);
      expect(plan2.terminalState.mode, TimerMode.pomodoro);
      expect(plan2.terminalState.cycleCount, 3);
      expect(plan2.terminalState.remainingSeconds, 25 * 60);

      // longBreakInterval == 0 must always select Short Break.
      const noLongBreak = Settings(
        pomodoroLength: 25,
        shortBreakLength: 5,
        longBreakLength: 15,
        longBreakInterval: 0,
      );
      final plan0 = TransitionPlanGenerator.generate(
        runningState: _runningState(startMs: 0, cycleCount: 3),
        settings: noLongBreak,
        autoStartNextSession: true,
        planId: 'interval-0',
        planGeneration: 1,
        createdAtMs: 0,
        sourceAggregateRevision: 1,
        maxSegments: 8,
      );
      expect(
        plan0.segments.any((s) => s.mode == TimerMode.longBreak),
        isFalse,
      );
      expect(plan0.segments[1].mode, TimerMode.shortBreak);
      expect(plan0.segments[3].mode, TimerMode.shortBreak);
      expect(plan0.segments[5].mode, TimerMode.shortBreak);
      expect(plan0.segments[7].mode, TimerMode.shortBreak);
    });
  });

  group('TransitionPlanGenerator horizon and segment-cap boundaries', () {
    test('stops before adding a segment that would exceed the 24-hour horizon', () {
      const settings = Settings(
        pomodoroLength: 25,
        shortBreakLength: 5,
        longBreakLength: 15,
        longBreakInterval: 4,
      );
      final startMs = 1000000;
      final plan = TransitionPlanGenerator.generate(
        runningState: _runningState(startMs: startMs, durationSeconds: 25 * 60),
        settings: settings,
        autoStartNextSession: true,
        planId: 'horizon-default',
        planGeneration: 1,
        createdAtMs: startMs,
        sourceAggregateRevision: 1,
      );

      // Each 4-Pomodoro block is (25+5)*3 + (25+15) = 130 min (8 segments).
      // 11 blocks = 1430 min (88 segments). Next Pomodoro (25 min) = 1455 > 1440.
      expect(plan.segments, hasLength(88));
      final spanMs = plan.segments.last.endMs - plan.segments.first.startMs;
      expect(spanMs, 1430 * 60000);
      expect(spanMs, lessThanOrEqualTo(TransitionPlan.maxHorizonMs));
      expect(plan.segments.last.mode, TimerMode.longBreak);
      expect(plan.segments.last.autoStartNext, isFalse);
      for (var i = 0; i < plan.segments.length - 1; i++) {
        expect(plan.segments[i].autoStartNext, isTrue);
        expect(plan.segments[i + 1].startMs, plan.segments[i].endMs);
      }
      expect(plan.terminalState.mode, TimerMode.pomodoro);
      expect(plan.terminalState.cycleCount, 44);
      expect(plan.terminalState.remainingSeconds, 25 * 60);
      expect(
        plan.terminalState.stopReason,
        TransitionPlanStopReason.planExhausted,
      );
    });

    test('includes final segment when plan hits the 24-hour horizon exactly', () {
      const settings = Settings(
        pomodoroLength: 60,
        shortBreakLength: 60,
        longBreakLength: 60,
        longBreakInterval: 4,
      );
      final startMs = 50000;
      final plan = TransitionPlanGenerator.generate(
        runningState: _runningState(startMs: startMs, durationSeconds: 60 * 60),
        settings: settings,
        autoStartNextSession: true,
        planId: 'horizon-exact',
        planGeneration: 3,
        createdAtMs: startMs,
        sourceAggregateRevision: 5,
      );

      expect(plan.segments, hasLength(24));
      expect(
        plan.segments.last.endMs - plan.segments.first.startMs,
        TransitionPlan.maxHorizonMs,
      );
      expect(plan.segments.last.autoStartNext, isFalse);
      expect(plan.terminalState.mode, TimerMode.pomodoro);
      expect(plan.terminalState.cycleCount, 12);
      expect(plan.terminalState.remainingSeconds, 60 * 60);
      expect(
        plan.terminalState.stopReason,
        TransitionPlanStopReason.planExhausted,
      );
    });

    test('stops at 128 segments before reaching the 24-hour horizon', () {
      const settings = Settings(
        pomodoroLength: 1,
        shortBreakLength: 1,
        longBreakLength: 1,
        longBreakInterval: 4,
      );
      final plan = TransitionPlanGenerator.generate(
        runningState: _runningState(startMs: 0, durationSeconds: 60),
        settings: settings,
        autoStartNextSession: true,
        planId: 'segment-cap',
        planGeneration: 1,
        createdAtMs: 0,
        sourceAggregateRevision: 2,
      );

      expect(plan.segments, hasLength(TransitionPlan.maxSegments));
      expect(
        plan.segments.last.endMs - plan.segments.first.startMs,
        128 * 60000,
      );
      expect(plan.segments.last.autoStartNext, isFalse);
      expect(plan.segments.last.mode, TimerMode.longBreak);
      expect(plan.segments.last.cycleCount, 63);
      expect(plan.terminalState.mode, TimerMode.pomodoro);
      expect(plan.terminalState.cycleCount, 64);
      expect(plan.terminalState.remainingSeconds, 60);
      expect(
        plan.terminalState.stopReason,
        TransitionPlanStopReason.planExhausted,
      );
    });

    test('rejects invalid generator inputs explicitly', () {
      const settings = Settings();
      expect(
        () => TransitionPlanGenerator.generate(
          runningState: TimerState.initial(),
          settings: settings,
          autoStartNextSession: false,
          planId: 'paused',
          planGeneration: 1,
          createdAtMs: 0,
          sourceAggregateRevision: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => TransitionPlanGenerator.generate(
          runningState: const TimerState(
            mode: TimerMode.pomodoro,
            remainingSeconds: 100,
            running: true,
            cycleCount: 0,
            startTimestampMs: 1000,
            endTimestampMs: 1500, // sub-second span
          ),
          settings: settings,
          autoStartNextSession: false,
          planId: 'subsecond',
          planGeneration: 1,
          createdAtMs: 1000,
          sourceAggregateRevision: 0,
        ),
        throwsArgumentError,
      );
      expect(
        () => TransitionPlanGenerator.generate(
          runningState: _runningState(durationSeconds: 90 * 60),
          settings: settings,
          autoStartNextSession: false,
          planId: 'over-horizon',
          planGeneration: 1,
          createdAtMs: 0,
          sourceAggregateRevision: 0,
          maxHorizonMs: 30 * 60000,
        ),
        throwsArgumentError,
      );
      expect(
        () => TransitionPlanGenerator.generate(
          runningState: _runningState(),
          settings: settings,
          autoStartNextSession: false,
          planId: '   ',
          planGeneration: 1,
          createdAtMs: 0,
          sourceAggregateRevision: 0,
        ),
        throwsArgumentError,
      );
    });

    test('rejects expired running sessions when firstEndMs <= createdAtMs', () {
      const settings = Settings();
      final running = _runningState(startMs: 1000, durationSeconds: 60);
      const firstEndMs = 1000 + 60 * 1000;

      // firstEndMs == createdAtMs
      expect(
        () => TransitionPlanGenerator.generate(
          runningState: running,
          settings: settings,
          autoStartNextSession: false,
          planId: 'expired-equal',
          planGeneration: 1,
          createdAtMs: firstEndMs,
          sourceAggregateRevision: 0,
        ),
        throwsArgumentError,
      );

      // firstEndMs < createdAtMs
      expect(
        () => TransitionPlanGenerator.generate(
          runningState: running,
          settings: settings,
          autoStartNextSession: true,
          planId: 'expired-past',
          planGeneration: 1,
          createdAtMs: firstEndMs + 1,
          sourceAggregateRevision: 0,
        ),
        throwsArgumentError,
      );
    });
  });

  group('TransitionPlan serialization, validation, and immutability', () {
    TransitionPlan buildValidTwoSegmentPlan() {
      return TransitionPlanGenerator.generate(
        runningState: _runningState(startMs: 1000, durationSeconds: 1500),
        settings: const Settings(
          pomodoroLength: 25,
          shortBreakLength: 5,
          longBreakLength: 15,
          longBreakInterval: 4,
          soundEnabled: true,
        ),
        autoStartNextSession: true,
        planId: 'roundtrip-1',
        planGeneration: 4,
        createdAtMs: 1000,
        sourceAggregateRevision: 9,
        maxSegments: 2,
      );
    }

    test('round-trips JSON with exact value equality', () {
      final original = buildValidTwoSegmentPlan();
      final decoded = jsonDecode(jsonEncode(original.toJson()));
      final restored = TransitionPlan.tryFromJson(decoded);

      expect(restored, isNotNull);
      expect(restored, original);
      expect(restored.hashCode, original.hashCode);
    });

    test('collections are unmodifiable and isolated from external mutation', () {
      final segment = TransitionSegment(
        segmentIndex: 0,
        segmentId: 'iso:0',
        mode: TimerMode.pomodoro,
        cycleCount: 0,
        startMs: 0,
        endMs: 1500000,
        durationSeconds: 1500,
        autoStartNext: false,
      );
      final source = <TransitionSegment>[segment];
      final plan = TransitionPlan(
        planId: 'iso',
        planGeneration: 1,
        createdAtMs: 0,
        sourceAggregateRevision: 1,
        soundEnabled: true,
        segments: source,
        terminalState: const TerminalPausedState(
          mode: TimerMode.shortBreak,
          cycleCount: 0,
          remainingSeconds: 300,
          stopReason: TransitionPlanStopReason.autoStartDisabled,
        ),
      );

      source.clear();
      expect(plan.segments, hasLength(1));
      expect(() => plan.segments.add(segment), throwsUnsupportedError);
      expect(() => plan.segments.clear(), throwsUnsupportedError);
    });

    test('rejects malformed JSON and invariant violations strictly', () {
      final base = buildValidTwoSegmentPlan().toJson();
      final seg0 = Map<String, dynamic>.from((base['segments'] as List)[0] as Map);
      final seg1 = Map<String, dynamic>.from((base['segments'] as List)[1] as Map);
      final terminal = Map<String, dynamic>.from(base['terminalState'] as Map);

      final invalidPayloads = <String, Object?>{
        'non-map': '[]',
        'unsupported schemaVersion': {...base, 'schemaVersion': 2},
        'missing schemaVersion': {...base}..remove('schemaVersion'),
        'double schemaVersion': {...base, 'schemaVersion': 1.0},
        'empty planId': {...base, 'planId': ''},
        'whitespace planId': {...base, 'planId': '   '},
        'negative planGeneration': {...base, 'planGeneration': -1},
        'negative createdAtMs': {...base, 'createdAtMs': -1},
        'negative sourceAggregateRevision': {
          ...base,
          'sourceAggregateRevision': -1,
        },
        'non-bool soundEnabled': {...base, 'soundEnabled': 'yes'},
        'empty segments': {...base, 'segments': const []},
        'invalid segment ordering': {
          ...base,
          'segments': [
            {...seg0, 'segmentIndex': 1},
            seg1,
          ],
        },
        'duplicate segmentId': {
          ...base,
          'segments': [
            seg0,
            {...seg1, 'segmentId': seg0['segmentId']},
          ],
        },
        'non-contiguous timestamp gap': {
          ...base,
          'segments': [
            seg0,
            {
              ...seg1,
              'startMs': (seg1['startMs'] as int) + 1000,
              'endMs': (seg1['endMs'] as int) + 1000,
            },
          ],
        },
        'non-contiguous timestamp overlap': {
          ...base,
          'segments': [
            seg0,
            {
              ...seg1,
              'startMs': (seg1['startMs'] as int) - 1000,
              'endMs': (seg1['endMs'] as int) - 1000,
            },
          ],
        },
        'duration/timestamp mismatch': {
          ...base,
          'segments': [
            {...seg0, 'durationSeconds': 1499},
            seg1,
          ],
        },
        'endMs <= startMs': {
          ...base,
          'segments': [
            {...seg0, 'endMs': seg0['startMs']},
            seg1,
          ],
        },
        'non-final autoStartNext false': {
          ...base,
          'segments': [
            {...seg0, 'autoStartNext': false},
            seg1,
          ],
        },
        'final autoStartNext true': {
          ...base,
          'segments': [
            seg0,
            {...seg1, 'autoStartNext': true},
          ],
        },
        'invalid segment mode': {
          ...base,
          'segments': [
            {...seg0, 'mode': 'focus'},
            seg1,
          ],
        },
        'pomodoro -> pomodoro transition': {
          ...base,
          'segments': [
            seg0,
            {...seg1, 'mode': 'pomodoro'},
          ],
        },
        'pomodoro -> break increments cycle': {
          ...base,
          'segments': [
            seg0,
            {...seg1, 'cycleCount': 1},
          ],
        },
        'invalid terminal stopReason': {
          ...base,
          'terminalState': {...terminal, 'stopReason': 'unknown'},
        },
        'terminal zero remainingSeconds': {
          ...base,
          'terminalState': {...terminal, 'remainingSeconds': 0},
        },
        'terminal bad cycleCount': {
          ...base,
          'terminalState': {...terminal, 'cycleCount': 0},
        },
        'terminal bad mode': {
          ...base,
          'terminalState': {...terminal, 'mode': 'shortBreak'},
        },
      };

      for (final entry in invalidPayloads.entries) {
        expect(
          TransitionPlan.tryFromJson(entry.value),
          isNull,
          reason: 'Expected tryFromJson to reject: ${entry.key}',
        );
      }
    });

    test('rejects multi-segment plan with autoStartDisabled stopReason', () {
      final validTwoSegmentPlan = buildValidTwoSegmentPlan();
      expect(TransitionPlan.validate(validTwoSegmentPlan), isNull);

      final invalidPlan = TransitionPlan(
        schemaVersion: validTwoSegmentPlan.schemaVersion,
        planId: validTwoSegmentPlan.planId,
        planGeneration: validTwoSegmentPlan.planGeneration,
        createdAtMs: validTwoSegmentPlan.createdAtMs,
        sourceAggregateRevision: validTwoSegmentPlan.sourceAggregateRevision,
        soundEnabled: validTwoSegmentPlan.soundEnabled,
        segments: validTwoSegmentPlan.segments,
        terminalState: TerminalPausedState(
          mode: validTwoSegmentPlan.terminalState.mode,
          cycleCount: validTwoSegmentPlan.terminalState.cycleCount,
          remainingSeconds: validTwoSegmentPlan.terminalState.remainingSeconds,
          stopReason: TransitionPlanStopReason.autoStartDisabled,
        ),
      );

      expect(invalidPlan.segments, hasLength(2));
      expect(TransitionPlan.validate(invalidPlan), isNotNull);
      expect(TransitionPlan.tryFromJson(invalidPlan.toJson()), isNull);
    });
  });
}
