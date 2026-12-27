// How an emoji is drawn, everywhere. The colour font is named first: left to
// fallback, a text font that happens to have 😀 draws a black outline.
import 'package:flutter/painting.dart';

/// Colour emoji fonts, the preferred one first.
const emojiFamilies = ['Noto Color Emoji', 'Twemoji', 'Twitter Color Emoji', 'JoyPixels', 'Apple Color Emoji'];

TextStyle emojiStyle(double size, {double? height}) => TextStyle(
      fontFamily: emojiFamilies.first,
      fontFamilyFallback: emojiFamilies.sublist(1),
      fontSize: size,
      height: height,
    );
