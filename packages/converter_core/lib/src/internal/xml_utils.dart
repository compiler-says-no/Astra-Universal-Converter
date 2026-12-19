import 'package:xml/xml.dart';

/// 忽略命名空间前缀，按本地名查找元素，兼容 Transitional / Strict OOXML。

Iterable<XmlElement> childElements(XmlElement element, [String? localName]) {
  final children = element.childElements;
  if (localName == null) return children;
  return children.where((e) => e.name.local == localName);
}

XmlElement? firstChildElement(XmlElement element, String localName) {
  for (final child in element.childElements) {
    if (child.name.local == localName) return child;
  }
  return null;
}

Iterable<XmlElement> descendants(XmlElement element, String localName) {
  return element.descendants
      .whereType<XmlElement>()
      .where((e) => e.name.local == localName);
}

XmlElement? firstDescendant(XmlElement element, String localName) {
  for (final node in element.descendants) {
    if (node is XmlElement && node.name.local == localName) return node;
  }
  return null;
}

/// 读取属性。OOXML 属性通常带前缀（w:val），这里同时兼容带前缀与不带前缀。
String? attr(XmlElement element, String localName) {
  for (final attribute in element.attributes) {
    if (attribute.name.local == localName) return attribute.value;
  }
  return null;
}

String? childAttr(XmlElement element, String childLocalName, String attrLocalName) {
  final child = firstChildElement(element, childLocalName);
  return child == null ? null : attr(child, attrLocalName);
}

String? descendantAttr(
  XmlElement element,
  String descendantLocalName,
  String attrLocalName,
) {
  final child = firstDescendant(element, descendantLocalName);
  return child == null ? null : attr(child, attrLocalName);
}

/// OOXML 的布尔值：元素存在且 val 不是 false/0/off 即为 true。
bool elementIsOn(XmlElement? element) {
  if (element == null) return false;
  final value = attr(element, 'val')?.trim().toLowerCase();
  return value == null || (value != 'false' && value != '0' && value != 'off');
}

String xmlEscape(String text) {
  return text
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}
