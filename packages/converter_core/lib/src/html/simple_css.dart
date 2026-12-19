import 'package:html/dom.dart' as dom;

/// 轻量 CSS 选择器与层叠实现。
///
/// 支持：
/// - 选择器列表（逗号分隔）；
/// - 组合器：后代（空格）、子元素 `>`、相邻兄弟 `+`、通用兄弟 `~`；
/// - 复合选择器：类型、`#id`、`.class`、`[attr]` 与 `=`/`~=`/`|=`/`^=`/`$=`/`*=`；
/// - 伪类：`:first-child`、`:last-child`、`:only-child`、`:nth-child()`、
///   `:first-of-type`、`:last-of-type`、`:only-of-type`、`:nth-of-type()`、
///   `:nth-last-child()`、`:nth-last-of-type()`、`:not()`、`:root`、`:empty`。
///
/// 伪元素（`::before`/`::after`）、状态类伪类（`:hover` 等）与 `@supports`
/// 等无法静态求值的规则会被忽略，避免误判样式。
class SimpleCss {
  SimpleCss._(this._rules);

  final List<_CssRule> _rules;

  factory SimpleCss.parse(String css) {
    final rules = <_CssRule>[];
    _parseInto(_stripComments(css), rules);
    return SimpleCss._(rules);
  }

  static final SimpleCss empty = SimpleCss._(const []);

  /// 计算元素最终的内联样式声明（按优先级与出现顺序层叠，inline style 最后覆盖）。
  Map<String, String> declarationsFor(dom.Element element) {
    final matched = <(_CssRule, int)>[];
    for (var i = 0; i < _rules.length; i++) {
      if (_rules[i].selector.matches(element)) matched.add((_rules[i], i));
    }
    matched.sort((a, b) {
      final bySpecificity =
          a.$1.selector.specificity.compareTo(b.$1.selector.specificity);
      if (bySpecificity != 0) return bySpecificity;
      return a.$2.compareTo(b.$2);
    });
    final merged = <String, String>{};
    for (final entry in matched) {
      merged.addAll(entry.$1.declarations);
    }
    final inline = element.attributes['style'];
    if (inline != null && inline.trim().isNotEmpty) {
      merged.addAll(parseDeclarations(inline));
    }
    return merged;
  }

  static Map<String, String> parseDeclarations(String text) {
    final result = <String, String>{};
    for (final part in _splitDeclarations(text)) {
      final colon = part.indexOf(':');
      if (colon <= 0) continue;
      final name = part.substring(0, colon).trim().toLowerCase();
      final value = part
          .substring(colon + 1)
          .replaceAll(RegExp(r'\s*!important\s*$', caseSensitive: false), '')
          .trim();
      if (name.isEmpty || value.isEmpty) continue;
      result[name] = value;
    }
    return result;
  }

  static void _parseInto(String css, List<_CssRule> rules) {
    var index = 0;
    while (index < css.length) {
      final brace = css.indexOf('{', index);
      if (brace < 0) break;
      final prelude = css.substring(index, brace).trim();
      var depth = 0;
      var cursor = brace;
      while (cursor < css.length) {
        if (css[cursor] == '{') {
          depth++;
        } else if (css[cursor] == '}') {
          depth--;
          if (depth == 0) break;
        }
        cursor++;
      }
      if (cursor >= css.length) break;
      final body = css.substring(brace + 1, cursor);
      final lower = prelude.toLowerCase();
      if (lower.startsWith('@media') || lower.startsWith('@supports')) {
        // 忽略条件判断，保留其中的规则，尽量还原作者的排版意图。
        _parseInto(body, rules);
      } else if (prelude.isNotEmpty && !prelude.startsWith('@')) {
        final declarations = parseDeclarations(body);
        if (declarations.isEmpty) {
          index = cursor + 1;
          continue;
        }
        for (final selector in _splitSelectors(prelude)) {
          final parsed = _ComplexSelector.parse(selector.trim());
          if (parsed != null) rules.add(_CssRule(parsed, declarations));
        }
      }
      index = cursor + 1;
    }
  }

