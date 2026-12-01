import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/household_device_model.dart';
import '../models/voice_command_models.dart';
import '../providers/device_provider.dart';
import '../services/voice_speech_service.dart';

/// Push-to-talk voice command modal bottom sheet for a registered Switch device.
class VoiceCommandSheet extends StatefulWidget {
  const VoiceCommandSheet({
    super.key,
    required this.deviceId,
    required this.speechService,
  });

  final String deviceId;
  final VoiceSpeechService speechService;

  @override
  State<VoiceCommandSheet> createState() => _VoiceCommandSheetState();
}

class _VoiceCommandSheetState extends State<VoiceCommandSheet> {
  VoiceSpeechState _speechState = const VoiceSpeechState(
    status: VoiceSpeechStatus.idle,
  );
  bool _processing = false;
  VoiceCommandExecutionSummary? _summary;

  @override
  void dispose() {
    unawaited(widget.speechService.cancelListening());
    super.dispose();
  }

  Future<void> _startPushToTalk() async {
    if (_processing) return;
    setState(() {
      _summary = null;
      _speechState = const VoiceSpeechState(
        status: VoiceSpeechStatus.initializing,
        message: 'Preparing microphone...',
      );
    });

    final finalSpeech = await widget.speechService.startListening(
      onUpdate: (state) {
        if (!mounted) return;
        setState(() {
          _speechState = state;
        });
      },
    );

    if (!mounted) return;
    setState(() => _speechState = finalSpeech);

    if (finalSpeech.status != VoiceSpeechStatus.completed ||
        finalSpeech.finalText.trim().isEmpty) {
      return;
    }

    setState(() => _processing = true);
    final summary = await context.read<DeviceProvider>().executeVoiceCommand(
      deviceId: widget.deviceId,
      recognizedText: finalSpeech.finalText.trim(),
    );

    if (!mounted) return;
    setState(() {
      _processing = false;
      _summary = summary;
    });
  }

  Future<void> _stopListening() async {
    await widget.speechService.stopListening();
  }

  @override
  Widget build(BuildContext context) {
    final provider = context.watch<DeviceProvider>();
    final RegisteredDeviceView? view = provider.deviceById(widget.deviceId);

    if (view == null || !view.isVoiceControlEnabled) {
      return SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Voice commands are unavailable for this device.',
                textAlign: TextAlign.center,
              ),
              const SizedBox(height: 12),
              FilledButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Close'),
              ),
            ],
          ),
        ),
      );
    }

    final isListening =
        _speechState.status == VoiceSpeechStatus.listening ||
        _speechState.status == VoiceSpeechStatus.initializing;
    final recognizedDisplay = _speechState.finalText.isNotEmpty
        ? _speechState.finalText
        : _speechState.partialText;

    final Color bannerColor;
    final Color bannerBorder;
    if (_speechState.status == VoiceSpeechStatus.permissionDenied ||
        _speechState.status == VoiceSpeechStatus.unavailable ||
        _speechState.status == VoiceSpeechStatus.error ||
        (_summary?.hasError == true)) {
      bannerColor = Colors.red.shade50;
      bannerBorder = Colors.red.shade200;
    } else if (_summary?.isPartialFailure == true ||
        _speechState.status == VoiceSpeechStatus.timeout) {
      bannerColor = Colors.amber.shade50;
      bannerBorder = Colors.amber.shade300;
    } else if (_summary != null) {
      bannerColor = Colors.teal.shade50;
      bannerBorder = Colors.teal.shade200;
    } else {
      bannerColor = Colors.grey.shade100;
      bannerBorder = Colors.grey.shade300;
    }

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          16 + MediaQuery.of(context).viewInsets.bottom,
        ),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          'Voice Control',
                          style: Theme.of(context).textTheme.titleLarge,
                        ),
                        Text(
                          view.displayName,
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: Colors.grey.shade700),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.close),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Text(
                'Available switch targets:',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 4,
                children: view.gangs
                    .map(
                      (g) => Chip(
                        label: Text(g.displayName),
                        visualDensity: VisualDensity.compact,
                      ),
                    )
                    .toList(),
              ),
              const SizedBox(height: 16),
              Center(
                child: Column(
                  children: [
                    FilledButton.icon(
                      key: const ValueKey('voice_ptt_button'),
                      style: FilledButton.styleFrom(
                        backgroundColor: isListening
                            ? Colors.red.shade600
                            : const Color(0xFF1D9E75),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 24,
                          vertical: 14,
                        ),
                      ),
                      onPressed: _processing
                          ? null
                          : (isListening ? _stopListening : _startPushToTalk),
                      icon: Icon(
                        isListening ? Icons.stop_circle_outlined : Icons.mic,
                      ),
                      label: Text(
                        isListening
                            ? 'Stop Listening'
                            : (_processing
                                  ? 'Processing Command...'
                                  : 'Tap to Speak Command'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (isListening)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 8),
                          Text(
                            _speechState.message ?? 'Listening...',
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      )
                    else if (_processing)
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          const SizedBox(width: 8),
                          const Text('Executing switch command...'),
                        ],
                      ),
                  ],
                ),
              ),
              if (recognizedDisplay.isNotEmpty) ...[
                const SizedBox(height: 14),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: Colors.grey.shade50,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.grey.shade300),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Recognized command:',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      const SizedBox(height: 4),
                      Text(
                        '"$recognizedDisplay"',
                        style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
              if (_summary != null) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: bannerColor,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: bannerBorder),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Interpreted action:',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      const SizedBox(height: 2),
                      Text(
                        _summary!.interpretation.summaryLabel,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      const SizedBox(height: 8),
                      Text(
                        'Execution:',
                        style: Theme.of(context).textTheme.labelSmall,
                      ),
                      const SizedBox(height: 2),
                      Text(_summary!.statusMessage),
                      if (_summary!.results.length > 1) ...[
                        const SizedBox(height: 6),
                        for (final r in _summary!.results)
                          Text(
                            '• ${r.message}',
                            style: const TextStyle(fontSize: 12),
                          ),
                      ],
                    ],
                  ),
                ),
              ] else if (!isListening &&
                  !_processing &&
                  _speechState.message != null &&
                  _speechState.status != VoiceSpeechStatus.idle) ...[
                const SizedBox(height: 10),
                Container(
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: bannerColor,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: bannerBorder),
                  ),
                  child: Text(_speechState.message!),
                ),
              ],
              if (!isListening &&
                  !_processing &&
                  (_summary != null ||
                      _speechState.status == VoiceSpeechStatus.error ||
                      _speechState.status == VoiceSpeechStatus.timeout ||
                      _speechState.status == VoiceSpeechStatus.cancelled)) ...[
                const SizedBox(height: 10),
                OutlinedButton.icon(
                  key: const ValueKey('voice_retry_button'),
                  onPressed: _startPushToTalk,
                  icon: const Icon(Icons.refresh),
                  label: const Text('Retry Voice Command'),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
