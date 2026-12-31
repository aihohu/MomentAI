import 'dart:io';

import 'package:momentai/l10n/app_localization.dart';

import 'ai_failure.dart';

enum AiApiKind { openAiCompatible, anthropic }

extension AiApiKindPresentation on AiApiKind {
  String get label => switch (this) {
    AiApiKind.openAiCompatible => 'OpenAI Compatible',
    AiApiKind.anthropic => 'Anthropic Messages',
  };
}

enum AiServiceAvailability { available, restricted, unknown }

class AiProviderPreset {
  const AiProviderPreset(
    this.id,
    this.nameZh,
    this.nameEn,
    this.baseUrl,
    this.docsUrl, {
    this.apiKind = AiApiKind.openAiCompatible,
    this.modelIds = const [],
    this.regionUrl,
    this.local = false,
    this.custom = false,
    this.supportsDiscovery = false,
    this.supportsSpeech = false,
  });
  final String id, nameZh, nameEn, baseUrl, docsUrl;
  final String? regionUrl;
  final AiApiKind apiKind;
  final List<String> modelIds;
  final bool local, custom, supportsDiscovery, supportsSpeech;
  bool get keyOptional => local;
}

// Bundled connection templates. A suggested ID is not an entitlement or a tested model.
const aiProviderPresets = <AiProviderPreset>[
  AiProviderPreset(
    'deepseek',
    'DeepSeek',
    'DeepSeek',
    'https://api.deepseek.com',
    'https://api-docs.deepseek.com/',
    modelIds: ['deepseek-flash', 'deepseek-v4-pro'],
    supportsDiscovery: true,
  ),
  AiProviderPreset(
    'dashscope',
    '阿里云百炼 DashScope',
    'Alibaba Cloud Model Studio',
    'https://dashscope.aliyuncs.com/compatible-mode/v1',
    'https://help.aliyun.com/zh/model-studio/compatibility-of-openai-with-dashscope',
    modelIds: ['qwen4-max'],
    supportsSpeech: true,
  ),
  AiProviderPreset(
    'kimi',
    'Kimi / 月之暗面',
    'Kimi / Moonshot AI',
    'https://api.moonshot.cn/v1',
    'https://platform.kimi.com/docs/get-api-key',
    modelIds: ['kimi-k3.1-pro'],
  ),
  AiProviderPreset(
    'bigmodel',
    '智谱 BigModel',
    'Zhipu / BigModel',
    'https://open.bigmodel.cn/api/paas/v4',
    'https://docs.bigmodel.cn/cn/guide/develop/openai/introduction',
  ),
  AiProviderPreset(
    'minimax',
    'MiniMax',
    'MiniMax',
    'https://api.minimax.cn/v1',
    'https://platform.minimax.cn/docs/api-reference/text-openai-api',
    modelIds: ['MiniMax-M3.1-Flash'],
  ),
  AiProviderPreset(
    'ark',
    '火山方舟',
    'Volcengine Ark',
    'https://ark.cn-beijing.volces.com/api/v3',
    'https://docs.volcengine.com/docs/ark/chat-api?lang=en',
    modelIds: ['doubao-seed-2-1-pro-260915'],
  ),
  AiProviderPreset(
    'qianfan',
    '百度千帆',
    'Baidu Qianfan',
    'https://qianfan.baidubce.com/v2',
    'https://cloud.baidu.com/doc/qianfan-api/s/wmwbl48n4',
  ),
  AiProviderPreset(
    'tokenhub',
    '腾讯混元 / TokenHub',
    'Tencent Hunyuan / TokenHub',
    'https://tokenhub.tencentmaas.com/v1',
    'https://cloud.tencent.com.cn/document/product/1823/130078',
    supportsDiscovery: true,
  ),
  AiProviderPreset(
    'siliconflow',
    '硅基流动',
    'SiliconFlow',
    'https://api.siliconflow.cn/v1',
    'https://docs.siliconflow.cn/docs/api/chat-completions-post',
  ),
  AiProviderPreset(
    'spark',
    '讯飞星火',
    'iFLYTEK Spark',
    'https://spark-api-open.xf-yun.com/agent/v1',
    'https://www.xfyun.cn/doc/spark/X2-Flash.html',
    modelIds: ['spark-x'],
  ),
  AiProviderPreset(
    'mimo',
    '小米 MiMo',
    'Xiaomi MiMo',
    'https://api.xiaomimimo.com/v1',
    'https://mimo.mi.com/docs/en-US/quick-start/summary/first-api-call',
  ),
  AiProviderPreset(
    'openai',
    'OpenAI',
    'OpenAI',
    'https://api.openai.com/v1',
    'https://developers.openai.com/api/reference/resources/models/methods/list',
    regionUrl: 'https://developers.openai.com/api/docs/supported-countries',
    supportsDiscovery: true,
  ),
  AiProviderPreset(
    'anthropic',
    'Anthropic / Claude',
    'Anthropic / Claude',
    'https://api.anthropic.com',
    'https://platform.claude.com/docs/en/api/overview',
    apiKind: AiApiKind.anthropic,
    regionUrl: 'https://www.anthropic.com/legal/supported-regions',
    supportsDiscovery: true,
  ),
  AiProviderPreset(
    'gemini',
    'Google Gemini',
    'Google Gemini',
    'https://generativelanguage.googleapis.com/v1beta/openai',
    'https://aistudio.google.com/docs/openai',
    regionUrl: 'https://aistudio.google.com/docs/available-regions',
    supportsDiscovery: true,
  ),
  AiProviderPreset(
    'xai',
    'xAI',
    'xAI',
    'https://api.x.ai/v1',
    'https://docs.grok.com/developers/model-capabilities/text/streaming',
  ),
  AiProviderPreset(
    'mistral',
    'Mistral',
    'Mistral',
    'https://api.mistral.ai/openai/v1',
    'https://docs.mistral.ai/inference/conversations/chat-completion',
    modelIds: ['mistral-small-latest'],
  ),
  AiProviderPreset(
    'cohere',
    'Cohere',
    'Cohere',
    'https://api.cohere.ai/compatibility/v1',
    'https://docs.cohere.com/docs/compatibility-api',
  ),
  AiProviderPreset(
    'openrouter',
    'OpenRouter',
    'OpenRouter',
    'https://openrouter.ai/api/v1',
    'https://openrouter.ai/docs/quickstart',
  ),
  AiProviderPreset(
    'groq',
    'Groq',
    'Groq',
    'https://api.groq.com/openai/v1',
    'https://console.groq.com/docs/openai',
  ),
  AiProviderPreset(
    'together',
    'Together AI',
    'Together AI',
    'https://api.together.ai/v1',
    'https://docs.together.ai/docs/inference/openai-compatibility',
  ),
  AiProviderPreset(
    'fireworks',
    'Fireworks AI',
    'Fireworks AI',
    'https://api.fireworks.ai/inference/v1',
    'https://docs.fireworks.ai/tools-sdks/openai-compatibility',
  ),
  AiProviderPreset(
    'huggingface',
    'Hugging Face',
    'Hugging Face',
    'https://router.huggingface.co/v1',
    'https://huggingface.co/docs/inference-providers/en/tasks/chat-completion',
  ),
  AiProviderPreset(
    'ollama',
    'Ollama',
    'Ollama',
    '',
    'https://docs.ollama.com/api/openai-compatibility',
    supportsDiscovery: true,
    local: true,
  ),
  AiProviderPreset(
    'lm-studio',
    'LM Studio',
    'LM Studio',
    '',
    'https://lmstudio.ai/docs/developer/openai-compat',
    supportsDiscovery: true,
    local: true,
  ),
  AiProviderPreset(
    'custom',
    '自定义服务',
    'Custom service',
    '',
    '',
    custom: true,
    supportsDiscovery: true,
  ),
];

