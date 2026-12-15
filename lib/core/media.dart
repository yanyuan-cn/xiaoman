import 'dart:io' show Platform;

import 'package:flutter/services.dart';

/// 相册原图操作（Android）。
///
/// file_picker 给的 path 是应用缓存副本，删它删不到相册里的原图。
/// 原始相册条目在 `PlatformFile.safHandle.uri` 里，这里交给原生
/// （`scripts/android/Gallery.kt`）用 MediaStore 删除；系统可能弹一次
/// 删除确认，用户确认成功才返回 true。
class GalleryMedia {
  GalleryMedia._();

  static const MethodChannel _ch = MethodChannel('xiaoman/media');

  /// 删除相册原图，成功返回 true。不支持或用户取消时返回 false。
  static Future<bool> deleteOriginal(String uri) async {
    if (!Platform.isAndroid) return false;
    try {
      final bool? ok = await _ch
          .invokeMethod<bool>('deleteImage', <String, Object?>{'uri': uri})
          .timeout(const Duration(seconds: 90));
      return ok == true;
    } catch (_) {
      return false;
    }
  }
}
