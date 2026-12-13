import 'dart:io' as io;
import 'dart:collection';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:get/get.dart';
import 'package:jhentai/src/database/dao/tag_dao.dart';
import 'package:jhentai/src/enum/eh_namespace.dart';
import 'package:jhentai/src/extension/dio_exception_extension.dart';
import 'package:jhentai/src/network/eh_request.dart';
import 'package:jhentai/src/service/local_config_service.dart';
import 'package:jhentai/src/service/tag_search_order_service.dart';
import 'package:jhentai/src/service/path_service.dart';
import 'package:jhentai/src/setting/preference_setting.dart';
import 'package:jhentai/src/widget/loading_state_indicator.dart';
import 'package:path/path.dart';
import 'package:retry/retry.dart';

import '../database/database.dart';
import '../enum/config_enum.dart';
import '../model/gallery_tag.dart';
import 'jh_service.dart';
import 'log.dart';

typedef TagAutoCompletionMatch = ({
  String searchText,
  int matchStart,
  int matchEnd,
  TagData tagData,
  String? operator,
  ({int start, int end})? namespaceMatch,
  ({int start, int end})? translatedNamespaceMatch,
  ({int start, int end})? keyMatch,
  ({int start, int end})? tagNameMatch,
  double score,
});

TagTranslationService tagTranslationService = TagTranslationService();

class TagTranslationService with JHLifeCircleBeanErrorCatch implements JHLifeCircleBean {
  final String downloadUrl = 'https://fastly.jsdelivr.net/gh/EhTagTranslation/DatabaseReleases/db.html.json';
  late final String savePath;

  Rx<LoadingState> loadingState = LoadingState.idle.obs;
  RxnString timeStamp = RxnString(null);
  RxString downloadProgress = RxString('0 MB');

  bool get isReady => preferenceSetting.enableTagZHTranslation.isTrue && (loadingState.value == LoadingState.success || timeStamp.value != null);

  @override
  List<JHLifeCircleBean> get initDependencies => super.initDependencies..add(localConfigService);

  @override
  Future<void> doInitBean() async {
    savePath = join(pathService.getVisibleDir().path, 'tag_translation.json');

    localConfigService
        .read(configKey: ConfigEnum.tagTranslationServiceLoadingState)
        .then((value) => loadingState.value = LoadingState.values[value != null ? int.parse(value) : 0]);

    localConfigService.read(configKey: ConfigEnum.tagTranslationServiceTimestamp).then((value) => timeStamp.value = value);
  }

  @override
  Future<void> doAfterBeanReady() async {
    if (isReady) {
      fetchDataFromGithub();
    }
  }

  Future<void> fetchDataFromGithub() async {
    if (preferenceSetting.enableTagZHTranslation.isFalse) {
      return;
    }
    if (loadingState.value == LoadingState.loading) {
      return;
    }

    log.info('Fetch tag translation data from github');

    loadingState.value = LoadingState.loading;
    downloadProgress.value = '0 MB';

    /// download translation metadata
    try {
      await retry(
        () => ehRequest.download(
          url: downloadUrl,
          path: savePath,
          receiveTimeout: 10 * 60 * 1000,
          onReceiveProgress: (count, total) => downloadProgress.value = '${(count / 1024 / 1024).toStringAsFixed(2)} MB',
        ),
        maxAttempts: 5,
        onRetry: (error) => log.warning('Download tag translation data failed, retry.'),
      );
    } on DioException catch (e) {
      log.error('Download tag translation data failed after 5 times', e.errorMsg);
      loadingState.value = LoadingState.error;
      await localConfigService.write(configKey: ConfigEnum.tagTranslationServiceLoadingState, value: loadingState.value.index.toString());
      return;
    }

    log.info('Tag translation data downloaded');

    final previous = timeStamp.value;
    final String newTimeStamp;
    try {
      final parsed = await compute(
        (source) => parseTranslations(io.File(source.path).readAsStringSync(), source.timestamp),
        (path: savePath, timestamp: previous),
      );
      newTimeStamp = parsed.timestamp;
      if (newTimeStamp == previous) {
        log.info('Tag translation data is up to date, timestamp: $previous');
        loadingState.value = LoadingState.success;
        io.File(savePath).delete();
        return;
      }

      timeStamp.value = null;
      await TagDao.replaceTags(parsed.tags);
    } catch (e, stack) {
      log.error('Import tag translation data failed', e, stack);
      timeStamp.value = previous;
      loadingState.value = LoadingState.error;
      await localConfigService.write(configKey: ConfigEnum.tagTranslationServiceLoadingState, value: loadingState.value.index.toString());
      return;
    }
    timeStamp.value = newTimeStamp;
    loadingState.value = LoadingState.success;

    await localConfigService.write(configKey: ConfigEnum.tagTranslationServiceLoadingState, value: loadingState.value.index.toString());
    await localConfigService.write(configKey: ConfigEnum.tagTranslationServiceTimestamp, value: newTimeStamp);

    io.File(savePath).delete();
    log.info('Update tag translation database success, timestamp: $timeStamp');
  }

