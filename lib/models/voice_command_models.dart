import 'gang_model.dart';

enum VoiceAction {
  on,
  off;

  bool get desiredState => this == VoiceAction.on;
  String get label => this == VoiceAction.on ? 'ON' : 'OFF';
}

enum VoiceCommandParseStatus {
  matchedSingle,
  matchedAll,
  emptyInput,
  invalidAction,
  unknownTarget,
  ambiguous,
}

class VoiceCommandTarget {
  const VoiceCommandTarget({
    required this.gangId,
    required this.gangNumber,
    required this.label,
  });

  final String gangId;
  final int gangNumber;
  final String label;
}

class VoiceCommandInterpretation {
  const VoiceCommandInterpretation({
    required this.rawText,
    required this.normalizedText,
    required this.status,
    this.action,
    this.targets = const <VoiceCommandTarget>[],
    this.ambiguousCandidates = const <String>[],
    this.errorMessage,
  });

  final String rawText;
  final String normalizedText;
  final VoiceCommandParseStatus status;
  final VoiceAction? action;
  final List<VoiceCommandTarget> targets;
  final List<String> ambiguousCandidates;
  final String? errorMessage;

  bool get isExecutable =>
      (status == VoiceCommandParseStatus.matchedSingle ||
          status == VoiceCommandParseStatus.matchedAll) &&
      action != null &&
      targets.isNotEmpty;

  String get summaryLabel {
    if (!isExecutable || action == null) {
      return errorMessage ?? 'Unrecognized command';
    }
    if (status == VoiceCommandParseStatus.matchedAll) {
      return 'All Lights — ${action!.label}';
    }
    return '${targets.first.label} — ${action!.label}';
  }
}

enum VoiceExecutionOutcome {
  accepted,
  queuedOffline,
  hardwareConfirmed,
  failed,
  rejected,
}

class VoiceGangExecutionResult {
  const VoiceGangExecutionResult({
    required this.deviceId,
    required this.gangId,
    required this.gangNumber,
    required this.gangLabel,
    required this.desiredState,
    required this.outcome,
    required this.message,
  });

  final String deviceId;
  final String gangId;
  final int gangNumber;
  final String gangLabel;
  final bool desiredState;
  final VoiceExecutionOutcome outcome;
  final String message;

  bool get isSuccess =>
      outcome == VoiceExecutionOutcome.accepted ||
      outcome == VoiceExecutionOutcome.queuedOffline ||
      outcome == VoiceExecutionOutcome.hardwareConfirmed;
}

class VoiceCommandExecutionSummary {
  const VoiceCommandExecutionSummary({
    required this.recognizedText,
    required this.interpretation,
    required this.results,
    required this.statusMessage,
    this.voiceCommandLogId,
    this.hasError = false,
    this.isPartialFailure = false,
  });

  final String recognizedText;
  final VoiceCommandInterpretation interpretation;
  final List<VoiceGangExecutionResult> results;
  final String statusMessage;
  final int? voiceCommandLogId;
  final bool hasError;
  final bool isPartialFailure;

  bool get allSucceeded =>
      !hasError && results.isNotEmpty && results.every((r) => r.isSuccess);
}

/// Sanitized SQLite + Firebase record corresponding to `VOICE_COMMAND_LOGS`.
/// Raw audio is NEVER stored; any accidental token/credential patterns are redacted.
class VoiceCommandLogEntry {
  const VoiceCommandLogEntry({
    this.id,
    required this.userId,
    required this.deviceId,
    required this.recognizedText,
    this.interpretedAction,
    required this.processingStatus,
    required this.createdAt,
  });

  final int? id;
  final String userId;
  final String deviceId;
  final String recognizedText;
  final String? interpretedAction;
  final String processingStatus;
  final int createdAt;

  static String redactSensitive(String raw) {
    var out = raw.trim();
    out = out.replaceAll(
      RegExp(r'scalevision://claim[^\s]*', caseSensitive: false),
      '[REDACTED_QR]',
    );
    out = out.replaceAll(RegExp(r'([?&]t=)[^&\s]+'), r'$1[REDACTED]');
    return out;
  }

  Map<String, Object?> toDbMap() => <String, Object?>{
    'user_id': userId,
    'device_id': deviceId,
    'recognized_text': redactSensitive(recognizedText),
    'interpreted_action': interpretedAction,
    'processing_status': processingStatus,
    'created_at': createdAt,
  };

  Map<String, dynamic> toRtdbMap() => <String, dynamic>{
    if (id != null) 'id': id,
    'user_id': userId,
    'device_id': deviceId,
    'recognized_text': redactSensitive(recognizedText),
    if (interpretedAction != null) 'interpreted_action': interpretedAction,
    'processing_status': processingStatus,
    'created_at': createdAt,
  };

  factory VoiceCommandLogEntry.fromDbMap(Map<String, Object?> map) {
    return VoiceCommandLogEntry(
      id: (map['id'] as num?)?.toInt(),
      userId: (map['user_id'] ?? '').toString(),
      deviceId: (map['device_id'] ?? '').toString(),
      recognizedText: (map['recognized_text'] ?? '').toString(),
      interpretedAction: map['interpreted_action']?.toString(),
      processingStatus: (map['processing_status'] ?? '').toString(),
      createdAt: ((map['created_at'] as num?) ?? 0).toInt(),
    );
  }
}

/// SQLite + Firebase record corresponding to `CONTROL_LOGS`.
class ControlLogEntry {
  const ControlLogEntry({
    this.id,
    required this.deviceId,
    required this.outletGangId,
    required this.userId,
    this.voiceCommandId,
    required this.command,
    required this.commandSource,
    required this.executionStatus,
    required this.executedAt,
  });

  final int? id;
  final String deviceId;
  final String outletGangId;
  final String userId;
  final int? voiceCommandId;
  final String command;
  final String commandSource;
  final String executionStatus;
  final int executedAt;

  Map<String, Object?> toDbMap() => <String, Object?>{
    'device_id': deviceId,
    'outlet_gang_id': outletGangId,
    'user_id': userId,
    'voice_command_id': voiceCommandId,
    'command': command,
    'command_source': commandSource,
    'execution_status': executionStatus,
    'executed_at': executedAt,
  };

  Map<String, dynamic> toRtdbMap() => <String, dynamic>{
    if (id != null) 'id': id,
    'device_id': deviceId,
    'outlet_gang_id': outletGangId,
    'user_id': userId,
    if (voiceCommandId != null) 'voice_command_id': voiceCommandId,
    'command': command,
    'command_source': commandSource,
    'execution_status': executionStatus,
    'executed_at': executedAt,
  };

  factory ControlLogEntry.fromDbMap(Map<String, Object?> map) {
    return ControlLogEntry(
      id: (map['id'] as num?)?.toInt(),
      deviceId: (map['device_id'] ?? '').toString(),
      outletGangId: (map['outlet_gang_id'] ?? '').toString(),
      userId: (map['user_id'] ?? '').toString(),
      voiceCommandId: (map['voice_command_id'] as num?)?.toInt(),
      command: (map['command'] ?? '').toString(),
      commandSource: (map['command_source'] ?? '').toString(),
      executionStatus: (map['execution_status'] ?? '').toString(),
      executedAt: ((map['executed_at'] as num?) ?? 0).toInt(),
    );
  }
}

/// Maps physical [GangSpec] and household [GangConfig] to voice-matchable targets.
VoiceCommandTarget targetFromResolvedGang(ResolvedGang gang) =>
    VoiceCommandTarget(
      gangId: gang.gangId,
      gangNumber: gang.gangNumber,
      label: gang.displayName,
    );
