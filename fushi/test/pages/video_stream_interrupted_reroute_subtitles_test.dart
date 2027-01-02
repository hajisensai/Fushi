import 'video_stream_interrupted_reroute_test.dart'
    show StreamReroutePart, videoStreamInterruptedRerouteTests;

/// 断流恢复途中的字幕选择。
void main() => videoStreamInterruptedRerouteTests(StreamReroutePart.subtitles);
