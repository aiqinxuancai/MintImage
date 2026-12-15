import 'dart:convert';
import 'dart:typed_data';

import 'package:xml/xml.dart';

class SvgLayerNode {
  const SvgLayerNode({
    required this.id,
    required this.tagName,
    required this.label,
    required this.visible,
    required this.pathIndex,
    this.editableText,
    this.hasEmbeddedImage = false,
  });
  final String id;
  final String tagName;
  final String label;
  final bool visible;
  final String? editableText;
  final bool hasEmbeddedImage;
  final List<int> pathIndex;
}

typedef EmbeddedSvgImage = ({String name, Uint8List bytes, String mimeType});

class SvgLayerService {
  const SvgLayerService();

  static const _drawable = {
    'g',
    'text',
    'image',
    'path',
    'rect',
    'circle',
    'ellipse',
    'line',
    'polyline',
    'polygon',
    'use',
    'svg',
    'a',
    'switch',
    'foreignObject',
  };
  static final _imageUri = RegExp(
    r'^data:(image/[\w.+-]+);base64,',
    caseSensitive: false,
  );
  static final _visibility = RegExp(
    r'^\s*(display|visibility)\s*:\s*([^!]+)',
    caseSensitive: false,
  );

  XmlDocument _document(String source) {
    final doc = XmlDocument.parse(source);
    if (doc.rootElement.name.local != 'svg') {
      throw const FormatException('不是有效的 SVG 文档。');
    }
    return doc;
  }

  List<SvgLayerNode> parseSvgLayers(String svgSource) =>
      _nodes(_document(svgSource).rootElement);

  List<SvgLayerNode> _nodes(XmlElement root) {
    final nodes = <SvgLayerNode>[];
    final used = <String>{};
    final emittedPaths = <String>{};
    final byId = _indexById(root);
    void add(XmlElement el, List<int> path, XmlElement? target) {
      final pathKey = path.join('-');
      if (!emittedPaths.add(pathKey)) return;
      final tag = el.name.local;
      final text = target == null ? null : _leaf(target)?.value ?? '';
      final id = el.getAttribute('id');
      final index = path.first;
      var key = id == null || id.isEmpty ? 'layer-$pathKey' : id;
      while (!used.add(key)) {
        key = '$key-$index';
      }
      final properties = {
        for (final name in ['display', 'visibility'])
          name: (el.getAttribute(name) ?? '').trim().toLowerCase(),
      };
      for (final declaration in (el.getAttribute('style') ?? '').split(';')) {
        final match = _visibility.firstMatch(declaration);
        if (match != null) {
          properties[match[1]!.toLowerCase()] = match[2]!.trim().toLowerCase();
        }
      }
      nodes.add(
        SvgLayerNode(
          id: key,
          tagName: tag,
          label:
              el.getAttribute('inkscape:label') ??
              id ??
              (text != null && text.trim().isNotEmpty
                  ? String.fromCharCodes(text.trim().runes.take(18))
                  : '$tag ${index + 1}'),
          visible:
              properties['display'] != 'none' &&
              properties['visibility'] != 'hidden',
          editableText: text,
          pathIndex: path,
          hasEmbeddedImage: _hasEmbeddedImage(el, byId, <String>{}),
        ),
      );
    }

    for (final (index, el) in root.childElements.indexed) {
      if (!_drawable.contains(el.name.local)) continue;
      final targets = _texts(el, [index], byId, <String>{}).toList();
      add(el, [index], targets.length == 1 ? targets.single.element : null);
      if (targets.length > 1) {
        for (final target in targets) {
          add(target.element, target.path, target.element);
        }
      }
    }
    return nodes;
  }

  Map<String, ({XmlElement element, List<int> path})> _indexById(
    XmlElement root,
  ) {
    final map = <String, ({XmlElement element, List<int> path})>{};
    void visit(XmlElement parent, List<int> prefix) {
      for (final (index, child) in parent.childElements.indexed) {
        final path = [...prefix, index];
        final id = child.getAttribute('id')?.trim();
        if (id != null && id.isNotEmpty) {
          map.putIfAbsent(id, () => (element: child, path: path));
        }
        visit(child, path);
      }
    }

    visit(root, const []);
    return map;
  }