  static ({String timestamp, List<TagData> tags}) parseTranslations(String json, String? current) {
    final Map dataMap = jsonDecode(json);
    final Map head = dataMap['head'] as Map;
    final Map committer = head['committer'] as Map;
    final String timestamp = committer['when'] as String;
    final List dataList = dataMap['data'] as List;
    if (timestamp == current) {
      return (timestamp: timestamp, tags: <TagData>[]);
    }
    final namePattern = RegExp(r'.*>(.+)<.*');
    List<TagData> tagList = [];
    for (final data in dataList) {
      String namespace = data['namespace'];
      final translatedNamespace = EHNamespace.findNameSpaceFromDescOrAbbr(namespace)?.chineseDesc;
      Map tags = data['data'] as Map;
      tags.forEach((key, value) {
        String fullTagName = value['name'];
        String tagName = namePattern.firstMatch(fullTagName)!.group(1)!;
        String intro = value['intro'];
        String links = value['links'];
        tagList.add(TagData(
          namespace: namespace,
          key: key as String,
          translatedNamespace: translatedNamespace,
          tagName: tagName,
          fullTagName: fullTagName,
          intro: intro,
          links: links,
        ));
      });
    }
    return (timestamp: timestamp, tags: tagList);
  }

  /// won't translate keys
  Future<void> translateTagsIfNeeded(LinkedHashMap<String, List<GalleryTag>> tags) async {
    if (!isReady) {
      return;
    }

    final translations = await TagDao.translationsForKeys(tags.values.expand((group) => group).map((tag) => tag.tagData.key));
    tags.forEach((namespace, group) {
      final name = EHNamespace.findNameSpaceFromDescOrAbbr(namespace)?.desc ?? namespace;
      for (final tag in group) {
        tag.tagData = translations[(name, tag.tagData.key)] ?? tag.tagData;
      }
    });
  }

  Future<List<TagData>> translateTagDatasIfNeeded(List<TagData> tags) async {
    if (!isReady) {
      return [];
    }

    final translations = await TagDao.translationsForKeys(tags.map((tag) => tag.key));
    return [for (final tag in tags) translations[(tag.namespace, tag.key)] ?? tag];
  }

  Future<TagData?> getTagTranslation(String namespace, String key) async {
    List<TagData> list = await TagDao.selectTagByNamespaceAndKey(namespace, key);
    return list.isNotEmpty ? list.first : null;
  }

  Future<List<TagAutoCompletionMatch>> searchTags(String searchText, {int? limit}) async {
    // - ~ before a term are search operators, the effective key is what follows them;
    // quoted content is treated literally so operator-like chars inside quotes are kept.
    // xy:"ab cd ef"    xy:"ab cd ef...       [-~]?(\S+?):"([^"]+)"?
    // "ab cd ef"       "ab cd ef...          [-~]?"([^"]+)"?
    // xy:ab                                  [-~]?(\S+?):(\S+)
    // abcd                                   [-~]?(\S+)
    List<RegExpMatch> matches =
        RegExp(r'[-~]?(\S+?):"([^"]+)"?|[-~]?"([^"]+)"?|[-~]?(\S+?):(\S+)|[-~]?(\S+)').allMatches(searchText.toLowerCase()).toList();
    if (matches.isEmpty) {
      return [];
    }

    List<TagAutoCompletionMatch> results = [];
    final seen = <TagData>{};

    List<({String? sNamespace, String sKey, int matchStart, int matchEnd})> searchList = matches.map((match) {
      int matchStart = match.start;
      int matchEnd = match.end;
      String? sNamespace = match.group(1) ?? match.group(4);
      // group 2/3 are quoted content; group 5/6 are the bare keys of the 3rd/4th alternatives
      String sKey = match.group(2) ?? match.group(3) ?? match.group(5) ?? match.group(6) ?? match.group(0)!;
      return (sNamespace: sNamespace, sKey: sKey, matchStart: matchStart, matchEnd: matchEnd);
    }).toList();

    for (int i = 0; i < searchList.length; i++) {
      String searchTextMerged = searchList.sublist(i).map((e) => e.sNamespace != null ? '${e.sNamespace}:${e.sKey}' : e.sKey).join(' ');
      int colonIndex = searchTextMerged.indexOf(':');
      String? sNameSpaceMerged = colonIndex != -1 ? searchTextMerged.substring(0, colonIndex) : null;
      if (EHNamespace.findNameSpaceFromDescOrAbbr(sNameSpaceMerged) != null) {
        sNameSpaceMerged = EHNamespace.findNameSpaceFromDescOrAbbr(sNameSpaceMerged)!.desc;
      }
      String sKeyMerged = searchTextMerged.substring(colonIndex + 1);

      if (sKeyMerged.length <= 1 && GetUtils.hasMatch(sKeyMerged, r'^\w+$')) {
        continue;
      }

      List<TagData> tags;
      List<TagCountData>? counts;
      if (tagSearchOrderOptimizationService.isReady) {
        tags = sNameSpaceMerged != null ? await TagDao.searchFullTags(sNameSpaceMerged, '%$sKeyMerged%') : await TagDao.searchTags('%$sKeyMerged%');
        counts = await TagCountDao.batchSelectTagCount(tags.map((tag) => '${tag.namespace}:${tag.key}').toList());
      } else {
        tags = sNameSpaceMerged != null
            ? await TagDao.searchFullTagsIncludeIntro(sNameSpaceMerged, '%$sKeyMerged%')
            : await TagDao.searchTagsIncludeIntro('%$sKeyMerged%');
      }
      final matches = rankTags(searchText, searchList[i].matchStart, searchList[i].matchEnd, sNameSpaceMerged, sKeyMerged, tags, counts, seen);
      results.addAll(matches);
      seen.addAll(tags);
    }

    return limit == null ? results : results.take(limit).toList();
  }

