import 'package:flutter_test/flutter_test.dart';
import 'package:mint_image/core/services/svg_layer_service.dart';
import 'package:xml/xml.dart';

void main() {
  const service = SvgLayerService();
  const source =
      '''<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
    <title>Title</title><defs><path id="ignore"/></defs><style/><desc/><metadata/>
    <g id="logo"><image id="art" xlink:href="data:image/png;base64,AQID"/></g>
    <text id="heading" style="display: none;fill:blue" x="8"><tspan x="3">Old</tspan><tspan>tail</tspan></text>
    <rect/><path/><circle/><image href="data:image/jpeg;base64,BAU="/>
    <image href="https://example.com/external"/><g><text font-size="2">Nested</text></g></svg>''';
  test(
    'top-level semantic nodes have stable indices and embedded image flags',
    () {
      final nodes = service.parseSvgLayers(source);
      expect(nodes.map((n) => n.tagName), [
        'g',
        'text',
        'rect',
        'path',
        'circle',
        'image',
        'image',
        'g',
      ]);
      expect(nodes.first.hasEmbeddedImage, isTrue);
      expect(nodes.first.pathIndex, [5]);
      expect(nodes[1].visible, isFalse);
      expect(nodes[1].editableText, 'Old');
      expect(nodes.last.editableText, 'Nested');
      expect(nodes[6].hasEmbeddedImage, isFalse);
    },
  );
  test(
    'visibility overrides inline display and text edits preserve tspans and attributes',
    () {
      final nodes = service.parseSvgLayers(source);
      final result = service.applySvgLayerEdits(
        source,
        visibilityOverrides: {'logo': false, 'heading': true},
        textOverrides: {'heading': 'A < B & C', nodes.last.id: '新内容'},
      );
      final parsed = XmlDocument.parse(result);
      expect(parsed.findAllElements('g').first.getAttribute('display'), 'none');
      expect(
        parsed.findAllElements('text').first.getAttribute('style'),
        'fill:blue',
      );
      expect(parsed.findAllElements('tspan').first.getAttribute('x'), '3');
      expect(parsed.findAllElements('tspan').map((e) => e.innerText), [
        'A < B & C',
        'tail',
      ]);
      final updated = service.parseSvgLayers(result);
      expect(updated.map((n) => n.id), nodes.map((n) => n.id));
      expect(updated[1].visible, isTrue);
      expect(updated.last.editableText, '新内容');
    },
  );
  test('nested styled spans and sibling text elements remain independent', () {
    const nested = '''<svg><g id="group"><defs><text>ignore</text></defs>
      <text id="title"><tspan fill="red">
        <tspan font-weight="bold">Old</tspan><tspan>suffix</tspan>
      </tspan></text>
      <g><text id="author">Name</text></g></g></svg>''';
    final nodes = service.parseSvgLayers(nested);
    expect(nodes.map((n) => n.editableText), [null, 'Old', 'Name']);
    expect(nodes.last.pathIndex, [0, 2, 0]);
    final updated = service.applySvgLayerEdits(
      nested,
      textOverrides: {'title': 'A & B', 'author': 'New'},
      visibilityOverrides: {'author': false},
    );
    final doc = XmlDocument.parse(updated);
    final spans = doc.findAllElements('tspan');
    expect(spans.first.getAttribute('fill'), 'red');
    expect(spans.elementAt(1).getAttribute('font-weight'), 'bold');
    expect(spans.elementAt(1).innerText, 'A & B');
    expect(spans.last.innerText, 'suffix');
    final texts = doc.findAllElements('text');
    expect(texts.first.innerText, 'ignore');
    expect(texts.last.innerText, 'New');
    expect(texts.last.getAttribute('display'), 'none');
  });

  test('inline visibility is honored and overrides retain other CSS', () {
    const source =
        '<svg><path id="a" visibility="visible" style="fill:red; visibility: hidden !important;opacity:.7"/><rect id="b" visibility="hidden" style="visibility:visible;fill:blue"/></svg>';
    expect(service.parseSvgLayers(source).map((n) => n.visible), [false, true]);
    final updated = service.applySvgLayerEdits(
      source,
      visibilityOverrides: {'a': true, 'b': false},
    );
    expect(service.parseSvgLayers(updated).map((n) => n.visible), [
      true,
      false,
    ]);
    final children = XmlDocument.parse(updated).rootElement.childElements;
    expect(children.first.getAttribute('style'), 'fill:red;opacity:.7');
    expect(children.last.getAttribute('style'), 'fill:blue');
    expect(children.last.getAttribute('display'), 'none');
  });

  test('extracts only embedded image data, accepting both href forms', () {
    final images = service.extractEmbeddedSvgImages(source);
    expect(images, hasLength(2));
    expect(images.first.name, 'art');
    expect(images.first.bytes, [1, 2, 3]);
    expect(images.last.mimeType, 'image/jpeg');
    expect(images.last.bytes, [4, 5]);
  });

  test(
    'resolves Banana 3 <use href="#..."> references to <defs> text and bitmaps without cycles',
    () {
      const banana3Svg = '''<svg xmlns="http://www.w3.org/2000/svg">
        <defs>
          <g id="subject-cup">
            <image href="data:image/png;base64,AQID" width="900" height="1200"/>
          </g>
          <g id="poster-title">
            <text x="450" y="214" font-weight="700">MINT COFFEE</text>
            <text x="450" y="294" font-weight="500">AUTUMN 2026</text>
          </g>
          <g id="cycle-a"><use href="#cycle-b"/></g>
          <g id="cycle-b"><use href="#cycle-a"/></g>
        </defs>
        <g id="background-plate"><image href="data:image/png;base64,BAU="/></g>
        <g id="cup-layer"><use href="#subject-cup"/></g>
        <g id="poster-typography"><use href="#poster-title"/></g>
        <g id="cyclic-layer"><use href="#cycle-a"/></g>
      </svg>''';

      final nodes = service.parseSvgLayers(banana3Svg);
      final cupLayer = nodes.firstWhere((n) => n.id == 'cup-layer');
      expect(cupLayer.hasEmbeddedImage, isTrue);

      final textNodes = nodes.where((n) => n.editableText != null).toList();
      expect(textNodes.map((n) => n.editableText), [
        'MINT COFFEE',
        'AUTUMN 2026',
      ]);

      final edited = service.applySvgLayerEdits(
        banana3Svg,
        textOverrides: {
          textNodes[0].id: 'ROAST LAB',
          textNodes[1].id: 'WINTER 2026',
        },
        visibilityOverrides: {'cup-layer': false},
      );
      final reparsed = service.parseSvgLayers(edited);
      expect(
        reparsed.where((n) => n.editableText != null).map((n) => n.editableText),
        ['ROAST LAB', 'WINTER 2026'],
      );
      expect(
        reparsed.firstWhere((n) => n.id == 'cup-layer').visible,
        isFalse,
      );

      final embedded = service.extractEmbeddedSvgImages(banana3Svg);
      expect(embedded.map((e) => e.name), ['subject-cup', 'background-plate']);
    },
  );
}
