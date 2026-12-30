// The Spark-F, Forge OS's logo (packages/forge-start/art/scene.svg), on its
// dark tile as the design's panel has it. Its colours are the logo's own,
// not the theme's.

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

const sparkTile = Color(0xFF263560);

const _spark = '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100">'
    '<g fill="#f2efea"><rect x="26" y="22" width="13" height="58" rx="3"/><rect x="26" y="22" width="46" height="13" rx="3"/>'
    '<rect x="26" y="45" width="30" height="12" rx="3"/></g><circle cx="68" cy="51" r="7" fill="#ff6a1a"/></svg>';

class SparkMark extends StatelessWidget {
  const SparkMark({super.key, this.width = 32, this.height = 30, this.open = false});
  final double width, height;

  /// The start menu is up.
  final bool open;

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: height,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: open ? Color.alphaBlend(Colors.white.withValues(alpha: 0.18), sparkTile) : sparkTile, borderRadius: BorderRadius.circular(height / 2)),
        child: SvgPicture.string(_spark, width: height * 26 / 30, height: height * 26 / 30),
      );
}
