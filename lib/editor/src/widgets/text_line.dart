import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:plume/document_model/document_model.dart';

import 'controller.dart';
import 'editable_text_line.dart';
import 'embed_proxy.dart';
import 'embed_registry.dart';
import 'keyboard_listener.dart';
import 'link.dart';
import 'rich_text_proxy.dart';
import 'theme.dart';

/// Line of text in Plume editor.
///
/// This widget allows to render non-editable line of rich text, but can be
/// wrapped with [EditableTextLine] which adds editing features.
class TextLine extends StatefulWidget {
  /// Line of text represented by this widget.
  final LineNode node;
  final bool readOnly;
  final PlumeController controller;
  final EmbedRegistry embedRegistry;
  final ValueChanged<String?>? onLaunchUrl;
  final LinkActionPicker linkActionPicker;
  final TextWidthBasis textWidthBasis;

  const TextLine({
    super.key,
    required this.node,
    required this.readOnly,
    required this.controller,
    required this.embedRegistry,
    required this.onLaunchUrl,
    required this.linkActionPicker,
    required this.textWidthBasis,
  });

  @override
  State<TextLine> createState() => _TextLineState();
}

class _TextLineState extends State<TextLine> {
  bool _metaOrControlPressed = false;

  UniqueKey _richTextKey = UniqueKey();

  final _linkRecognizers = <Node, GestureRecognizer>{};

  PlumePressedKeys? _pressedKeys;

  void _pressedKeysChanged() {
    final newValue = _pressedKeys!.metaPressed || _pressedKeys!.controlPressed;
    if (_metaOrControlPressed != newValue) {
      setState(() {
        _metaOrControlPressed = newValue;
        _richTextKey = UniqueKey();
      });
    }
  }

  bool get isDesktop => {
    TargetPlatform.macOS,
    TargetPlatform.linux,
    TargetPlatform.windows,
  }.contains(defaultTargetPlatform);

  bool get canLaunchLinks {
    if (widget.onLaunchUrl == null) return false;
    // In readOnly mode users can launch links by simply tapping (clicking) on them
    if (widget.readOnly) return true;

    // In editing mode it depends on the platform:

    // Desktop platforms (macos, linux, windows): only allow Meta(Control)+Click combinations
    if (isDesktop) {
      return _metaOrControlPressed;
    }
    // Mobile platforms (ios, android): always allow but we install a
    // long-press handler instead of a tap one. LongPress is followed by a
    // context menu with actions.
    return true;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // There are no pressed keys to track in display-only editors: their links
    // are launched by a simple tap (see [canLaunchLinks]).
    final pressedKeys = PlumePressedKeys.maybeOf(context);
    if (pressedKeys != _pressedKeys) {
      _pressedKeys?.removeListener(_pressedKeysChanged);
      _pressedKeys = pressedKeys;
      _pressedKeys?.addListener(_pressedKeysChanged);
    }
  }

