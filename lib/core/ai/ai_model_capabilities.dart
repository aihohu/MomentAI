import 'ai_presets.dart';

enum AiModality { text, image, video, audio, vector }

enum AiModelTask {
  chat,
  imageGeneration,
  liveSpeech,
  fileSpeech,
  speechGeneration,
  embedding,
}

/// Only records explicit metadata. An absent profile is an unverified model.
class AiModelCapabilities {
  const AiModelCapabilities(this.task, this.inputs, this.outputs);
  final AiModelTask task;
  final Set<AiModality> inputs, outputs;
  static const text = AiModality.text,
      image = AiModality.image,
      video = AiModality.video,
      audio = AiModality.audio,
      vector = AiModality.vector;
  static const chat = AiModelCapabilities(AiModelTask.chat, {text}, {text});
  static const vision = AiModelCapabilities(
    AiModelTask.chat,
    {text, image},
    {text},
  );
  static const visionVideo = AiModelCapabilities(
    AiModelTask.chat,
    {text, image, video},
    {text},
  );
  static const multimodal = AiModelCapabilities(
    AiModelTask.chat,
    {text, image, video, audio},
    {text},
  );
  static const generateImage = AiModelCapabilities(
    AiModelTask.imageGeneration,
    {text, image},
    {image},
  );
  static const realtime = AiModelCapabilities(
    AiModelTask.liveSpeech,
    {audio},
    {text},
  );
  static const transcription = AiModelCapabilities(
    AiModelTask.fileSpeech,
    {audio},
    {text},
  );
  static const synthesis = AiModelCapabilities(
    AiModelTask.speechGeneration,
    {text},
    {audio},
  );
  static const embedding = AiModelCapabilities(
    AiModelTask.embedding,
    {text},
    {vector},
  );

  static AiModelCapabilities? official(
    String presetId,
    AiApiKind kind,
    String base,
    String model,
  ) {
    final preset = aiPreset(presetId);
    final normalized = base.trim().replaceAll(RegExp(r'/+$'), '');
    if (preset.baseUrl.isEmpty ||
        normalized != preset.baseUrl ||
        kind != preset.apiKind) {
      return null;
    }
    return switch ((presetId, model.trim())) {
      (
        'openai',
        'gpt-6.2-astra' ||
            'gpt-4.1' ||
            'gpt-4.1-mini' ||
            'gpt-4o' ||
            'gpt-4o-mini',
      ) =>
        vision,
      ('openai', 'gpt-image-2.5-sunburst' || 'gpt-image-1') => generateImage,
      ('openai', 'whisper-1' || 'gpt-4o-transcribe') => transcription,
      ('openai', 'tts-1' || 'tts-1-hd') => synthesis,
      ('openai', 'text-embedding-3-small' || 'text-embedding-3-large') =>
        embedding,
      ('dashscope', 'qwen4-max' || 'qwen3.7-plus' || 'qwen3.8-flash') =>
        visionVideo,
      ('deepseek', 'deepseek-v4-pro') => chat,
      ('deepseek', 'deepseek-flash') => vision,
      ('mistral', 'mistral-small-latest') => vision,
      ('gemini', 'gemini-2.5-flash' || 'gemini-2.5-pro') => multimodal,
      (
        'anthropic',
        'claude-fable-5-2' ||
            'claude-opus-5-5' ||
            'claude-sonnet-5-5' ||
            'claude-haiku-5-5' ||
            'claude-sonnet-4-5' ||
            'claude-opus-4-1-20250805',
      ) =>
        vision,
      _ => null,
    };
  }

  static AiModelCapabilities? fromNative(
    String presetId,
    Map data,
    String model,
  ) {
    if (presetId == 'ollama') {
      final flags = data['capabilities'];
      if (flags is! List) return null;
      if (flags.contains('completion')) {
        return AiModelCapabilities(
          AiModelTask.chat,
          {
            text,
            if (flags.contains('vision')) image,
            if (flags.contains('audio')) audio,
          },
          {text},
        );
      }
      return flags.contains('embedding') ? embedding : null;
    }
    final rows = data['models'];
    if (presetId != 'lm-studio' || rows is! List) return null;
    for (final row in rows.whereType<Map>()) {
      final loaded = row['loaded_instances'];
      if (row['key'] != model &&
          !(loaded is List &&
              loaded.whereType<Map>().any((r) => r['id'] == model))) {
        continue;
      }
      if (row['type'] == 'embedding') return embedding;
      final caps = row['capabilities'];
      if (row['type'] == 'llm' && caps is Map && caps['vision'] is bool) {
        return caps['vision'] == true ? vision : chat;
      }
    }
    return null;
  }
}

/// Bound to the exact connection that reported the metadata, including its API path.
class AiCapabilityEvidence {
  const AiCapabilityEvidence(
    this.preset,
    this.kind,
    this.base,
    this.model,
    this.value,
  );
  final String preset, base, model;
  final AiApiKind kind;
  final AiModelCapabilities value;

  bool matches(String p, AiApiKind k, String b, String m) =>
      preset == p &&
      kind == k &&
      base == b.trim().replaceAll(RegExp(r'/+$'), '') &&
      model == m.trim();

  Map<String, Object> toMap() => {
    'preset': preset,
    'protocol': kind.name,
    'base': base,
    'model': model,
    'task': value.task.name,
    'in': value.inputs.map((e) => e.name).toList(),
    'out': value.outputs.map((e) => e.name).toList(),
  };

  static AiCapabilityEvidence? read(Object? raw) {
    if (raw is! Map) return null;
    try {
      Set<AiModality> modes(Object? v) =>
          (v as List).map((e) => AiModality.values.byName(e as String)).toSet();
      final inputs = modes(raw['in']), outputs = modes(raw['out']);
      if (outputs.isEmpty) return null;
      return AiCapabilityEvidence(
        raw['preset'] as String,
        AiApiKind.values.byName(raw['protocol'] as String),
        raw['base'] as String,
        raw['model'] as String,
        AiModelCapabilities(
          AiModelTask.values.byName(raw['task'] as String),
          inputs,
          outputs,
        ),
      );
    } on ArgumentError {
      return null;
    } on TypeError {
      return null;
    }
  }
}
