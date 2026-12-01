import 'dart:async';

import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

enum VoiceSpeechStatus {
  idle,
  initializing,
  listening,
  completed,
  cancelled,
  timeout,
  permissionDenied,
  unavailable,
  error,
}

class VoiceSpeechState {
  const VoiceSpeechState({
    required this.status,
    this.partialText = '',
    this.finalText = '',
    this.message,
    this.isAvailable = true,
  });

  final VoiceSpeechStatus status;
  final String partialText;
  final String finalText;
  final String? message;
  final bool isAvailable;
}

/// Push-to-talk speech recognition wrapper around `package:speech_to_text`.
///
/// Does not perform always-listening background capture and never writes raw
/// audio recordings to storage.
class VoiceSpeechService {
  VoiceSpeechService({
    SpeechToText? speechToText,
    Future<bool> Function({
      void Function(String status)? onStatus,
      void Function(String errorMsg, bool permanent)? onError,
    })?
    initializeOverride,
    Future<bool> Function()? hasPermissionOverride,
    Future<void> Function({
      required void Function(String words, bool finalResult) onResult,
      required Duration listenFor,
      required Duration pauseFor,
      required String localeId,
    })?
    listenOverride,
    Future<void> Function()? stopOverride,
    Future<void> Function()? cancelOverride,
    String? localeIdOverride,
  }) : _speech = speechToText,
       _initializeOverride = initializeOverride,
       _hasPermissionOverride = hasPermissionOverride,
       _listenOverride = listenOverride,
       _stopOverride = stopOverride,
       _cancelOverride = cancelOverride,
       _localeIdOverride = localeIdOverride;

  SpeechToText? _speech;
  final Future<bool> Function({
    void Function(String status)? onStatus,
    void Function(String errorMsg, bool permanent)? onError,
  })?
  _initializeOverride;
  final Future<bool> Function()? _hasPermissionOverride;
  final Future<void> Function({
    required void Function(String words, bool finalResult) onResult,
    required Duration listenFor,
    required Duration pauseFor,
    required String localeId,
  })?
  _listenOverride;
  final Future<void> Function()? _stopOverride;
  final Future<void> Function()? _cancelOverride;
  final String? _localeIdOverride;

  Completer<VoiceSpeechState>? _activeSession;
  void Function(VoiceSpeechState state)? _activeOnUpdate;
  void Function(String status)? _statusHandler;
  void Function(String errorMsg, bool permanent)? _errorHandler;
  Timer? _safetyTimer;
  String _latestWords = '';
  bool _initialized = false;
  bool _available = false;
  bool _userCancelled = false;

  SpeechToText get _engine => _speech ??= SpeechToText();

  Future<bool> _checkPermission() async {
    if (_hasPermissionOverride != null) {
      return _hasPermissionOverride();
    }
    try {
      return await _engine.hasPermission;
    } catch (_) {
      return false;
    }
  }

