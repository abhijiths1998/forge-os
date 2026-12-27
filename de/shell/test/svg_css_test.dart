import 'package:flutter_test/flutter_test.dart';
import 'package:hearth_shell/services/svg_css.dart';

void main() {
  test('a style block goes onto the elements it names', () {
    final out = inlineSvgStyles('<svg><style>.a{fill:#fff} path{stroke:none}.b,#c{fill:#167abf}</style>'
        '<path class="a" d="M0"/><rect class="x b" style="opacity:1"/><g id="c"><path d="M1"/></g></svg>')!;
    expect(out, isNot(contains('<style')));
    expect(out, contains('<path class="a" d="M0" style="stroke:none;fill:#fff;"/>'));
    expect(out, contains('<rect class="x b" style="fill:#167abf;opacity:1"/>'));
    expect(out, contains('<g id="c" style="fill:#167abf;">'));
  });

  test('what it cannot follow is not drawn black', () {
    expect(inlineSvgStyles('<svg><style>g > path{fill:red}</style><path/></svg>'), isNull);
    expect(inlineSvgStyles('<svg><style>@media screen{.a{fill:red}}</style></svg>'), isNull);
    expect(inlineSvgStyles('<svg><path/></svg>'), '<svg><path/></svg>');
  });
}
