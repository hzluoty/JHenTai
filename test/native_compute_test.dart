import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:html/dom.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/exception/eh_parse_exception.dart';
import 'package:jhentai/src/model/gallery.dart';
import 'package:jhentai/src/model/gallery_comment.dart';
import 'package:jhentai/src/model/gallery_image.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/model/gallery_url.dart';
import 'package:jhentai/src/native/compute.dart';
import 'package:jhentai/src/pages/download_search/download_search_logic.dart';
import 'package:jhentai/src/service/local_block_rule_service.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/utils/eh_spider_parser.dart';
import 'package:jhentai/src/utils/file_util.dart';

void main() {
  void expectOutcome([NativeOutcome enabled = NativeOutcome.native]) {
    expect(
        NativeOp.takeOutcome(),
        NativeOp.available
            ? enabled
            : const bool.fromEnvironment('JH_RUST')
                ? NativeOutcome.unavailable
                : NativeOutcome.disabled);
  }

  test('native build loads the versioned ABI; default builds never load it', () {
    expect(NativeOp.available, const bool.fromEnvironment('JH_RUST') && !const bool.fromEnvironment('EXPECT_MISSING_LIBRARY'));
  });

  test('natural sort preserves Dart numeric, UTF-16 and ambiguous ordering', () {
    final names = ['p03', 'p3', 'p10', 'p2', '猫', '\ue000', '😀', '', ...List.generate(200, (i) => '目录_$i')]..shuffle(Random(7));
    final expected = List.of(names)..sort(FileUtil.naturalCompare);
    FileUtil.sortNaturally(names, (s) => s);
    expectOutcome();
    expect(names, expected);
    final files = [File('p10.png'), File('p02.jpg'), File('p2.png'), File('p02.gif')];
    FileUtil.sortFiles(files);
    expectOutcome(NativeOutcome.rejected);
    expect(files.map((file) => file.path), ['p02.jpg', 'p02.gif', 'p2.png', 'p10.png']);
    final overflow = ['p999999999999999999999', 'p2'];
    FileUtil.sortNaturally(overflow, (s) => s);
    expectOutcome(NativeOutcome.rejected);
    expect(overflow.first, 'p2');
    final unpaired = ['\ufffd', '\ud801', '\ud800'];
    FileUtil.sortNaturally(unpaired, (s) => s);
    expectOutcome(NativeOutcome.rejected);
    expect(unpaired, ['\ud800', '\ud801', '\ufffd']);
  });

  test('tag ranking keeps grapheme operators, UTF-16 offsets, tie order and prior matches', () {
    const tag = TagData(namespace: 'artist', key: '😀ab', tagName: 'ab', translatedNamespace: '作者', intro: 'ab');
    const other = TagData(namespace: 'group', key: 'ab', translatedNamespace: '团队');
    final ranked = TagTranslationService.rankTags('-a:ab', 0, 5, 'artist', 'ab', [other, tag], null, {other});
    final row = ranked.single;
    expect(row.tagData, same(tag));
    expect(row.keyMatch, (start: 2, end: 4));
    expect(row.tagNameMatch, (start: 0, end: 2));
    expect(row.translatedNamespaceMatch, (start: 0, end: 2));
    expect(row.operator, '-');
    expect(row.score, 2.5 * 3 / 4 + 2.5 * 3 + 2.5 * 3 / 2 * 0.5);
    final tags = List.generate(55, (i) => TagData(namespace: 'artist', key: 'ab$i'));
    final counts = [for (var i = 0; i < 55; i++) TagCountData(namespaceWithKey: 'artist:ab$i', count: i % 3)];
    final byCount = TagTranslationService.rankTags('ab', 0, 2, null, 'ab', tags, counts, {});
    final expected = List.generate(55, (i) => i)..sort((a, b) => (b % 3).compareTo(a % 3));
    expect(byCount.map((m) => m.tagData), expected.map((i) => tags[i]));
    expect(NativeOp.takeOutcome(), isNull);
  });

  test('translation imports keep source order and full metadata, including timestamp short-circuit', () {
    const source = '''{"head":{"committer":{"when":"v1"}},"data":[{"namespace":"artist","data":{
      "z":{"name":"<b>first</b><i>末</i>","intro":"i","links":"l"},"a":{"name":"<a>two</a>","intro":"","links":""}}}]}''';
    final parsed = TagTranslationService.parseTranslations(source, null);
    expect(parsed.timestamp, 'v1');
    expect(parsed.tags.map((tag) => tag.key), ['z', 'a']);
    expect(parsed.tags.first,
        const TagData(namespace: 'artist', key: 'z', translatedNamespace: '作者', tagName: '末', fullTagName: '<b>first</b><i>末</i>', intro: 'i', links: 'l'));
    expect(TagTranslationService.parseTranslations(source, 'v1').tags, isEmpty);
    expect(() => TagTranslationService.parseTranslations('{', null), throwsFormatException);
    final unpaired = TagTranslationService.parseTranslations(source.replaceFirst('末', '\ud800'), null);
    expect(unpaired.tags.first.tagName, '\ud800');
    expect(NativeOp.takeOutcome(), isNull);
  });

  test('gzip counts keep the five-use threshold and replay nonstandard CSV in Dart', () async {
    final dir = Directory.systemTemp.createTempSync();
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/counts.gz');
    file.writeAsBytesSync(gzip.encode(utf8.encode('tag_name,len\nabc,4\n"artist:xy",5\n')));
    final counts = TagSearchOrderOptimizationService.nativeCounts(file.path);
    expectOutcome();
    expect(await TagSearchOrderOptimizationService.readCounts(file.path), [const TagCountData(namespaceWithKey: 'artist:xy', count: 5)]);
    if (NativeOp.available) {
      expect(counts, [const TagCountData(namespaceWithKey: 'artist:xy', count: 5)]);
    } else {
      expect(counts, isNull);
    }
    file.writeAsBytesSync(gzip.encode(utf8.encode("tag_name,len\n'a,b',5\n")));
    expect(TagSearchOrderOptimizationService.nativeCounts(file.path), isNull);
    expectOutcome(NativeOutcome.rejected);
    expect(await TagSearchOrderOptimizationService.readCounts(file.path), [const TagCountData(namespaceWithKey: 'a,b', count: 5)]);
  });

  test('download search is case sensitive and keeps translated tags and item order', () {
    const tag = TagData(namespace: 'artist', key: 'ab', translatedNamespace: '作者', tagName: '小猫');
    final items = <(String, String?, List<TagData>)>[
      ('ABC', null, [tag]),
      ('ab', '小猫', []),
      ('ab', '', [])
    ];
    expect(DownloadSearchLogic.searchText(items, 'ab', (item) => item), items);
    expect(DownloadSearchLogic.searchText(items, '小猫', (item) => item), items.take(2));
    expect(DownloadSearchLogic.searchText(items, '作者:小猫', (item) => item), [items.first]);
    expect(DownloadSearchLogic.searchText(['\ud801', '\ufffd'], '\ud800', (s) => (s, null, <TagData>[])), isEmpty);
    expect(DownloadSearchLogic.searchText(items, 'abc', (item) => item), isEmpty);
    expect(NativeOp.takeOutcome(), isNull);
  });

  test('blocks require all rules within a group, handle missing values and keep Dart regex', () async {
    final service = LocalBlockRuleService();
    await service.doInitBean();
    GalleryComment comment(int id, String? name, String score) => GalleryComment(
        id: id,
        username: name,
        userId: id,
        score: score,
        scoreDetails: [],
        content: Element.tag('p'),
        time: '',
        fromMe: false,
        votedUp: false,
        votedDown: false);
    LocalBlockRule rule(LocalBlockAttributeEnum attr, LocalBlockPatternEnum op, String value) =>
        LocalBlockRule(target: LocalBlockTargetEnum.comment, attribute: attr, pattern: op, expression: value);
    final items = [comment(1, 'Ann', '1'), comment(2, 'Ann', '-2'), comment(3, null, ''), comment(4, 'Ben', '5')];
    service.applyRuleGroups(items, [
      [rule(LocalBlockAttributeEnum.userName, LocalBlockPatternEnum.like, 'Ann'), rule(LocalBlockAttributeEnum.score, LocalBlockPatternEnum.ste, '-2')],
      [rule(LocalBlockAttributeEnum.userName, LocalBlockPatternEnum.notContain, 'n')],
    ]);
    expectOutcome();
    expect(items.map((item) => item.id), [1, 4]);
    service.applyRuleGroups(items, [
      [rule(LocalBlockAttributeEnum.userName, LocalBlockPatternEnum.regex, r'(?<=B)en')]
    ]);
    expectOutcome(NativeOutcome.unsupported);
    expect(items.single.id, 1);
    items.single.content.text = 'hello';
    service.applyRuleGroups(items, [
      [
        rule(LocalBlockAttributeEnum.score, LocalBlockPatternEnum.gt, '0'),
        rule(LocalBlockAttributeEnum.score, LocalBlockPatternEnum.gte, '1'),
        rule(LocalBlockAttributeEnum.score, LocalBlockPatternEnum.st, '2'),
        rule(LocalBlockAttributeEnum.userId, LocalBlockPatternEnum.equal, '1'),
        rule(LocalBlockAttributeEnum.content, LocalBlockPatternEnum.like, 'ell'),
      ]
    ]);
    expectOutcome();
    expect(items, isEmpty);
  });

  test('gallery groups inspect translated tags, gid, title and absent uploader together', () async {
    final service = LocalBlockRuleService();
    await service.doInitBean();
    final gallery = Gallery(
      galleryUrl: const GalleryUrl(isEH: true, gid: 42, token: 'abcdefghij'),
      title: 'books',
      category: '',
      cover: GalleryImage(url: ''),
      rating: 1,
      hasRated: false,
      publishTime: '',
      isExpunged: false,
      tags: LinkedHashMap.of({
        'artist': [GalleryTag(tagData: const TagData(namespace: 'artist', key: 'cat', translatedNamespace: '作者', tagName: '猫'))]
      }),
    );
    LocalBlockRule rule(LocalBlockAttributeEnum attr, LocalBlockPatternEnum pattern, String value) =>
        LocalBlockRule(target: LocalBlockTargetEnum.gallery, attribute: attr, pattern: pattern, expression: value);
    final items = [gallery];
    service.applyRuleGroups(items, [
      [
        rule(LocalBlockAttributeEnum.tag, LocalBlockPatternEnum.equal, '作者:猫'),
        rule(LocalBlockAttributeEnum.gid, LocalBlockPatternEnum.equal, '42'),
        rule(LocalBlockAttributeEnum.title, LocalBlockPatternEnum.like, 'book'),
        rule(LocalBlockAttributeEnum.uploader, LocalBlockPatternEnum.notContain, 'name'),
      ]
    ]);
    expectOutcome();
    expect(items, isEmpty);
  });

  test('image page retains original link, reload key, dimensions and site errors', () {
    const html = '''<img id="img" src="pic" style="width:32px;height:53px">
      <div id="i6"><div><a id="a" href="?f_shash=abc_123"></a></div>
      <div><a href="full">Original 56 x 100</a></div></div>
      <a id="loadfail" onclick="return nl('re-key')"></a>''';
    final image = EHSpiderParser.imagePage2GalleryImage(Headers(), html);
    expectOutcome();
    expect(
        [image.url, image.width, image.height, image.imageHash, image.originalImageUrl, image.originalImageWidth, image.originalImageHeight, image.reloadKey],
        ['pic', 32, 53, 'abc_123', 'full', 56, 100, 're-key']);
    final huge = '9' * 400;
    expect(EHSpiderParser.imagePage2GalleryImage(Headers(), html.replaceFirst('32px', '${huge}px')).width, double.infinity);
    expectOutcome(NativeOutcome.rejected);
    expect(EHSpiderParser.imagePage2GalleryImage(Headers(), html.replaceFirst('56 x', '$huge x')).originalImageWidth, double.infinity);
    expectOutcome(NativeOutcome.rejected);
    const hidden = '<body><noscript><img id="img" src="wrong" style="width:1px;height:1px"></noscript>$html</body>';
    expect(EHSpiderParser.imagePage2GalleryImage(Headers(), hidden).url, 'pic');
    expectOutcome();
    final gap = html.replaceFirst('<div><a href="full">', 'text<!-- skip --><div><a href="full">');
    expect(EHSpiderParser.imagePage2GalleryImage(Headers(), gap).originalImageUrl, 'full');
    expectOutcome();
    final intervening = gap.replaceFirst('text<!-- skip -->', '<div></div>');
    expect(EHSpiderParser.imagePage2GalleryImage(Headers(), intervening).originalImageUrl, isNull);
    expectOutcome();
    final greedy = html.replaceFirst('re-key', "x'); return nl('y");
    expect(EHSpiderParser.imagePage2GalleryImage(Headers(), greedy).reloadKey, "x'); return nl('y");
    expectOutcome();
    for (final lineBreak in ['\n', '\r', '\u2028', '\u2029']) {
      expect(() => EHSpiderParser.imagePage2GalleryImage(Headers(), html.replaceFirst('re-key', 'a${lineBreak}b')), throwsA(isA<TypeError>()));
      expectOutcome(NativeOutcome.rejected);
    }
    for (final url in ['https://ehgt.org/g/509.gif', 'https://exhentai.org/img/509.gif']) {
      expect(() => EHSpiderParser.imagePage2GalleryImage(Headers(), html.replaceFirst('pic', url)),
          throwsA(isA<EHParseException>().having((e) => e.type, 'type', EHParseExceptionType.exceedLimit)));
      expectOutcome(NativeOutcome.unsupported);
    }
    expect(() => EHSpiderParser.imagePage2GalleryImage(Headers(), '<div id="pane_images"></div>'),
        throwsA(isA<EHParseException>().having((e) => e.type, 'type', EHParseExceptionType.unsupportedImagePageStyle)));
    expectOutcome(NativeOutcome.rejected);
  });

  test('thumbnail ranges and all three layouts agree with the Dart parser', () {
    const prefix = '''<div class="gtb"><div class="gpc">Showing 41 - 41 of 1,003 images</div></div>
      <table class="ptt"><tr><td class="ptds"><a>2</a></td><td><a>26</a></td><td></td></tr></table>''';
    const style = 'width:45px;height:61px;background:url(/x) -20px 0px';
    const href = 'https://e-hentai.org/s/abcdefghij/123-41';
    final huge = '9' * 400;
    final offset = style.replaceFirst('20px', '${huge}px');
    final invalid = '$prefix<div id="gdt" class="gt200"><a href="$href"><div style="$offset"></div></a></div>';
    final thumb = EHSpiderParser.detailPage2RangeAndThumbnails(Headers(), invalid).thumbnails.single;
    expectOutcome(NativeOutcome.rejected);
    expect(thumb.offSet, double.infinity);
    expect(thumb.isLarge, isFalse);
    expect(EHSpiderParser.detailPage2Thumbnails(Headers(), invalid).single, thumb);
    expectOutcome(NativeOutcome.rejected);
    for (final (body, url, offset, hash) in [
      ('<div id="gdt" class="gt200"><a href="$href"><div style="$style" data-orghash="hash"></div></a></div>', 'https://e-hentai.org/x', 20.0, 'hash'),
      ('<div id="gdt"><div class="gdtm"><div style="$style"><a href="$href"></a></div></div></div>', '/x', 20.0, null),
      ('<div id="gdt"><div class="gdtl"><a href="$href"><img src="x-1-45-60-a"></a></div></div>', 'x-1-45-60-a', null, null),
    ]) {
      final html = prefix + body;
      final page = EHSpiderParser.detailPage2RangeAndThumbnails(Headers(), html);
      expectOutcome();
      expect([page.imageNoFrom, page.imageNoTo, page.imageCount, page.currentPageNo, page.pageCount], [40, 40, 1003, 2, 26]);
      expect(page.thumbnails, EHSpiderParser.detailPage2Thumbnails(Headers(), html));
      expectOutcome();
      final standalone = EHSpiderParser.detailPage2Thumbnails(Headers(), body).single;
      expectOutcome();
      expect(standalone, page.thumbnails.single);
      expect([standalone.href, standalone.thumbUrl, standalone.thumbWidth, standalone.thumbHeight, standalone.offSet, standalone.isLarge, standalone.originImageHash],
          [href, url, 45.0, 60.0, offset, offset == null, hash]);
    }
  });

  test('standalone thumbnails replay ambiguous class whitespace with Dart semantics', () {
    const html = '<div id="gdt"><div class="gdtl\tother"><a href="page"><img src="x-1-45-60-a"></a></div></div>';
    expect(EHSpiderParser.detailPage2Thumbnails(Headers(), html), isEmpty);
    expectOutcome(NativeOutcome.rejected);
    expect(EHSpiderParser.detailPage2Thumbnails(Headers(), html.replaceFirst('\tother', '\u00a0')).single.href, 'page');
    expectOutcome(NativeOutcome.rejected);
  });
}