  static Iterable<String> _splitSelectors(String text) {
    final parts = <String>[];
    final buffer = StringBuffer();
    var depth = 0;
    String? quote;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        buffer.write(char);
        if (char == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
        buffer.write(char);
        continue;
      }
      if (char == '(' || char == '[') depth++;
      if (char == ')' || char == ']') depth = depth > 0 ? depth - 1 : 0;
      if (char == ',' && depth == 0) {
        parts.add(buffer.toString());
        buffer.clear();
        continue;
      }
      buffer.write(char);
    }
    if (buffer.toString().trim().isNotEmpty) parts.add(buffer.toString());
    return parts;
  }

  static Iterable<String> _splitDeclarations(String text) {
    final parts = <String>[];
    final buffer = StringBuffer();
    var depth = 0;
    String? quote;
    for (var i = 0; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        buffer.write(char);
        if (char == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
        buffer.write(char);
        continue;
      }
      if (char == '(') depth++;
      if (char == ')') depth = depth > 0 ? depth - 1 : 0;
      if (char == ';' && depth == 0) {
        parts.add(buffer.toString());
        buffer.clear();
        continue;
      }
      buffer.write(char);
    }
    if (buffer.toString().trim().isNotEmpty) parts.add(buffer.toString());
    return parts;
  }

  static String _stripComments(String css) =>
      css.replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '');
}

class _CssRule {
  _CssRule(this.selector, this.declarations);

  final _ComplexSelector selector;
  final Map<String, String> declarations;
}

/// 优先级三元组：id / 类·属性·伪类 / 类型。
class _Specificity implements Comparable<_Specificity> {
  const _Specificity(this.ids, this.classes, this.types);

  final int ids;
  final int classes;
  final int types;

  static const zero = _Specificity(0, 0, 0);

  int get value => ids * 10000 + classes * 100 + types;

  _Specificity operator +(_Specificity other) => _Specificity(
        ids + other.ids,
        classes + other.classes,
        types + other.types,
      );

  @override
  int compareTo(_Specificity other) => value.compareTo(other.value);
}

enum _Combinator { descendant, child, adjacent, sibling }

class _ComplexSelector {
  _ComplexSelector(this.parts, this.combinators) : specificity = _sum(parts);

  /// 从左到右的复合选择器。
  final List<_CompoundSelector> parts;

  /// combinators[i] 连接 parts[i] 与 parts[i + 1]。
  final List<_Combinator> combinators;

  final _Specificity specificity;

  static _Specificity _sum(List<_CompoundSelector> parts) =>
      parts.fold(_Specificity.zero, (total, part) => total + part.specificity);

  static _ComplexSelector? parse(String selector) {
    if (selector.isEmpty) return null;
    final parts = <_CompoundSelector>[];
    final combinators = <_Combinator>[];
    _Combinator? pending;
    var index = 0;
    while (index < selector.length) {
      final char = selector[index];
      if (_isWhitespace(char)) {
        index++;
        continue;
      }
      final combinator = switch (char) {
        '>' => _Combinator.child,
        '+' => _Combinator.adjacent,
        '~' => _Combinator.sibling,
        _ => null,
      };
      if (combinator != null) {
        if (parts.isEmpty || pending != null) return null;
        pending = combinator;
        index++;
        continue;
      }
      final parsed = _CompoundSelector.parse(selector, index);
      if (parsed == null) return null;
      if (parts.isNotEmpty) {
        combinators.add(pending ?? _Combinator.descendant);
      }
      parts.add(parsed.selector);
      index = parsed.next;
      pending = null;
    }
    if (parts.isEmpty || pending != null) return null;
    return _ComplexSelector(parts, combinators);
  }

  bool matches(dom.Element element) => _matchAt(element, parts.length - 1);

  bool _matchAt(dom.Element element, int index) {
    if (!parts[index].matches(element)) return false;
    if (index == 0) return true;
    switch (combinators[index - 1]) {
      case _Combinator.child:
        final parent = element.parent;
        return parent is dom.Element && _matchAt(parent, index - 1);
      case _Combinator.descendant:
        var node = element.parent;
        while (node != null) {
          if (_matchAt(node, index - 1)) return true;
          node = node.parent;
        }
        return false;
      case _Combinator.adjacent:
        final previous = _previousElement(element);
        return previous != null && _matchAt(previous, index - 1);
      case _Combinator.sibling:
        for (final sibling in _previousElements(element)) {
          if (_matchAt(sibling, index - 1)) return true;
        }
        return false;
    }
  }

  static dom.Element? _previousElement(dom.Element element) {
    final parent = element.parent;
    if (parent == null) return null;
    dom.Element? previous;
    for (final node in parent.nodes) {
      if (identical(node, element)) return previous;
      if (node is dom.Element) previous = node;
    }
    return null;
  }

  static Iterable<dom.Element> _previousElements(dom.Element element) sync* {
    final parent = element.parent;
    if (parent == null) return;
    final elements = parent.children;
    final index = elements.indexOf(element);
    if (index <= 0) return;
    for (var i = index - 1; i >= 0; i--) {
      yield elements[i];
    }
  }
}

