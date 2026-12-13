import 'package:collection/collection.dart';
import 'package:drift/drift.dart';
import 'package:jhentai/src/database/database.dart';

part 'tag_count_dao.dart';

class TagDao {
  static Future<List<TagData>> selectTagByNamespaceAndKey(String namespace, String key) async {
    return (appDb.select(appDb.tag)..where((tag) => tag.namespace.equals(namespace) & tag.key.equals(key))).get();
  }

  static Future<List<TagData>> selectTagsByKey(String key) {
    return (appDb.select(appDb.tag)..where((tag) => tag.key.equals(key))).get();
  }

  static Future<List<TagData>> selectAllTags() {
    return (appDb.select(appDb.tag)).get();
  }

  static Future<List<TagData>> searchFullTags(String namespacePattern, String keyPattern) {
    return (appDb.select(appDb.tag)
          ..where((tag) =>
              (tag.namespace.equals(namespacePattern.toLowerCase()) | tag.translatedNamespace.equals(namespacePattern)) &
              (tag.key.like(keyPattern.toLowerCase()) | tag.tagName.like(keyPattern))))
        .get();
  }

  static Future<List<TagData>> searchFullTagsIncludeIntro(String namespacePattern, String keyPattern) {
    return (appDb.select(appDb.tag)
          ..where((tag) =>
              (tag.namespace.equals(namespacePattern.toLowerCase()) | tag.translatedNamespace.equals(namespacePattern)) &
              (tag.key.like(keyPattern.toLowerCase()) | tag.tagName.like(keyPattern) | tag.intro.like(keyPattern.toLowerCase()))))
        .get();
  }

  static Future<List<TagData>> searchTags(String pattern) {
    return (appDb.select(appDb.tag)..where((tag) => tag.key.like(pattern) | tag.tagName.like(pattern))).get();
  }

  static Future<List<TagData>> searchTagsIncludeIntro(String pattern) {
    return (appDb.select(appDb.tag)..where((tag) => tag.key.like(pattern) | tag.tagName.like(pattern) | tag.intro.like(pattern))).get();
  }

  // Use idx_key for the batch query, then match the exact (namespace, key) pair.
  static Future<Map<(String, String), TagData>> translationsForKeys(Iterable<String> keys) async {
    final translations = <(String, String), TagData>{};
    for (final batch in keys.toSet().slices(200)) {
      final rows = await (appDb.select(appDb.tag)..where((tag) => tag.key.isIn(batch))).get();
      for (final row in rows) {
        translations[(row.namespace, row.key)] = row;
      }
    }
    return translations;
  }

  static Future<void> replaceTags(List<TagData> tags) => _replaceTagRows(appDb.tag, tags, 1000);
}

Future<void> _replaceTagRows<T extends Table, D>(TableInfo<T, D> table, List<Insertable<D>> rows, int batchSize) {
  return appDb.transaction(() async {
    await appDb.delete(table).go();
    for (final batch in rows.slices(batchSize)) {
      await appDb.batch((b) => b.insertAll(table, batch));
      // Yield between batches so a large import does not block the event queue for the whole transaction.
      await Future<void>.delayed(Duration.zero);
    }
  });
}