  Future<VoiceSpeechState> startListening({
    required void Function(VoiceSpeechState state) onUpdate,
    Duration listenFor = const Duration(seconds: 8),
    Duration pauseFor = const Duration(milliseconds: 2500),
  }) async {
    await cancelListening();

    final completer = Completer<VoiceSpeechState>();
    _activeSession = completer;
    _activeOnUpdate = onUpdate;
    _latestWords = '';
    _userCancelled = false;

    void emit(VoiceSpeechState state) {
      _activeOnUpdate?.call(state);
    }

    void finish(VoiceSpeechState state) {
      _safetyTimer?.cancel();
      _safetyTimer = null;
      if (!completer.isCompleted) {
        completer.complete(state);
      }
      if (_activeSession == completer) {
        _activeSession = null;
        _activeOnUpdate = null;
      }
      emit(state);
    }

    _statusHandler = (String status) {
      final lower = status.toLowerCase();
      if (_userCancelled || completer.isCompleted) return;
      if (lower == 'done' || lower == 'notlistening') {
        final words = _latestWords.trim();
        if (words.isNotEmpty) {
          finish(
            VoiceSpeechState(
              status: VoiceSpeechStatus.completed,
              partialText: words,
              finalText: words,
            ),
          );
        } else if (lower == 'done') {
          finish(
            const VoiceSpeechState(
              status: VoiceSpeechStatus.timeout,
              message: 'No speech detected. Tap the microphone to retry.',
            ),
          );
        }
      }
    };

    _errorHandler = (String errorMsg, bool permanent) {
      if (_userCancelled || completer.isCompleted) return;
      final lower = errorMsg.toLowerCase();
      if (lower.contains('permission')) {
        finish(
          const VoiceSpeechState(
            status: VoiceSpeechStatus.permissionDenied,
            message:
                'Microphone permission is required for voice commands. Manual relay controls remain available.',
            isAvailable: false,
          ),
        );
        return;
      }
      if (lower.contains('timeout') || lower.contains('no_match')) {
        finish(
          const VoiceSpeechState(
            status: VoiceSpeechStatus.timeout,
            message: 'No speech detected. Tap the microphone to retry.',
          ),
        );
        return;
      }
      if (lower.contains('not_available') || lower.contains('unavailable')) {
        finish(
          const VoiceSpeechState(
            status: VoiceSpeechStatus.unavailable,
            message:
                'Speech recognition is unavailable on this device. Manual relay controls remain available.',
            isAvailable: false,
          ),
        );
        return;
      }
      finish(
        VoiceSpeechState(
          status: VoiceSpeechStatus.error,
          message:
              'Speech recognition error ($errorMsg). Tap retry or use manual controls.',
        ),
      );
    };

    emit(
      const VoiceSpeechState(
        status: VoiceSpeechStatus.initializing,
        message: 'Preparing microphone...',
      ),
    );

    if (!_initialized) {
      try {
        if (_initializeOverride != null) {
          _available = await _initializeOverride(
            onStatus: (s) => _statusHandler?.call(s),
            onError: (msg, perm) => _errorHandler?.call(msg, perm),
          );
        } else {
          _available = await _engine.initialize(
            onStatus: (s) => _statusHandler?.call(s),
            onError: (SpeechRecognitionError err) =>
                _errorHandler?.call(err.errorMsg, err.permanent),
          );
        }
        _initialized = _available;
      } catch (e) {
        _initialized = false;
        _available = false;
        final denied = !await _checkPermission();
        final errState = VoiceSpeechState(
          status: denied
              ? VoiceSpeechStatus.permissionDenied
              : VoiceSpeechStatus.unavailable,
          message: denied
              ? 'Microphone permission was denied. Enable it in Settings or use manual controls.'
              : 'Speech recognition service is unavailable on this device ($e).',
          isAvailable: false,
        );
        finish(errState);
        return completer.future;
      }
    }

    if (!_available) {
      final hasPerm = await _checkPermission();
      final failState = VoiceSpeechState(
        status: hasPerm
            ? VoiceSpeechStatus.unavailable
            : VoiceSpeechStatus.permissionDenied,
        message: hasPerm
            ? 'Speech recognition is unavailable on this device. Manual relay controls remain available.'
            : 'Microphone permission was denied. Enable microphone access or use manual controls.',
        isAvailable: false,
      );
      finish(failState);
      return completer.future;
    }

    emit(
      const VoiceSpeechState(
        status: VoiceSpeechStatus.listening,
        message: 'Listening for command...',
      ),
    );

    final locale = _localeIdOverride ?? 'en_US';
    try {
      if (_listenOverride != null) {
        await _listenOverride(
          onResult: (words, isFinal) {
            if (_userCancelled || completer.isCompleted) return;
            _latestWords = words;
            if (isFinal) {
              final clean = words.trim();
              if (clean.isEmpty) {
                finish(
                  const VoiceSpeechState(
                    status: VoiceSpeechStatus.timeout,
                    message: 'No speech detected. Tap the microphone to retry.',
                  ),
                );
              } else {
                finish(
                  VoiceSpeechState(
                    status: VoiceSpeechStatus.completed,
                    partialText: clean,
                    finalText: clean,
                  ),
                );
              }
            } else {
              emit(
                VoiceSpeechState(
                  status: VoiceSpeechStatus.listening,
                  partialText: words,
                  message: 'Listening for command...',
                ),
              );
            }
          },
          listenFor: listenFor,
          pauseFor: pauseFor,
          localeId: locale,
        );
      } else {
        await _engine.listen(
          onResult: (SpeechRecognitionResult res) {
            if (_userCancelled || completer.isCompleted) return;
            _latestWords = res.recognizedWords;
            if (res.finalResult) {
              final clean = res.recognizedWords.trim();
              if (clean.isEmpty) {
                finish(
                  const VoiceSpeechState(
                    status: VoiceSpeechStatus.timeout,
                    message: 'No speech detected. Tap the microphone to retry.',
                  ),
                );
              } else {
                finish(
                  VoiceSpeechState(
                    status: VoiceSpeechStatus.completed,
                    partialText: clean,
                    finalText: clean,
                  ),
                );
              }
            } else {
              emit(
                VoiceSpeechState(
                  status: VoiceSpeechStatus.listening,
                  partialText: res.recognizedWords,
                  message: 'Listening for command...',
                ),
              );
            }
          },
          listenOptions: SpeechListenOptions(
            listenFor: listenFor,
            pauseFor: pauseFor,
            localeId: locale,
            partialResults: true,
            cancelOnError: true,
            listenMode: ListenMode.confirmation,
          ),
        );
      }
    } catch (e) {
      finish(
        VoiceSpeechState(
          status: VoiceSpeechStatus.error,
          message: 'Could not start speech recognition: $e',
        ),
      );
    }

    // Safety net in case platform recognizer never emits finalResult or done.
    _safetyTimer?.cancel();
    _safetyTimer = Timer(listenFor + const Duration(seconds: 2), () {
      if (!completer.isCompleted && !_userCancelled) {
        final clean = _latestWords.trim();
        if (clean.isNotEmpty) {
          finish(
            VoiceSpeechState(
              status: VoiceSpeechStatus.completed,
              partialText: clean,
              finalText: clean,
            ),
          );
        } else {
          finish(
            const VoiceSpeechState(
              status: VoiceSpeechStatus.timeout,
              message: 'Listening timed out. Tap the microphone to retry.',
            ),
          );
        }
      }
    });

    return completer.future;
  }

