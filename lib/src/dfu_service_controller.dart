import 'dart:async';

import 'model/dfu_event.dart';
import 'model/dfu_result.dart';
import 'model/dfu_state.dart';

/// Controls an active Nordic DFU session started by `DfuServiceInitiator.start`.
///
/// Mirrors the pause/resume/abort controls of the official Nordic Android and
/// iOS DFU controllers while adding idiomatic Dart [events] and [done] APIs.
class DfuServiceController {
  /// Creates an internal [DfuServiceController].
  ///
  /// Application code obtains instances via `DfuServiceInitiator.start()`.
  DfuServiceController.internal({
    required Stream<DfuEvent> events,
    required Future<DfuResult> done,
    required void Function() onPause,
    required void Function() onResume,
    required void Function() onAbort,
    required bool Function() readIsPaused,
    required bool Function() readIsAborted,
    required DfuState Function() readCurrentState,
  })  : _events = events,
        _done = done,
        _onPause = onPause,
        _onResume = onResume,
        _onAbort = onAbort,
        _readIsPaused = readIsPaused,
        _readIsAborted = readIsAborted,
        _readCurrentState = readCurrentState;

  final Stream<DfuEvent> _events;
  final Future<DfuResult> _done;
  final void Function() _onPause;
  final void Function() _onResume;
  final void Function() _onAbort;
  final bool Function() _readIsPaused;
  final bool Function() _readIsAborted;
  final DfuState Function() _readCurrentState;

  /// Broadcast stream of [DfuEvent]s emitted throughout the DFU session.
  Stream<DfuEvent> get events => _events;

  /// Future that completes with the terminal [DfuResult] once the session ends.
  ///
  /// This future never throws; errors are reported inside [DfuResult.error].
  Future<DfuResult> get done => _done;

  /// Whether packet transmission is currently paused.
  bool get isPaused => _readIsPaused();

  /// Whether [abort] has been requested for this session.
  bool get isAborted => _readIsAborted();

  /// Latest [DfuState] reached by this DFU session.
  DfuState get currentState => _readCurrentState();

  /// Temporarily pauses firmware packet transmission.
  ///
  /// Has no effect if the session is already paused, aborted, or finished.
  void pause() {
    _onPause();
  }

  /// Resumes firmware packet transmission after [pause].
  void resume() {
    _onResume();
  }

  /// Requests cancellation of the active DFU session.
  ///
  /// If the session is currently paused, it unblocks immediately and transitions
  /// to [DfuState.aborted].
  void abort() {
    _onAbort();
  }
}
