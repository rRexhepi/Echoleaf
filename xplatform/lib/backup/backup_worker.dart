import 'dart:async';
import 'dart:isolate';

/// What a worker body can see: whether its run was cancelled, and a way to
/// report progress in bytes.
class BackupWorkerContext {
  BackupWorkerContext._(this._progressPort);

  final SendPort _progressPort;
  bool _cancelled = false;

  bool get cancelled => _cancelled;

  void progress(int bytes) => _progressPort.send(['progress', bytes]);

  /// Throws [BackupCancelled] when the run was cancelled.
  void throwIfCancelled() {
    if (_cancelled) throw const BackupCancelled();
  }
}

/// A backup or restore step stopped by the person (Cancel).
class BackupCancelled implements Exception {
  const BackupCancelled();

  @override
  String toString() => 'BackupCancelled';
}

/// An error raised inside a worker isolate, carried back by kind.
class BackupWorkerError implements Exception {
  const BackupWorkerError(this.kind, this.message);

  final String kind;
  final String message;

  @override
  String toString() => message;
}

/// Converts an error inside a worker to its transported kind. Workers throw
/// the backup's own exceptions, which say which kind they are.
typedef BackupErrorKind = String Function(Object error);

/// A running worker isolate whose result can be awaited and which can be
/// cancelled. Cancel is cooperative: the body checks
/// [BackupWorkerContext.cancelled] between chunks, closes its files and
/// throws [BackupCancelled], so no file handle outlives the run.
class BackupWorkerRun<T> {
  BackupWorkerRun._();

  final Completer<T> _result = Completer<T>();
  SendPort? _control;
  bool _cancelRequested = false;

  Future<T> get result => _result.future;

  void cancel() {
    if (_cancelRequested) return;
    _cancelRequested = true;
    _control?.send('cancel');
  }
}

/// Runs [body] in a new isolate. Messages: the isolate's control port first,
/// then progress, then the result or an error. [errorKind] names an error
/// thrown in the isolate so the caller can rebuild it.
BackupWorkerRun<T> startBackupWorker<T>(
  Future<T> Function(BackupWorkerContext context) body, {
  void Function(int bytes)? onProgress,
  BackupErrorKind? errorKind,
}) {
  final run = BackupWorkerRun<T>._();
  // One port for everything, so the exit notice (null) always arrives
  // after the isolate's last message.
  final port = ReceivePort();
  void finish() => port.close();

  port.listen((message) {
    if (message == null) {
      if (!run._result.isCompleted) {
        run._result.completeError(
          const BackupWorkerError('io', 'The backup stopped unexpectedly.'),
        );
      }
      finish();
      return;
    }
    if (message is! List || message.isEmpty) return;
    switch (message[0]) {
      case 'control':
        run._control = message[1] as SendPort;
        if (run._cancelRequested) run._control!.send('cancel');
      case 'progress':
        onProgress?.call(message[1] as int);
      case 'done':
        if (!run._result.isCompleted) run._result.complete(message[1] as T);
        finish();
      case 'error':
        final kind = message[1] as String;
        final text = message[2] as String;
        if (!run._result.isCompleted) {
          run._result.completeError(
            kind == 'cancelled'
                ? const BackupCancelled()
                : BackupWorkerError(kind, text),
          );
        }
        finish();
    }
  });
  Isolate.spawn<List<Object?>>(
    _workerEntry,
    [port.sendPort, body, errorKind ?? _ioKind],
    onExit: port.sendPort,
  ).catchError((Object error) {
    if (!run._result.isCompleted) {
      run._result.completeError(BackupWorkerError('io', '$error'));
    }
    finish();
    return Isolate.current;
  });
  return run;
}

String _ioKind(Object _) => 'io';

/// The worker isolate's entry point. A top-level function, so the message
/// carries only the body and the error namer, never the caller's state.
Future<void> _workerEntry(List<Object?> message) async {
  final main = message[0] as SendPort;
  final body = message[1] as Future<Object?> Function(BackupWorkerContext);
  final kindOf = message[2] as BackupErrorKind;
  final control = ReceivePort();
  final context = BackupWorkerContext._(main);
  control.listen((message) {
    if (message == 'cancel') context._cancelled = true;
  });
  main.send(['control', control.sendPort]);
  try {
    final value = await body(context);
    main.send(['done', value]);
  } on BackupCancelled {
    main.send(['error', 'cancelled', 'cancelled']);
  } catch (error) {
    main.send(['error', kindOf(error), '$error']);
  } finally {
    control.close();
  }
}
