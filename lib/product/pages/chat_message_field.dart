part of 'ai_hub_page.dart';

class _ChatMessageField extends StatefulWidget {
  const _ChatMessageField({
    required this.input,
    required this.compact,
    required this.readOnly,
    required this.active,
    required this.conversation,
    required this.onEdit,
    required this.onError,
  });

  final TextEditingController input;
  final bool compact, readOnly, active;
  final String? conversation;
  final ValueChanged<String> onEdit, onError;

  @override
  State<_ChatMessageField> createState() => _ChatMessageFieldState();
}

class _ChatMessageFieldState extends State<_ChatMessageField>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel('org.hohu.momentai/chat_dictation');
  static int _sequence = 0;
  final _focus = FocusNode();
  bool _available = false, _finishing = false;
  bool _cancelOnRelease = false;
  String? _hold;
  Future<void>? _starting;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkAvailability();
  }

  Future<void> _checkAvailability() async {
    if (kIsWeb ||
        (defaultTargetPlatform != TargetPlatform.iOS &&
            defaultTargetPlatform != TargetPlatform.android)) {
      return;
    }
    try {
      final available = await _channel.invokeMethod<bool>('available') ?? false;
      if (mounted) setState(() => _available = available);
    } on MissingPluginException {
      // Platforms without on-device dictation retain normal text entry.
    } on PlatformException {
      // A keyboard can still be used if the native speech service is absent.
    }
  }

  @override
  void didUpdateWidget(_ChatMessageField oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active || oldWidget.conversation != widget.conversation) {
      _cancel();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (ModalRoute.isCurrentOf(context) == false) _cancel();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _cancel();
      if (mounted) setState(() {});
    }
  }

  Future<void> _cancelNative(String id) async {
    try {
      await _channel.invokeMethod<void>('cancel', {'id': id});
    } on PlatformException {
      // The OS may already have torn down the audio session.
    } on MissingPluginException {
      // The engine can detach during shutdown.
    }
  }

  void _cancel() {
    final id = _hold;
    _hold = null;
    _starting = null;
    _finishing = false;
    if (id != null) unawaited(_cancelNative(id));
  }

  void _fail(String id, String code) {
    if (!mounted || _hold != id) return;
    setState(() {
      _hold = null;
      _finishing = false;
    });
    final strings = context.strings;
    if (code == 'cancelled' || code == 'empty') return;
    widget.onError(switch (code) {
      'permission' => strings.chatVoicePermission,
      'permission_ready' => strings.chatVoiceReady,
      'busy' => strings.chatVoiceBusy,
      'unavailable' => strings.chatVoiceUnavailable,
      _ => strings.chatVoiceFailed,
    });
  }

  Future<void> _start() async {
    if (_hold != null || !widget.active || widget.input.text.isNotEmpty) return;
    final id = (++_sequence).toString();
    setState(() {
      _hold = id;
      _cancelOnRelease = false;
    });
    _focus.unfocus();
    try {
      final locale = Localizations.localeOf(context);
      final starting = _channel.invokeMethod<void>('start', {
        'id': id,
        'locale': locale.languageCode == 'zh' ? 'zh-CN' : 'en-US',
      });
      _starting = starting;
      await starting;
    } on PlatformException catch (e) {
      _fail(id, e.code);
    } on MissingPluginException {
      _fail(id, 'unavailable');
    } finally {
      if (_hold == id) _starting = null;
    }
  }

  Future<void> _finish({bool discard = false}) async {
    final id = _hold;
    if (id == null || _finishing) return;
    setState(() => _finishing = true);
    try {
      // An OS permission prompt may outlast the press. Native start returns
      // permission_ready (without opening the mic) after first-time approval.
      await _starting;
      if (!mounted || _hold != id) return;
      if (discard) {
        setState(_cancel);
        return;
      }
      final text =
          (await _channel.invokeMethod<String>('finish', {'id': id}))?.trim() ??
          '';
      if (!mounted || _hold != id) return;
      if (text.isEmpty) {
        _fail(id, 'empty');
        return;
      }
      setState(() {
        _hold = null;
        _finishing = false;
      });
      if (!widget.active ||
          widget.input.text.isNotEmpty ||
          ModalRoute.isCurrentOf(context) == false) {
        return;
      }
      widget.input.value = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
      );
      widget.onEdit(text);
    } on PlatformException catch (e) {
      _fail(id, e.code);
    } on MissingPluginException {
      _fail(id, 'unavailable');
    }
  }

  @override
  void dispose() {
    _cancel();
    WidgetsBinding.instance.removeObserver(this);
    _focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final strings = context.strings;
    final voice =
        _available &&
        widget.active &&
        widget.input.text.isEmpty &&
        !widget.readOnly &&
        !MediaQuery.accessibleNavigationOf(context);
    final hint = !voice
        ? strings.aiHubMessage
        : _finishing
        ? strings.chatVoiceFinishing
        : _hold != null
        ? (_cancelOnRelease
              ? strings.chatVoiceCancel
              : strings.chatVoiceRelease)
        : strings.chatVoiceHint;
    final holding = _hold != null && !_finishing;
    final feedbackColor = _cancelOnRelease
        ? context.productColors.error
        : context.productColors.onPrimaryContainer;
    final fieldBorder = holding
        ? OutlineInputBorder(
            borderRadius: BorderRadius.circular(ProductMetrics.controlRadius),
            borderSide: BorderSide.none,
          )
        : InputBorder.none;
    return Listener(
      onPointerCancel: (_) {
        if (_hold == null) return;
        if (_starting != null) {
          unawaited(_finish(discard: true));
        } else {
          setState(_cancel);
        }
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        onTap: voice
            ? () {
                _focus.requestFocus();
                SystemChannels.textInput.invokeMethod<void>('TextInput.show');
              }
            : null,
        onLongPressStart: voice ? (_) => _start() : null,
        onLongPressMoveUpdate: voice
            ? (details) {
                if (_hold == null || _finishing) return;
                final cancel =
                    details.offsetFromOrigin.dy <= -ProductMetrics.touchTarget;
                if (cancel != _cancelOnRelease) {
                  setState(() => _cancelOnRelease = cancel);
                }
              }
            : null,
        onLongPressEnd: voice
            ? (_) {
                if (_cancelOnRelease) {
                  setState(_cancel);
                } else {
                  unawaited(_finish());
                }
              }
            : null,
        child: IgnorePointer(
          ignoring: voice,
          child: TextField(
            key: const Key('ai-hub-input'),
            controller: widget.input,
            focusNode: _focus,
            minLines: 1,
            maxLines: widget.compact ? 2 : 5,
            readOnly: widget.readOnly,
            onChanged: widget.onEdit,
            onTapOutside: (_) => _focus.unfocus(),
            keyboardType: TextInputType.multiline,
            textInputAction: TextInputAction.newline,
            decoration: InputDecoration(
              constraints: const BoxConstraints(minHeight: 48),
              hintText: hint,
              hintMaxLines: holding ? 2 : 1,
              prefixIcon: holding
                  ? Icon(
                      _cancelOnRelease
                          ? Icons.close_rounded
                          : Icons.graphic_eq_rounded,
                      size: ProductMetrics.icon,
                      color: feedbackColor,
                    )
                  : null,
              prefixIconConstraints: const BoxConstraints(minWidth: 32),
              hintStyle: holding ? TextStyle(color: feedbackColor) : null,
              filled: holding,
              fillColor: _cancelOnRelease
                  ? context.productColors.errorContainer
                  : context.productColors.primaryContainer,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(
                horizontal: 12,
                vertical: 12,
              ),
              border: fieldBorder,
              enabledBorder: fieldBorder,
              focusedBorder: fieldBorder,
            ),
          ),
        ),
      ),
    );
  }
}