  @override
  void didUpdateWidget(covariant TextLine oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.readOnly != widget.readOnly) {
      _richTextKey = UniqueKey();
      _linkRecognizers.forEach((key, value) {
        value.dispose();
      });
      _linkRecognizers.clear();
    }
  }

  @override
  void dispose() {
    _pressedKeys?.removeListener(_pressedKeysChanged);
    _linkRecognizers.forEach((key, value) => value.dispose());
    _linkRecognizers.clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    assert(debugCheckHasMediaQuery(context));
    if (widget.node.hasBlockEmbed) {
      final embed = widget.node.children.single as EmbedNode;
      final blocEmbed = widget.embedRegistry.blockEmbed(embed.value);
      return EmbedProxy(child: blocEmbed.build(context, embed.value.data));
    }
    final theme = PlumeTheme.of(context)!;
    final text = buildText(context, widget.node, theme);
    final textAlign = getTextAlign(widget.node);
    // We don't want to force strut height when the line contains inline
    // embeds: an embed taller than the strut would otherwise overflow its
    // line and overlap the surrounding content.
    final hasOnlySpanEmbed = widget.node.hasOnlySpanEmbed;
    final themeStrutStyle = theme.strutStyle?.inheritFromTextStyle(text.style);
    final strutStyle = themeStrutStyle != null
        ? (hasOnlySpanEmbed
              ? themeStrutStyle.merge(const StrutStyle(forceStrutHeight: false))
              : themeStrutStyle)
        : StrutStyle.fromTextStyle(
            text.style!,
            forceStrutHeight: !hasOnlySpanEmbed,
          );
    final textScaler = MediaQuery.textScalerOf(context);
    return RichTextProxy(
      textStyle: text.style!,
      textAlign: textAlign,
      strutStyle: strutStyle,
      locale: Localizations.maybeLocaleOf(context),
      textScaler: textScaler,
      child: RichText(
        key: _richTextKey,
        text: text,
        textAlign: textAlign,
        strutStyle: strutStyle,
        textWidthBasis: widget.textWidthBasis,
        textScaler: textScaler,
      ),
    );
  }

  TextAlign getTextAlign(LineNode node) {
    final alignment = node.style.get(Attribute.alignment);
    if (alignment == Attribute.center) {
      return TextAlign.center;
    } else if (alignment == Attribute.right) {
      return TextAlign.right;
    } else if (alignment == Attribute.justify) {
      return TextAlign.justify;
    }
    return TextAlign.left;
  }

  TextSpan buildText(
    BuildContext context,
    LineNode node,
    PlumeThemeData theme,
  ) {
    final children = node.children
        .map((node) => _segmentToTextSpan(node, theme))
        .toList(growable: false);
    return TextSpan(
      style: _getParagraphTextStyle(node.style, theme),
      children: children,
    );
  }

  InlineSpan _segmentToTextSpan(Node segment, PlumeThemeData theme) {
    if (segment is EmbedNode) {
      final spanEmbed = widget.embedRegistry.spanEmbed(segment.value);
      return WidgetSpan(
        child: EmbedProxy(child: spanEmbed.build(context, segment.value.data)),
        alignment: spanEmbed.alignment,
        baseline: spanEmbed.baseline,
        style: spanEmbed.style,
      );
    }
    final text = segment as TextNode;
    final attrs = text.style;
    final isLink = attrs.contains(Attribute.link);
    return TextSpan(
      text: text.value,
      style: _getInlineTextStyle(attrs, widget.node.style, theme),
      recognizer: isLink && canLaunchLinks ? _getRecognizer(segment) : null,
      mouseCursor: isLink && canLaunchLinks ? SystemMouseCursors.click : null,
    );
  }

  GestureRecognizer _getRecognizer(Node segment) {
    if (_linkRecognizers.containsKey(segment)) {
      return _linkRecognizers[segment]!;
    }

    if (isDesktop || widget.readOnly) {
      _linkRecognizers[segment] = TapGestureRecognizer()
        ..onTap = () => _tapLink(segment);
    } else {
      _linkRecognizers[segment] = LongPressGestureRecognizer()
        ..onLongPress = () => _longPressLink(segment);
    }
    return _linkRecognizers[segment]!;
  }

  void _tapLink(Node segment) {
    final link = (segment as StyledNode).style.get(Attribute.link)!.value;
    widget.onLaunchUrl!(link);
  }

  void _longPressLink(Node segment) async {
    final link = (segment as StyledNode).style.get(Attribute.link)!.value!;
    final action = await widget.linkActionPicker(segment);
    switch (action) {
      case LinkMenuAction.launch:
        widget.onLaunchUrl!(link);
        break;
      case LinkMenuAction.copy:
        // ignore: unawaited_futures
        Clipboard.setData(ClipboardData(text: link));
        break;
      case LinkMenuAction.remove:
        final range = _getLinkRange(segment);
        widget.controller.formatText(
          range.start,
          range.end - range.start,
          Attribute.link.unset,
        );
        break;
      case LinkMenuAction.none:
        break;
    }
  }

  TextRange _getLinkRange(Node segment) {
    int start = segment.documentOffset;
    int length = segment.length;
    var prev = segment.previous as StyledNode?;
    final linkAttr = (segment as StyledNode).style.get(Attribute.link)!;
    while (prev != null) {
      if (prev.style.containsSame(linkAttr)) {
        start = prev.documentOffset;
        length += prev.length;
        prev = prev.previous as StyledNode?;
      } else {
        break;
      }
    }

    var next = segment.next as StyledNode?;
    while (next != null) {
      if (next.style.containsSame(linkAttr)) {
        length += next.length;
        next = next.next as StyledNode?;
      } else {
        break;
      }
    }
    return TextRange(start: start, end: start + length);
  }

  TextStyle _getParagraphTextStyle(Style style, PlumeThemeData theme) {
    var textStyle = const TextStyle();
    final heading = widget.node.style.get(Attribute.heading);
    if (heading == Attribute.heading.level1) {
      textStyle = textStyle.merge(theme.heading1.style);
    } else if (heading == Attribute.heading.level2) {
      textStyle = textStyle.merge(theme.heading2.style);
    } else if (heading == Attribute.heading.level3) {
      textStyle = textStyle.merge(theme.heading3.style);
    } else if (heading == Attribute.heading.level4) {
      textStyle = textStyle.merge(theme.heading4.style);
    } else if (heading == Attribute.heading.level5) {
      textStyle = textStyle.merge(theme.heading5.style);
    } else if (heading == Attribute.heading.level6) {
      textStyle = textStyle.merge(theme.heading6.style);
    } else {
      textStyle = textStyle.merge(theme.paragraph.style);
    }

    final block = style.get(Attribute.block);
    if (block == Attribute.block.quote) {
      textStyle = textStyle.merge(theme.quote.style);
    } else if (block == Attribute.block.code) {
      textStyle = textStyle.merge(theme.code.style);
    } else if (block != null) {
      // lists
      textStyle = textStyle.merge(theme.lists.style);
    }

    return textStyle;
  }

  TextStyle _getInlineTextStyle(
    Style nodeStyle,
    Style lineStyle,
    PlumeThemeData theme,
  ) {
    var result = const TextStyle();
    if (nodeStyle.containsSame(Attribute.bold)) {
      result = _mergeTextStyleWithDecoration(result, theme.bold);
    }
    if (nodeStyle.containsSame(Attribute.italic)) {
      result = _mergeTextStyleWithDecoration(result, theme.italic);
    }
    if (nodeStyle.contains(Attribute.link)) {
      result = _mergeTextStyleWithDecoration(result, theme.link);
    }
    if (nodeStyle.contains(Attribute.underline)) {
      result = _mergeTextStyleWithDecoration(result, theme.underline);
    }
    if (nodeStyle.contains(Attribute.strikethrough)) {
      result = _mergeTextStyleWithDecoration(result, theme.strikethrough);
    }
    if (nodeStyle.contains(Attribute.inlineCode)) {
      result = _mergeTextStyleWithDecoration(
        result,
        theme.inlineCode.styleFor(lineStyle),
      );
    }
    if (nodeStyle.contains(Attribute.foregroundColor)) {
      final foregroundColor = nodeStyle.get(Attribute.foregroundColor)!;
      if (foregroundColor != Attribute.foregroundColor.unset) {
        result = result.copyWith(color: Color(foregroundColor.value!));
      }
    }
    return result;
  }

  TextStyle _mergeTextStyleWithDecoration(TextStyle a, TextStyle? b) {
    var decorations = <TextDecoration>[];
    if (a.decoration != null) {
      decorations.add(a.decoration!);
    }
    if (b?.decoration != null) {
      decorations.add(b!.decoration!);
    }
    return a.merge(b).apply(decoration: TextDecoration.combine(decorations));
  }
}
