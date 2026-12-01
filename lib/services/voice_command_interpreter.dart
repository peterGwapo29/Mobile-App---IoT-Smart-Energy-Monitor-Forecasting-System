import '../models/gang_model.dart';
import '../models/household_device_model.dart';
import '../models/voice_command_models.dart';
import 'device_capability_resolver.dart';

/// Offline rule-based voice command interpreter.
///
/// Matches normalized English/Taglish command phrases strictly against the
/// household user's current gang labels (`GangConfig.customName`) and built-in
/// room aliases on relay-enabled gangs of a registered Switch device.
class VoiceCommandInterpreter {
  const VoiceCommandInterpreter._();

  static const List<Set<String>> _aliasGroups = <Set<String>>[
    <String>{'living room', 'sala', 'lounge'},
    <String>{'kitchen', 'kusina'},
    <String>{'outside', 'outdoor', 'outdoors', 'porch', 'labas'},
    <String>{'bedroom', 'kwarto', 'kuwarto'},
    <String>{'bathroom', 'comfort room', 'cr', 'banyo'},
  ];

  static const Set<String> _fillerWords = <String>{
    'turn',
    'switch',
    'switches',
    'power',
    'shut',
    'the',
    'my',
    'a',
    'an',
    'please',
    'light',
    'lights',
    'lamp',
    'lamps',
    'bulb',
    'bulbs',
    'gang',
    'gangs',
    'on',
    'off',
  };

  static const Set<String> _labelSuffixWords = <String>{
    'light',
    'lights',
    'lamp',
    'lamps',
    'switch',
    'switches',
  };

  static String normalizeText(String raw) {
    return raw
        .toLowerCase()
        .replaceAll(RegExp(r'[^a-z0-9\s]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static VoiceCommandInterpretation interpret({
    required String rawText,
    required RegisteredDeviceView device,
  }) {
    final normalized = normalizeText(rawText);
    if (normalized.isEmpty) {
      return VoiceCommandInterpretation(
        rawText: rawText,
        normalizedText: normalized,
        status: VoiceCommandParseStatus.emptyInput,
        errorMessage: 'No voice command detected. Please try again.',
      );
    }

    final words = normalized.split(' ');
    final hasTurnOnPhrase =
        normalized.contains('turn on') ||
        normalized.contains('switch on') ||
        normalized.contains('power on');
    final hasTurnOffPhrase =
        normalized.contains('turn off') ||
        normalized.contains('switch off') ||
        normalized.contains('power off') ||
        normalized.contains('shut off');

    final hasOnWord = words.contains('on') || words.contains('open');
    final hasOffWord = words.contains('off') || words.contains('close');

    final bool wantsOn = hasTurnOnPhrase || (hasOnWord && !hasTurnOffPhrase);
    final bool wantsOff = hasTurnOffPhrase || (hasOffWord && !hasTurnOnPhrase);

    if ((wantsOn && wantsOff) || (!wantsOn && !wantsOff)) {
      return VoiceCommandInterpretation(
        rawText: rawText,
        normalizedText: normalized,
        status: VoiceCommandParseStatus.invalidAction,
        errorMessage:
            'Could not determine ON or OFF action from "$rawText". Try "Turn on kitchen lights" or "Turn off all lights".',
      );
    }

    final action = wantsOn ? VoiceAction.on : VoiceAction.off;

    // Extract target words by removing action & generic light/filler words.
    final filteredWords = words.where((w) {
      if (_fillerWords.contains(w)) return false;
      if (action == VoiceAction.on && w == 'open') return false;
      if (action == VoiceAction.off && w == 'close') return false;
      return true;
    }).toList();
    final remainder = filteredWords.join(' ').trim();

    final eligibleGangs = device.gangs
        .where(
          (g) => DeviceCapabilityResolver.supportsRelayControl(
            device.deviceType,
            gangHasRelay: g.spec.hasRelay,
          ),
        )
        .toList();

    if (eligibleGangs.isEmpty) {
      return VoiceCommandInterpretation(
        rawText: rawText,
        normalizedText: normalized,
        status: VoiceCommandParseStatus.unknownTarget,
        action: action,
        errorMessage:
            'No relay-controlled switch gangs are available on ${device.displayName}.',
      );
    }

    if (remainder == 'all' ||
        remainder == 'everything' ||
        remainder == 'lahat') {
      return VoiceCommandInterpretation(
        rawText: rawText,
        normalizedText: normalized,
        status: VoiceCommandParseStatus.matchedAll,
        action: action,
        targets: eligibleGangs.map(targetFromResolvedGang).toList(),
      );
    }

    if (remainder.isEmpty) {
      return VoiceCommandInterpretation(
        rawText: rawText,
        normalizedText: normalized,
        status: VoiceCommandParseStatus.unknownTarget,
        action: action,
        errorMessage:
            'Please include which switch gang to turn ${action.label.toLowerCase()} (for example: "${eligibleGangs.first.displayName}").',
      );
    }

    final exactMatches = <ResolvedGang>[];
    final boundaryMatches = <ResolvedGang>[];

    for (final gang in eligibleGangs) {
      final terms = _candidateTermsForGang(gang);
      var matchedExact = false;
      var matchedBoundary = false;

      for (final term in terms) {
        if (remainder == term) {
          matchedExact = true;
          break;
        }
        final pattern = RegExp('(^|\\s)${RegExp.escape(term)}(\\s|\$)');
        if (pattern.hasMatch(remainder) || pattern.hasMatch(normalized)) {
          matchedBoundary = true;
        }
      }

      if (matchedExact) {
        exactMatches.add(gang);
      } else if (matchedBoundary) {
        boundaryMatches.add(gang);
      }
    }

    final resolved = exactMatches.isNotEmpty ? exactMatches : boundaryMatches;
    if (resolved.length > 1) {
      final candidateNames = resolved.map((g) => g.displayName).toList();
      return VoiceCommandInterpretation(
        rawText: rawText,
        normalizedText: normalized,
        status: VoiceCommandParseStatus.ambiguous,
        action: action,
        ambiguousCandidates: candidateNames,
        errorMessage:
            'Ambiguous command: matched multiple gangs (${candidateNames.join(', ')}). Please say the exact gang name.',
      );
    }

    if (resolved.isEmpty) {
      return VoiceCommandInterpretation(
        rawText: rawText,
        normalizedText: normalized,
        status: VoiceCommandParseStatus.unknownTarget,
        action: action,
        errorMessage:
            'Could not find a matching gang for "$remainder" on ${device.displayName}.',
      );
    }

    return VoiceCommandInterpretation(
      rawText: rawText,
      normalizedText: normalized,
      status: VoiceCommandParseStatus.matchedSingle,
      action: action,
      targets: <VoiceCommandTarget>[targetFromResolvedGang(resolved.first)],
    );
  }

  static Set<String> _candidateTermsForGang(ResolvedGang gang) {
    final terms = <String>{};
    final base = normalizeText(gang.displayName);
    if (base.isNotEmpty) {
      terms.add(base);
      final stripped = base
          .split(' ')
          .where((w) => !_labelSuffixWords.contains(w))
          .join(' ')
          .trim();
      if (stripped.isNotEmpty) {
        terms.add(stripped);
      }
    }

    for (final group in _aliasGroups) {
      final baseSnapshot = List<String>.from(terms);
      if (baseSnapshot.any(group.contains)) {
        terms.addAll(group);
      }
    }
    return terms;
  }
}
