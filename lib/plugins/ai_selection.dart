import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

Future<void> _copy(BuildContext context, String text) async {
  if (text.isEmpty) return;
  var message = '已复制';
  try {
    await Clipboard.setData(ClipboardData(text: text));
  } on PlatformException {
    message = '复制失败，请重试';
  } on MissingPluginException {
    message = '此设备暂不支持复制';
  }
  if (!context.mounted) return;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(message), duration: const Duration(seconds: 1)),
    );
}

/// Keep native drag selection and keyboard shortcuts in the message bubble.
class AiMessageText extends StatelessWidget {
  const AiMessageText(this.text, {super.key, required this.onSelectText});

  final String text;
  final VoidCallback onSelectText;

  @override
  Widget build(BuildContext context) => SelectableText(
    text,
    contextMenuBuilder: (_, editable) {
      final selection = editable.textEditingValue.selection;
      return AdaptiveTextSelectionToolbar.buttonItems(
        anchors: editable.contextMenuAnchors,
        buttonItems: [
          ContextMenuButtonItem(
            label: '复制整条',
            onPressed: () {
              editable.hideToolbar();
              _copy(context, text);
            },
          ),
          ContextMenuButtonItem(
            label: '选择文本',
            onPressed: () {
              editable.hideToolbar();
              onSelectText();
            },
          ),
          if (selection.isValid && !selection.isCollapsed)
            ContextMenuButtonItem(
              label: '复制所选',
              onPressed: () {
                editable.hideToolbar();
                _copy(context, selection.textInside(text));
              },
            ),
        ],
      );
    },
  );
}

/// Keep a stable selection even when the assistant reply scrolls off screen.
class AiSelectionReader extends StatefulWidget {
  const AiSelectionReader(this.text, {super.key});

  final String text;

  @override
  State<AiSelectionReader> createState() => _AiSelectionReaderState();
}

class _AiSelectionReaderState extends State<AiSelectionReader> {
  late final _controller = TextEditingController(text: widget.text);
  final _scroll = ScrollController();
  final _focus = FocusNode();
  int? _pointer;
  TextSelection? _initial;
  Offset? _dragPosition;
  Timer? _edgeTimer;

  @override
  void initState() {
    super.initState();
    // iOS selection handles live in the overlay, outside the field's hit path.
    GestureBinding.instance.pointerRouter.addGlobalRoute(_trackDrag);
  }

  void _stopScrolling() {
    _edgeTimer?.cancel();
    _edgeTimer = null;
  }

  void _trackDrag(PointerEvent event) {
    if (event is PointerDownEvent && _pointer == null) {
      if (event.buttons != kPrimaryButton ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      _pointer = event.pointer;
      _initial = _controller.selection;
      return;
    }
    if (event.pointer != _pointer) return;
    if (event is PointerUpEvent || event is PointerCancelEvent) {
      _pointer = null;
      _stopScrolling();
    } else if (event is PointerMoveEvent) {
      _dragPosition = event.position;
      final selection = _controller.selection;
      // An ordinary swipe on already selected text should only scroll.
      if (!_focus.hasFocus || selection.isCollapsed || selection == _initial) {
        return _stopScrolling();
      }
      _edgeTimer ??= Timer.periodic(const Duration(milliseconds: 32), _extend);
    }
  }

  void _extend(Timer timer) {
    final editor = _focus.context?.findAncestorStateOfType<EditableTextState>();
    if (!_focus.hasFocus ||
        editor == null ||
        !_scroll.hasClients ||
        ModalRoute.of(context)?.isCurrent != true ||
        _controller.selection.isCollapsed) {
      return _stopScrolling();
    }
    final render = editor.renderEditable;
    final local = render.globalToLocal(_dragPosition!);
    final height = render.size.height;
    const edge = 40.0;
    final distance = local.dy < edge
        ? local.dy - edge
        : local.dy - (height - edge);
    if (local.dy >= edge && local.dy <= height - edge) return _stopScrolling();
    final position = _scroll.position;
    final next = (position.pixels + distance.clamp(-edge, edge) * 0.55).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (next == position.pixels) return _stopScrolling();
    _scroll.jumpTo(next);
    final target = render.localToGlobal(
      Offset(local.dx, local.dy.clamp(0.0, height)),
    );
    final extent = render.getPositionForPoint(target);
    _controller.selection = _controller.selection.copyWith(
      extentOffset: extent.offset,
    );
  }

  @override
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_trackDrag);
    _stopScrolling();
    _focus.dispose();
    _scroll.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Dialog.fullscreen(
    child: ScaffoldMessenger(
      child: Scaffold(
        appBar: AppBar(
          leading: const CloseButton(),
          title: const Text('选择文本'),
          actions: [
            TextFieldTapRegion(
              child: ValueListenableBuilder<TextEditingValue>(
                valueListenable: _controller,
                builder: (context, value, _) {
                  final range = value.selection;
                  final selected = range.isValid && !range.isCollapsed;
                  return TextButton(
                    onPressed: () => _copy(
                      context,
                      selected ? range.textInside(value.text) : value.text,
                    ),
                    child: Text(selected ? '复制所选' : '复制全文'),
                  );
                },
              ),
            ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: TextField(
                key: const ValueKey('ai-selection-reader'),
                controller: _controller,
                focusNode: _focus,
                scrollController: _scroll,
                readOnly: true,
                expands: true,
                minLines: null,
                maxLines: null,
                textAlignVertical: TextAlignVertical.top,
                style: const TextStyle(fontSize: 17, height: 1.55),
                decoration: const InputDecoration(
                  isCollapsed: true,
                  contentPadding: EdgeInsets.all(16),
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
