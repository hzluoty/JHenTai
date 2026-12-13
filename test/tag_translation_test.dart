import 'dart:collection';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:jhentai/src/database/dao/tag_dao.dart';
import 'package:jhentai/src/database/database.dart';
import 'package:jhentai/src/model/gallery_tag.dart';
import 'package:jhentai/src/service/log.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/service/tag_translation_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';

void main() {
  test('tag batches preserve namespaces, order, missing entries and rollback', () async {
    final dir = await Directory.systemTemp.createTemp('jh-tags-');
    pathService.tempDir = dir;
    pathService.appSupportDir = dir;
    addTearDown(() async {
      await appDb.close();
      await log.clear();
      await dir.delete(recursive: true);
    });

    final rows = List.generate(1001, (i) => TagData(namespace: 'artist', key: 'key$i', tagName: 'name$i'));
    const other = TagData(namespace: 'group', key: 'key0', tagName: 'other');
    const missing = TagData(namespace: 'other', key: 'key0', tagName: 'original');
    const abbreviated = TagData(namespace: 'a', key: 'key0');
    const english = TagData(namespace: 'language', key: 'english', tagName: '英语');
    await TagDao.replaceTags([...rows, other, english]);
    await expectLater(TagDao.replaceTags([...rows, rows.first]), throwsA(isA<SqliteException>()));

    final service = TagTranslationService()..timeStamp.value = 'ready';
    preferenceSetting.enableTagZHTranslation.value = true;
    final keys = [for (final row in rows.reversed) TagData(namespace: row.namespace, key: row.key)];
    final translated = await service.translateTagDatasIfNeeded([...keys, missing, abbreviated, keys.first]);
    expect(translated, [...rows.reversed, missing, abbreviated, rows.last]);
    final tag = GalleryTag(tagData: keys.last);
    final artist = GalleryTag(tagData: abbreviated);
    final language = GalleryTag(tagData: const TagData(namespace: 'language', key: 'english'));
    const temp = TagData(namespace: 'temp', key: 'key0');
    final unknown = GalleryTag(tagData: temp);
    final groups = LinkedHashMap.of({
      'group': [tag],
      'a': [artist],
      'language': [language],
      'temp': [unknown],
    });
    await service.translateTagsIfNeeded(groups);
    expect(groups.keys, ['group', 'a', 'language', 'temp']);
    expect(tag.tagData, other);
    expect(artist.tagData, rows.first);
    expect(language.tagData, english);
    expect(unknown.tagData, same(temp));

    final counts = List.generate(201, (i) => TagCountData(namespaceWithKey: 'artist:key$i', count: i));
    await TagCountDao.replaceTagCount(counts);
    await expectLater(TagCountDao.replaceTagCount([...counts, counts.first]), throwsA(isA<SqliteException>()));
    expect(await appDb.select(appDb.tagCount).get(), unorderedEquals(counts));
  });
}
