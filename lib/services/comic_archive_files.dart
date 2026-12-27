import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:reader/utils/platform_capabilities.dart';

class PickedComicArchive {
  const PickedComicArchive({
    required this.path,
    required this.name,
    this.temporary,
  });

  final String path;
  final String name;
  final FileSystemEntity? temporary;

  Future<void> dispose() => ComicArchiveFiles.deleteTemporary(temporary);
}

class ComicArchiveFiles {
  ComicArchiveFiles._();

  static Future<void> deleteTemporary(FileSystemEntity? target) async {
    if (target == null) return;
    try {
      await target.delete(recursive: target is Directory);
    } on FileSystemException {
      // 系统可能已回收临时文件，清理失败不改变导入或导出结果。
    }
  }

  static const MethodChannel _channel = MethodChannel(
    'easy_copy/comic_archive',
  );
  static const XTypeGroup _archives = XTypeGroup(
    label: '漫画压缩包',
    extensions: <String>['zip', 'cbz'],
    // CBZ 没有通用的系统类型，文件内容交给 ComicArchive.inspect 校验。
    uniformTypeIdentifiers: <String>['public.data'],
  );
  static const XTypeGroup _zip = XTypeGroup(
    label: 'ZIP 压缩包',
    extensions: <String>['zip'],
  );

  static Future<PickedComicArchive?> pick() async {
    if (Platform.isAndroid) {
      final Map<String, dynamic>? picked = await _channel
          .invokeMapMethod<String, dynamic>('pick');
      if (picked == null) return null;
      final path = picked['path'] as String;
      return PickedComicArchive(
        path: path,
        name: picked['name'] as String,
        temporary: File(path).parent,
      );
    }

    final XFile? picked = await openFile(
      acceptedTypeGroups: const <XTypeGroup>[_archives],
    );
    if (picked == null) return null;
    return PickedComicArchive(
      path: picked.path,
      name: picked.name,
      // UIDocumentPicker 的 import 返回副本，父目录与其他导入共享。
      temporary: Platform.isIOS ? File(picked.path) : null,
    );
  }

  static Future<bool> save(String sourcePath, String suggestedName) async {
    final String name = suggestedName.toLowerCase().endsWith('.zip')
        ? suggestedName
        : '$suggestedName.zip';
    if (Platform.isIOS) {
      // 文档选择器以源文件名作为默认导出名称。
      return await PlatformCapabilities.iosChannel.invokeMethod<bool>(
            'exportArchive',
            sourcePath,
          ) ==
          true;
    }
    if (Platform.isAndroid) {
      return (await _channel.invokeMethod<bool>('save', <String, String>{
        'sourcePath': sourcePath,
        'suggestedName': name,
      }))!;
    }

    final FileSaveLocation? location = await getSaveLocation(
      suggestedName: name,
      acceptedTypeGroups: const <XTypeGroup>[_zip],
    );
    if (location == null) return false;
    await XFile(sourcePath, mimeType: 'application/zip').saveTo(location.path);
    return true;
  }
}