class _CompoundSelector {
  _CompoundSelector({
    this.tag,
    this.id,
    List<String>? classes,
    List<_AttributeSelector>? attributes,
    List<_PseudoClass>? pseudos,
    _Specificity? specificity,
  })  : classes = classes ?? const [],
        attributes = attributes ?? const [],
        pseudos = pseudos ?? const [],
        specificity = specificity ??
            _Specificity(
              id == null ? 0 : 1,
              (classes?.length ?? 0) +
                  (attributes?.length ?? 0) +
                  (pseudos?.length ?? 0),
              tag == null ? 0 : 1,
            );

  final String? tag;
  final String? id;
  final List<String> classes;
  final List<_AttributeSelector> attributes;
  final List<_PseudoClass> pseudos;
  final _Specificity specificity;

  bool matches(dom.Element element) {
    if (tag != null && element.localName?.toLowerCase() != tag) return false;
    if (id != null && element.id != id) return false;
    for (final name in classes) {
      if (!element.classes.contains(name)) return false;
    }
    for (final attribute in attributes) {
      if (!attribute.matches(element)) return false;
    }
    for (final pseudo in pseudos) {
      if (!pseudo.matches(element)) return false;
    }
    return true;
  }

  static _ParsedCompound? parse(String text, int start) {
    var index = start;
    String? tag;
    String? id;
    final classes = <String>[];
    final attributes = <_AttributeSelector>[];
    final pseudos = <_PseudoClass>[];
    var any = false;

    // 类型或通配符，可有 `ns|` 前缀。
    if (index < text.length && (text[index] == '*' || _isNameStart(text[index]))) {
      if (text[index] == '*') {
        index++;
        any = true;
      } else {
        final name = _readName(text, index);
        index = name.next;
        if (index < text.length && text[index] == '|') {
          index++;
          if (index < text.length && text[index] == '*') {
            index++;
          } else {
            final local = _readName(text, index);
            index = local.next;
            tag = local.value.toLowerCase();
          }
        } else {
          tag = name.value.toLowerCase();
        }
        any = true;
      }
    }

    while (index < text.length) {
      final char = text[index];
      if (_isWhitespace(char) || char == '>' || char == '+' || char == '~') break;
      if (char == '.') {
        final name = _readName(text, index + 1);
        if (name.value.isEmpty) return null;
        classes.add(name.value);
        index = name.next;
        any = true;
        continue;
      }
      if (char == '#') {
        final name = _readName(text, index + 1);
        if (name.value.isEmpty) return null;
        id = name.value;
        index = name.next;
        any = true;
        continue;
      }
      if (char == '[') {
        final end = _findClosing(text, index, '[', ']');
        if (end < 0) return null;
        final attribute = _AttributeSelector.parse(text.substring(index + 1, end));
        if (attribute == null) return null;
        attributes.add(attribute);
        index = end + 1;
        any = true;
        continue;
      }
      if (char == ':') {
        if (index + 1 < text.length && text[index + 1] == ':') return null;
        final pseudo = _PseudoClass.parse(text, index + 1);
        if (pseudo == null) return null;
        pseudos.add(pseudo.selector);
        index = pseudo.next;
        any = true;
        continue;
      }
      return null;
    }

    if (!any) return null;
    var specificity = _Specificity(
      id == null ? 0 : 1,
      classes.length + attributes.length,
      tag == null ? 0 : 1,
    );
    for (final pseudo in pseudos) {
      specificity = specificity + pseudo.specificity;
    }
    return _ParsedCompound(
      _CompoundSelector(
        tag: tag,
        id: id,
        classes: classes,
        attributes: attributes,
        pseudos: pseudos,
        specificity: specificity,
      ),
      index,
    );
  }

  static ({String value, int next}) _readName(String text, int start) {
    var index = start;
    while (index < text.length && _isNameChar(text[index])) {
      index++;
    }
    return (value: text.substring(start, index), next: index);
  }

  static int _findClosing(String text, int start, String open, String close) {
    var depth = 0;
    String? quote;
    for (var i = start; i < text.length; i++) {
      final char = text[i];
      if (quote != null) {
        if (char == quote) quote = null;
        continue;
      }
      if (char == '"' || char == "'") {
        quote = char;
        continue;
      }
      if (char == open) depth++;
      if (char == close) {
        depth--;
        if (depth == 0) return i;
      }
    }
    return -1;
  }
}

class _ParsedCompound {
  _ParsedCompound(this.selector, this.next);

  final _CompoundSelector selector;
  final int next;
}

