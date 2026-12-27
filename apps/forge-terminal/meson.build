project('forge-terminal', 'c',
  version: '2.0.0',
  license: 'GPL-3.0-or-later',
  default_options: ['c_std=c11', 'warning_level=2'])

# gtk4-layer-shell first: it has to be linked before libwayland-client.
layer = dependency('gtk4-layer-shell-0')
gtk = dependency('gtk4')
vte = dependency('vte-2.91-gtk4')
json = dependency('json-glib-1.0')
epoxy = dependency('epoxy')
gdkpixbuf = dependency('gdk-pixbuf-2.0')
m = meson.get_compiler('c').find_library('m', required: false)

add_project_arguments('-DFORGE_VERSION="@0@"'.format(meson.project_version()),
  '-DFORGE_TERMINAL_DATADIR="@0@"'.format(get_option('prefix') / get_option('datadir') / 'forge-terminal'),
  language: 'c')

theme = static_library('forge-theme', 'src/theme.c', dependencies: [gtk, json, m])
meniscus = static_library('meniscus', 'src/meniscus.c',
  dependencies: [epoxy, m, dependency('glib-2.0'), gtk, json])
meniscus_logos = static_library('meniscus-logos', 'src/meniscus-logos.c',
  dependencies: [m, dependency('glib-2.0')])

meniscus_gl = static_library('meniscus-gl', 'src/meniscus-gl.c',
  dependencies: [epoxy, m, dependency('glib-2.0')])

executable('forge-terminal', 'src/main.c',
  link_with: [theme, meniscus, meniscus_gl, meniscus_logos],
  dependencies: [layer, gtk, vte, json, m],
  install: true)

meniscus_cli = executable('meniscus', 'src/meniscus-cli.c',
  link_with: [meniscus_gl, meniscus_logos],
  dependencies: [dependency('glib-2.0'), json, epoxy, m],
  install: true)

install_data('data/org.forgeos.terminal.desktop', install_dir: get_option('datadir') / 'applications')
install_data('data/org.forgeos.meniscus.desktop', install_dir: get_option('datadir') / 'applications')
install_subdir('data/icons/hicolor', install_dir: get_option('datadir') / 'icons')
install_data(['data/fonts/MartianMono.ttf', 'data/fonts/MartianMono-OFL.txt'],
  install_dir: get_option('datadir') / 'forge-terminal' / 'fonts')

test_theme = executable('test-theme', 'tests/test-theme.c', link_with: theme, dependencies: [gtk, json, m])
# The palette vectors are shared with forge-theme-sync and Forge Code
# (docs/terminal-palette.md).
test('theme and settings', test_theme,
  env: ['FORGE_PALETTE_VECTORS=' + meson.current_source_dir() / 'tests' / 'palette-vectors.json'])

meniscus_shot = executable('meniscus-shot', 'tests/meniscus-shot.c',
  link_with: meniscus_gl,
  dependencies: [epoxy, gtk, gdkpixbuf, m],
  install: false)

test('meniscus renderer', meniscus_shot, args: ['--check'])

test_meniscus = executable('test-meniscus', 'tests/test-meniscus.c',
  link_with: [meniscus, meniscus_gl, meniscus_logos],
  dependencies: [epoxy, gtk, json, m],
  install: false)
test('meniscus palettes', test_meniscus)