  /// https://github.com/EhTagTranslation/EhSyringe/blob/15a8ec2a8e52d8730099ec2193cf66bb0a2721ca/src/plugin/suggest.ts#L57
  static List<TagAutoCompletionMatch> rankTags(String searchText, int matchStart, int matchEnd, String? sNamespace,
      String sKey, List<TagData> tags, List<TagCountData>? counts, Set<TagData> seen) {
    const namespaceScoreMap = <EHNamespace, double>{
      EHNamespace.other: 10,
      EHNamespace.female: 9,
      EHNamespace.male: 8.5,
      EHNamespace.mixed: 8,
      EHNamespace.parody: 3.3,
      EHNamespace.character: 2.8,
      EHNamespace.artist: 2.5,
      EHNamespace.cosplayer: 2.4,
      EHNamespace.group: 2.2,
      EHNamespace.language: 2,
      EHNamespace.reclass: 1,
      EHNamespace.temp: 0.1,
      EHNamespace.rows: 0,
    };
    double? weight(TagData tag) => namespaceScoreMap[EHNamespace.findNameSpaceFromDescOrAbbr(tag.namespace)];
    final firstChar = searchText.characters.skip(matchStart).first;
    final operator = firstChar == '-' || firstChar == '~' ? firstChar : null;
    final lower = sKey.toLowerCase();
    int byScore(TagAutoCompletionMatch a, TagAutoCompletionMatch b) => b.score.compareTo(a.score);

    TagAutoCompletionMatch match(TagData tagData, double score, int keyIndex, int tagNameIndex) {
      return (
        searchText: searchText,
        matchStart: matchStart,
        matchEnd: matchEnd,
        tagData: tagData,
        operator: operator,
        score: score,
        namespaceMatch: sNamespace != null ? (start: 0, end: tagData.namespace.length) : null,
        translatedNamespaceMatch: sNamespace != null ? (start: 0, end: tagData.translatedNamespace!.length) : null,
        keyMatch: keyIndex != -1 ? (start: keyIndex, end: keyIndex + sKey.length) : null,
        tagNameMatch: tagNameIndex != -1 ? (start: tagNameIndex, end: tagNameIndex + sKey.length) : null,
      );
    }

    final frequencies = <String, int>{};
    for (final count in counts ?? const <TagCountData>[]) {
      frequencies.putIfAbsent(count.namespaceWithKey, () => count.count);
    }
    final matches = tags.map((tagData) {
      final keyIndex = tagData.key.indexOf(lower);
      final tagNameIndex = tagData.tagName?.indexOf(counts == null ? sKey : lower) ?? -1;
      if (counts != null) {
        final count = frequencies['${tagData.namespace}:${tagData.key}'] ?? 0;
        return match(tagData, count.toDouble(), keyIndex, tagNameIndex);
      }
      double score = 0;
      if (keyIndex != -1) {
        score += weight(tagData)! * (sKey.length + 1) / tagData.key.length * (keyIndex == 0 ? 2 : 1);
      }

      if (tagNameIndex != -1) {
        score += weight(tagData)! * (sKey.length + 1) / tagData.tagName!.length * (tagNameIndex == 0 ? 2 : 1);
      }

      bool introContains = tagData.intro?.contains(lower) ?? false;
      if (introContains) {
        score += weight(tagData)! * (sKey.length + 1) / tagData.intro!.length * 0.5;
      }
      return match(tagData, score, keyIndex, tagNameIndex);
    }).where((m) => !seen.contains(m.tagData)).toList();
    return matches..sort(byScore);
  }
}