enum _AttributeOperator { exists, equals, includes, dashMatch, prefix, suffix, substring }

class _AttributeSelector {
  _AttributeSelector(this.name, this.operator, this.value, this.ignoreCase);

  final String name;
  final _AttributeOperator operator;
  final String? value;
  final bool ignoreCase;

  static _AttributeSelector? parse(String raw) {
    var text = raw.trim();
    bool? ignoreCase;
    if (text.endsWith(' i') || text.endsWith(' I')) {
      ignoreCase = true;
      text = text.substring(0, text.length - 2).trimRight();
    } else if (text.endsWith(' s') || text.endsWith(' S')) {
      ignoreCase = false;
      text = text.substring(0, text.length - 2).trimRight();
    }
    final match = RegExp(r'^([\w\-:]+)\s*(?:([~|^$*]?=)\s*(.*))?$').firstMatch(text);
    if (match == null) return null;
    final name = match.group(1)!;
    final operatorText = match.group(2);
    if (operatorText == null) {
      return _AttributeSelector(name, _AttributeOperator.exists, null, false);
    }
    var value = match.group(3)!.trim();
    if (value.length >= 2 &&
        ((value.startsWith('"') && value.endsWith('"')) ||
            (value.startsWith("'") && value.endsWith("'")))) {
      value = value.substring(1, value.length - 1);
    }
    final operator = switch (operatorText) {
      '=' => _AttributeOperator.equals,
      '~=' => _AttributeOperator.includes,
      '|=' => _AttributeOperator.dashMatch,
      '^=' => _AttributeOperator.prefix,
      r'$=' => _AttributeOperator.suffix,
      '*=' => _AttributeOperator.substring,
      _ => null,
    };
    if (operator == null || value.isEmpty) return null;
    return _AttributeSelector(name, operator, value, ignoreCase ?? false);
  }

  bool matches(dom.Element element) {
    final actual = element.attributes[name];
    if (actual == null) return false;
    if (operator == _AttributeOperator.exists) return true;
    final expected = value!;
    final left = ignoreCase ? actual.toLowerCase() : actual;
    final right = ignoreCase ? expected.toLowerCase() : expected;
    switch (operator) {
      case _AttributeOperator.exists:
        return true;
      case _AttributeOperator.equals:
        return left == right;
      case _AttributeOperator.includes:
        return left.split(RegExp(r'\s+')).contains(right);
      case _AttributeOperator.dashMatch:
        return left == right || left.startsWith('$right-');
      case _AttributeOperator.prefix:
        return left.startsWith(right);
      case _AttributeOperator.suffix:
        return left.endsWith(right);
      case _AttributeOperator.substring:
        return left.contains(right);
    }
  }
}

sealed class _PseudoClass {
  const _PseudoClass();

  bool matches(dom.Element element);

  _Specificity get specificity => const _Specificity(0, 1, 0);

  static _ParsedPseudo? parse(String text, int start) {
    final token = _CompoundSelector._readName(text, start);
    if (token.value.isEmpty) return null;
    final lower = token.value.toLowerCase();
    var index = token.next;
    String? argument;
    if (index < text.length && text[index] == '(') {
      final end = _CompoundSelector._findClosing(text, index, '(', ')');
      if (end < 0) return null;
      argument = text.substring(index + 1, end);
      index = end + 1;
    }

    _PseudoClass? pseudo;
    if (argument == null) {
      pseudo = switch (lower) {
        'first-child' => const _ChildPseudo(_ChildKind.firstChild),
        'last-child' => const _ChildPseudo(_ChildKind.lastChild),
        'only-child' => const _ChildPseudo(_ChildKind.onlyChild),
        'first-of-type' => const _ChildPseudo(_ChildKind.firstOfType),
        'last-of-type' => const _ChildPseudo(_ChildKind.lastOfType),
        'only-of-type' => const _ChildPseudo(_ChildKind.onlyOfType),
        'root' => const _RootPseudo(),
        'empty' => const _EmptyPseudo(),
        _ => null,
      };
    } else {
      if (lower == 'not') {
        final inner = _CompoundSelector.parse(argument.trim(), 0);
        if (inner != null && inner.next == argument.trim().length) {
          pseudo = _NotPseudo(inner.selector);
        }
      } else {
        final nth = _Nth.parse(argument);
        if (nth != null) {
          pseudo = switch (lower) {
            'nth-child' => _NthPseudo(nth, last: false, ofType: false),
            'nth-last-child' => _NthPseudo(nth, last: true, ofType: false),
            'nth-of-type' => _NthPseudo(nth, last: false, ofType: true),
            'nth-last-of-type' => _NthPseudo(nth, last: true, ofType: true),
            _ => null,
          };
        }
      }
    }
    if (pseudo == null) return null;
    return _ParsedPseudo(pseudo, index);
  }
}