  bool _hasEmbeddedImage(
    XmlElement el,
    Map<String, ({XmlElement element, List<int> path})> byId,
    Set<String> seen,
  ) {
    for (final item in _elements(el)) {
      if (item.name.local == 'image' && _imageUri.hasMatch(_href(item))) {
        return true;
      }
      if (item.name.local == 'use') {
        final ref = _resolveUse(item, byId, seen);
        if (ref != null && _hasEmbeddedImage(ref.element, byId, seen)) {
          return true;
        }
      }
    }
    return false;
  }

  ({XmlElement element, List<int> path})? _resolveUse(
    XmlElement el,
    Map<String, ({XmlElement element, List<int> path})> byId,
    Set<String> seen,
  ) {
    final href = _href(el);
    if (!href.startsWith('#') || href.length <= 1) return null;
    final id = href.substring(1);
    if (!seen.add(id)) return null;
    return byId[id];
  }

  Iterable<XmlElement> _elements(XmlElement el) sync* {
    yield el;
    yield* el.descendants.whereType<XmlElement>();
  }

  String _href(XmlElement el) =>
      (el.getAttribute('href') ?? el.getAttribute('xlink:href') ?? '').trim();
  Iterable<({XmlElement element, List<int> path})> _texts(
    XmlElement el,
    List<int> path,
    Map<String, ({XmlElement element, List<int> path})> byId,
    Set<String> seen,
  ) sync* {
    if (el.name.local == 'text') {
      yield (element: el, path: path);
      return;
    }
    if (el.name.local == 'use') {
      final ref = _resolveUse(el, byId, seen);
      if (ref != null) {
        yield* _texts(ref.element, ref.path, byId, seen);
      }
      return;
    }
    for (final (index, child) in el.childElements.indexed) {
      if (_drawable.contains(child.name.local)) {
        yield* _texts(child, [...path, index], byId, seen);
      }
    }
  }

  XmlText? _leaf(XmlElement el) => el.descendants
      .whereType<XmlText>()
      .where(
        (child) =>
            child.value.trim().isNotEmpty &&
            !child.ancestors.whereType<XmlElement>().any(
              (a) => const {'title', 'desc', 'metadata'}.contains(a.name.local),
            ),
      )
      .firstOrNull;

  String applySvgLayerEdits(
    String svgSource, {
    Map<String, bool> visibilityOverrides = const {},
    Map<String, String> textOverrides = const {},
  }) {
    final doc = _document(svgSource);
    final byId = _indexById(doc.rootElement);
    for (final node in _nodes(doc.rootElement)) {
      var el = doc.rootElement;
      for (final index in node.pathIndex) {
        el = el.childElements.elementAt(index);
      }
      final show = visibilityOverrides[node.id];
      if (show != null) {
        final style = el.getAttribute('style');
        if (style != null) {
          final kept = style
              .split(';')
              .where((s) => !_visibility.hasMatch(s) && s.trim().isNotEmpty)
              .join(';');
          el.setAttribute('style', kept.isEmpty ? null : kept);
        }
        el.setAttribute('display', show ? null : 'none');
        el.removeAttribute('visibility');
      }
      final text = textOverrides[node.id];
      if (text != null && node.editableText != null) {
        final target = _texts(
          el,
          node.pathIndex,
          byId,
          <String>{},
        ).single.element;
        final leaf = _leaf(target);
        if (leaf != null) {
          leaf.value = text;
        } else {
          final span = target.descendants
              .whereType<XmlElement>()
              .where((e) => e.name.local == 'tspan')
              .lastOrNull;
          (span ?? target).children.add(XmlText(text));
        }
      }
    }
    return doc.toXmlString();
  }

  List<EmbeddedSvgImage> extractEmbeddedSvgImages(String svgSource) {
    final images = <EmbeddedSvgImage>[];
    for (final el in _document(svgSource).descendants.whereType<XmlElement>()) {
      if (el.name.local != 'image') continue;
      final uri = _href(el);
      final match = _imageUri.firstMatch(uri);
      if (match == null) continue;
      try {
        final bytes = base64Decode(
          uri.substring(match.end).replaceAll(RegExp(r'\s'), ''),
        );
        if (bytes.isNotEmpty) {
          final parentId = el.parentElement?.getAttribute('id')?.trim();
          final ownId = el.getAttribute('id')?.trim();
          images.add((
            name: (ownId != null && ownId.isNotEmpty)
                ? ownId
                : (parentId != null && parentId.isNotEmpty)
                ? parentId
                : '图片 ${images.length + 1}',
            bytes: bytes,
            mimeType: match.group(1)!.toLowerCase(),
          ));
        }
      } on FormatException {
        continue;
      }
    }
    return images;
  }
}