  Future<void> stopListening() async {
    _safetyTimer?.cancel();
    _safetyTimer = null;
    try {
      if (_stopOverride != null) {
        await _stopOverride();
      } else if (_initialized) {
        await _engine.stop();
      }
    } catch (_) {
      // Safe no-op on teardown or uninitialized platform.
    }

    final completer = _activeSession;
    if (completer != null && !completer.isCompleted && !_userCancelled) {
      final clean = _latestWords.trim();
      final state = clean.isNotEmpty
          ? VoiceSpeechState(
              status: VoiceSpeechStatus.completed,
              partialText: clean,
              finalText: clean,
            )
          : const VoiceSpeechState(
              status: VoiceSpeechStatus.timeout,
              message: 'No speech detected. Tap the microphone to retry.',
            );
      completer.complete(state);
      _activeOnUpdate?.call(state);
      _activeSession = null;
      _activeOnUpdate = null;
    }
  }

  Future<void> cancelListening() async {
    _userCancelled = true;
    _safetyTimer?.cancel();
    _safetyTimer = null;
    try {
      if (_cancelOverride != null) {
        await _cancelOverride();
      } else if (_initialized) {
        await _engine.cancel();
      }
    } catch (_) {
      // Safe no-op on uninitialized engine.
    }

    final completer = _activeSession;
    if (completer != null && !completer.isCompleted) {
      const state = VoiceSpeechState(
        status: VoiceSpeechStatus.cancelled,
        message: 'Listening cancelled.',
      );
      completer.complete(state);
      _activeOnUpdate?.call(state);
      _activeSession = null;
      _activeOnUpdate = null;
    }
  }

  void dispose() {
    unawaited(cancelListening());
  }
}