AiProviderPreset aiPreset(String id) => aiProviderPresets.firstWhere(
  (s) => s.id == id,
  orElse: () => aiProviderPresets.last,
);

String inferAiPreset(String address) {
  final host = Uri.tryParse(
    address,
  )?.host.toLowerCase().replaceFirst(RegExp(r'\.$'), '');
  if (host == null || host.isEmpty) return 'custom';
  for (final preset in aiProviderPresets) {
    if (preset.baseUrl.isNotEmpty && Uri.parse(preset.baseUrl).host == host) {
      return preset.id;
    }
  }
  if (host.endsWith('.maas.aliyuncs.com') ||
      host == 'cn-hongkong.dashscope.aliyuncs.com' ||
      host == 'dashscope-intl.aliyuncs.com' ||
      host == 'dashscope-us.aliyuncs.com') {
    return 'dashscope';
  }
  return 'custom';
}

/// Only literal private IP addresses can use plaintext; never resolve a user
/// hostname to decide whether a credential or transcript may travel via HTTP.
bool isAiPrivateHost(String host) {
  final ip = InternetAddress.tryParse(host);
  if (ip == null) return false;
  final b = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv4) {
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168) ||
        ip.isLoopback;
  }
  return ip.isLoopback || (b[0] & 0xfe) == 0xfc;
}

String? aiAddressError(String address, String presetId) {
  final uri = Uri.tryParse(address);
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.authority.contains('@') ||
      uri.hasQuery ||
      uri.hasFragment ||
      address.length > 2048 ||
      address.contains(RegExp(r'[\s\x00-\x1f\x7f\\]')) ||
      uri.port < 1 ||
      uri.port > 65535) {
    return l10n.aiInvalidServiceAddress;
  }
  final preset = aiPreset(presetId);
  if (uri.scheme == 'https' ||
      (uri.scheme == 'http' &&
          (preset.local || preset.custom) &&
          isAiPrivateHost(uri.host))) {
    return null;
  }
  return l10n.aiInvalidServiceAddress;
}

/// Official endpoints decide availability when the user makes a request.
class AiRegionPolicy {
  const AiRegionPolicy({this.disabledPresetIds = const {}});
  final Set<String> disabledPresetIds;

  AiServiceAvailability availability(String presetId, {String? baseUrl}) {
    final ids = {presetId, if (baseUrl != null) inferAiPreset(baseUrl)};
    if (ids.any(disabledPresetIds.contains)) {
      return AiServiceAvailability.restricted;
    }
    if (!aiProviderPresets.any((preset) => preset.id == presetId)) {
      return AiServiceAvailability.unknown;
    }
    return AiServiceAvailability.available;
  }

  void check(String presetId, String baseUrl) {
    switch (availability(presetId, baseUrl: baseUrl)) {
      case AiServiceAvailability.available:
        return;
      case AiServiceAvailability.unknown:
        throw AiFailure(l10n.aiRegionUnconfirmed);
      case AiServiceAvailability.restricted:
        throw AiFailure(l10n.aiRegionRestricted);
    }
  }
}
