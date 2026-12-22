/// Explicit source selection keeps numeric work titles separate from IDs.
library;

enum VideoManualIdentitySource {
  mal('mal', 'anime', <String>{'myanimelist.net'}),
  anidb('anidb', 'anime', <String>{'anidb.net'}),
  bangumi('bangumi', 'subject', <String>{'bgm.tv', 'bangumi.tv', 'chii.in'}),
  tmdbMovie('tmdb:movie', 'movie', <String>{'themoviedb.org'}),
  tmdbTv('tmdb:tv', 'tv', <String>{'themoviedb.org'});

  const VideoManualIdentitySource(this.prefix, this.path, this.hosts);
  final String prefix;
  final String path;
  final Set<String> hosts;
}

String videoManualIdentityQuery(
  String input,
  VideoManualIdentitySource source,
) {
  final String query = input.trim();
  final String prefix = source.prefix;
  if (RegExp(r'^[0-9]+$').hasMatch(query) && (int.tryParse(query) ?? 0) > 0) {
    return '$prefix=$query';
  }
  final Uri? uri = Uri.tryParse(
    query.contains('://') ? query : 'https://$query',
  );
  if (uri == null || (uri.scheme != 'https' && uri.scheme != 'http')) {
    throw const FormatException('Invalid work ID');
  }
  final List<String> path = uri.pathSegments;
  final String host = uri.host.replaceFirst(RegExp(r'^www\.'), '');
  if (!source.hosts.contains(host) ||
      path.length < 2 ||
      path.first != source.path) {
    throw const FormatException('Work link does not match selected source');
  }
  final String id =
      source == VideoManualIdentitySource.tmdbTv ||
          source == VideoManualIdentitySource.tmdbMovie
      ? path[1].split('-').first
      : path[1];
  if (!RegExp(r'^[0-9]+$').hasMatch(id) || (int.tryParse(id) ?? 0) <= 0) {
    throw const FormatException('Invalid work ID');
  }
  return '$prefix=$id';
}
