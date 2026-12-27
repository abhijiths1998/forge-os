// A lookup, off the window's thread, with a preview of each icon as it will
// be installed.
import 'dart:isolate';
import 'dart:typed_data';

import 'core/fetch.dart';
import 'core/icons.dart';
import 'core/site.dart';

class Found {
  Found(this.site, this.previews, this.fallback);
  final SiteInfo site;

  /// One for each of [site]'s icons.
  final List<Uint8List> previews;

  /// The icon when there is none.
  final Uint8List fallback;
}

Future<Found> findSite(Uri url, bool allowHttp) => Isolate.run(() async {
      final site = await lookUp(url, Fetcher(allowHttp: allowHttp));
      return Found(
        site,
        [for (final i in site.icons) encodePng(composeIcon(decodePicture(Uint8List.fromList(i.png))!))],
        encodePng(defaultIcon()),
      );
    });
