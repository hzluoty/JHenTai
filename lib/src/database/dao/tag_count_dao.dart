part of 'tag_dao.dart';

class TagCountDao {
  static Future<void> replaceTagCount(List<TagCountData> rows) => _replaceTagRows(appDb.tagCount, rows, 200);

  static Future<List<TagCountData>> batchSelectTagCount(List<String> namespaceWithKeys) {
    return (appDb.select(appDb.tagCount)..where((tbl) => tbl.namespaceWithKey.isIn(namespaceWithKeys))).get();
  }

  static Future<int> insertTagCount(TagCountData tagCountData) {
    return appDb.into(appDb.tagCount).insert(tagCountData);
  }

  static Future<int> deleteAllTagCount() {
    return appDb.delete(appDb.tagCount).go();
  }
}
