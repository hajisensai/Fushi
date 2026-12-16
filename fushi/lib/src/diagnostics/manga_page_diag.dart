// 内存采样探针（[PreviousExitLog.startMemorySampling]）：漫画页图服务的窗口汇总。
//
// 拍板台 rResx7cznQ（iOS 4K 图集「退出重进后再也打不开、崩溃前黑屏冒紫色方框」）：反馈附的日志
// 里有内存采样（rss / img= / 内存压力次数），但没有一个字说明漫画页图当时是怎么交给 WebView 的
// ——交的是降采样 JPEG 还是 4K 原图、一张多大、同时在飞几张、读头认出多少像素。没有这些就分不清
// 是「降采样没生效、原图整块过平台通道」还是别的路径吃光内存，于是先把证据补齐，下个 debug 版
// 让用户复现一次带回来。
//
// 读数跟内存采样一起落进「上次进程没有走正常退出」的时间轴（崩溃 / 被系统杀之后仍在），格式：
// `mpg=[n=6 fit=2 raw=4(nofit=1 fail=1) src=96MB/max24MB out=30MB/max18MB maxpx=3840x5400 peak=3 now=1]`
//
// * `n` 窗口内服务的页数，`fit` 交出降采样 JPEG 的页，`raw` 交出原图的页（`nofit` = URL 没带
//   `fit=`、`fail` = 降采样抛错退回原图的次数）；
// * `src` / `out` 窗口内读入的原图字节与交给 WebView 的字节（合计 / 单页最大）；
// * `maxpx` 读头认出的最大原图尺寸；`peak` 窗口内同时在飞的页请求峰值，`now` 采样那一刻在飞数
//   （采样撞上杀进程时，这个数就是死前正在处理的页数）。
//
// 只含计数与字节数，不含书名 / 路径 / 页文件名，可原样随反馈上传。

import 'dart:math' as math;

import 'package:flutter/foundation.dart' show visibleForTesting;

/// 一页页图请求的结局（[MangaPageDiag.notePage]）。
enum MangaPageServe { fitted, raw }

abstract final class MangaPageDiag {
  static int _pages = 0;
  static int _fitted = 0;
  static int _raw = 0;
  static int _rawNoFit = 0;
  static int _fitFailed = 0;
  static int _srcTotal = 0;
  static int _srcMax = 0;
  static int _outTotal = 0;
  static int _outMax = 0;
  static int _maxWidth = 0;
  static int _maxHeight = 0;
  static int _maxPixels = 0;
  static int _active = 0;
  static int _peak = 0;

  /// 一页页图请求开始（与 [end] 成对，放 try / finally）。
  static void begin() {
    _active++;
    if (_active > _peak) _peak = _active;
  }

  static void end() {
    if (_active > 0) _active--;
  }

  /// 这一页服务完了：[sourceBytes] 读入的原图字节（没读过记 0），[servedBytes] 交给 WebView
  /// 的字节，[noFitParam] = URL 没带 `fit=`。
  static void notePage({
    required MangaPageServe kind,
    required int sourceBytes,
    required int servedBytes,
    bool noFitParam = false,
  }) {
    _pages++;
    if (kind == MangaPageServe.fitted) {
      _fitted++;
    } else {
      _raw++;
      if (noFitParam) _rawNoFit++;
    }
    _srcTotal += sourceBytes;
    _srcMax = math.max(_srcMax, sourceBytes);
    _outTotal += servedBytes;
    _outMax = math.max(_outMax, servedBytes);
  }

  /// 降采样抛错、退回原图。
  static void noteFitFailed() => _fitFailed++;

  /// 读头认出的原图尺寸。
  static void noteHead(int width, int height) {
    final int pixels = width * height;
    if (pixels > _maxPixels) {
      _maxPixels = pixels;
      _maxWidth = width;
      _maxHeight = height;
    }
  }

  /// 取走窗口并清零；窗口里没有页图请求且没有在飞的返回 null。`peak` 与 `now` 的起点是
  /// 当前在飞数（跨窗口仍在飞的请求不丢）。
  static String? probe() {
    if (_pages == 0 && _active == 0 && _fitFailed == 0) return null;
    final String line =
        'mpg=[n=$_pages fit=$_fitted raw=$_raw(nofit=$_rawNoFit fail=$_fitFailed) '
        'src=${_mb(_srcTotal)}/max${_mb(_srcMax)} out=${_mb(_outTotal)}/max${_mb(_outMax)}'
        '${_maxPixels > 0 ? ' maxpx=${_maxWidth}x$_maxHeight' : ''} '
        'peak=$_peak now=$_active]';
    _clearWindow();
    return line;
  }

  static String _mb(int bytes) => '${bytes >> 20}MB';

  /// 清窗口计数；在飞数跨窗口保留，`peak` 的起点就是它。
  static void _clearWindow() {
    _pages = 0;
    _fitted = 0;
    _raw = 0;
    _rawNoFit = 0;
    _fitFailed = 0;
    _srcTotal = 0;
    _srcMax = 0;
    _outTotal = 0;
    _outMax = 0;
    _maxWidth = 0;
    _maxHeight = 0;
    _maxPixels = 0;
    _peak = _active;
  }

  /// 全部清零（测试用）。
  @visibleForTesting
  static void resetForTest() {
    _active = 0;
    _clearWindow();
  }
}