class _ParsedPseudo {
  _ParsedPseudo(this.selector, this.next);

  final _PseudoClass selector;
  final int next;
}

/// 元素在同级元素中的位置（1 开始）；无父元素时返回 null。
({int index, int total})? _position(dom.Element element, {required bool ofType}) {
  final parent = element.parent;
  if (parent == null) return null;
  final name = element.localName;
  var index = 0;
  var total = 0;
  for (final node in parent.nodes) {
    if (node is! dom.Element) continue;
    if (ofType && node.localName != name) continue;
    total++;
    if (identical(node, element)) index = total;
  }
  if (index == 0) return null;
  return (index: index, total: total);
}

enum _ChildKind {
  firstChild,
  lastChild,
  onlyChild,
  firstOfType,
  lastOfType,
  onlyOfType,
}

class _ChildPseudo extends _PseudoClass {
  const _ChildPseudo(this.kind);

  final _ChildKind kind;

  @override
  bool matches(dom.Element element) {
    final ofType = switch (kind) {
      _ChildKind.firstOfType || _ChildKind.lastOfType || _ChildKind.onlyOfType => true,
      _ => false,
    };
    final position = _position(element, ofType: ofType);
    if (position == null) return false;
    return switch (kind) {
      _ChildKind.firstChild || _ChildKind.firstOfType => position.index == 1,
      _ChildKind.lastChild || _ChildKind.lastOfType => position.index == position.total,
      _ChildKind.onlyChild || _ChildKind.onlyOfType => position.total == 1,
    };
  }
}

class _NthPseudo extends _PseudoClass {
  const _NthPseudo(this.nth, {required this.last, required this.ofType});

  final _Nth nth;
  final bool last;
  final bool ofType;

  @override
  bool matches(dom.Element element) {
    final position = _position(element, ofType: ofType);
    if (position == null) return false;
    final index = last ? position.total - position.index + 1 : position.index;
    return nth.matches(index);
  }
}

class _NotPseudo extends _PseudoClass {
  const _NotPseudo(this.inner);

  final _CompoundSelector inner;

  @override
  bool matches(dom.Element element) => !inner.matches(element);

  @override
  _Specificity get specificity => inner.specificity;
}

class _RootPseudo extends _PseudoClass {
  const _RootPseudo();

  @override
  bool matches(dom.Element element) => element.parent is dom.Document;
}

class _EmptyPseudo extends _PseudoClass {
  const _EmptyPseudo();

  @override
  bool matches(dom.Element element) {
    for (final node in element.nodes) {
      if (node is dom.Element) return false;
      if (node is dom.Text && node.text.trim().isNotEmpty) return false;
    }
    return true;
  }
}

class _Nth {
  const _Nth(this.a, this.b);

  final int a;
  final int b;

  bool matches(int index) {
    if (a == 0) return index == b;
    final diff = index - b;
    if (a > 0) return diff >= 0 && diff % a == 0;
    return diff <= 0 && diff % a == 0;
  }

  static _Nth? parse(String raw) {
    final text = raw.toLowerCase().replaceAll(RegExp(r'\s+'), '');
    if (text == 'odd') return const _Nth(2, 1);
    if (text == 'even') return const _Nth(2, 0);
    if (RegExp(r'^[+-]?\d+$').hasMatch(text)) {
      return _Nth(0, int.parse(text));
    }
    final match = RegExp(r'^([+-]?\d*)n([+-]\d+)?$').firstMatch(text);
    if (match == null) return null;
    final aText = match.group(1) ?? '';
    final a = aText.isEmpty || aText == '+'
        ? 1
        : aText == '-'
            ? -1
            : int.parse(aText);
    final b = match.group(2) == null ? 0 : int.parse(match.group(2)!);
    return _Nth(a, b);
  }
}

bool _isWhitespace(String char) =>
    char == ' ' || char == '\t' || char == '\n' || char == '\r' || char == '\f';

bool _isNameStart(String char) {
  final code = char.codeUnitAt(0);
  return (code >= 0x41 && code <= 0x5A) ||
      (code >= 0x61 && code <= 0x7A) ||
      char == '_' ||
      code > 0x7F;
}

bool _isNameChar(String char) {
  final code = char.codeUnitAt(0);
  return _isNameStart(char) ||
      (code >= 0x30 && code <= 0x39) ||
      char == '-';
}
