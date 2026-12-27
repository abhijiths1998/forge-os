project('meniscus', 'c',
  version: '2.1.1',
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
  '-DMENISCUS_DATADIR="@0@"'.format(get_option('prefix') / get_option('datadir') / 'meniscus'),
  language: 'c')

theme = static_library('forge-theme', 'src/theme.c', dependencies: [gtk, json, m])
meniscus = static_library('meniscus', ['src/meniscus.c', 'src/meniscus-git.c'],
  dependencies: [epoxy, m, dependency('glib-2.0'), gtk, json])
meniscus_logos = static_library('meniscus-logos', 'src/meniscus-logos.c',
  dependencies: [m, dependency('glib-2.0')])

meniscus_gl = static_library('meniscus-gl', 'src/meniscus-gl.c',
  dependencies: [epoxy, m, dependency('glib-2.0')])

executable('meniscus', ['src/main.c', 'src/meniscus-cli.c'],
  link_with: [theme, meniscus, meniscus_gl, meniscus_logos],
  dependencies: [layer, gtk, vte, json, epoxy, m],
  install: true)
# The name it had until 2.0: shortcuts and settings made before still work.
install_symlink('forge-terminal', pointing_to: 'meniscus', install_dir: get_option('bindir'))

install_data('data/org.forgeos.meniscus.desktop', install_dir: get_option('datadir') / 'applications')
install_subdir('data/icons/hicolor', install_dir: get_option('datadir') / 'icons')
install_data(['data/fonts/MartianMono.ttf', 'data/fonts/MartianMono-OFL.txt'],
  install_dir: get_option('datadir') / 'meniscus' / 'fonts')

test_theme = executable('test-theme', 'tests/test-theme.c', link_with: theme, dependencies: [gtk, json, m])
test('theme and settings', test_theme)

meniscus_shot = executable('meniscus-shot', 'tests/meniscus-shot.c',
  link_with: meniscus_gl,
  dependencies: [epoxy, gtk, gdkpixbuf, m],
  install: false)

test('meniscus renderer', meniscus_shot, args: ['--check'])

test_meniscus = executable('test-meniscus', 'tests/test-meniscus.c',
  link_with: [meniscus, meniscus_gl, meniscus_logos, theme],
  dependencies: [epoxy, gtk, json, m],
  install: false)
test('meniscus palettes', test_meniscus,
  env: ['MENISCUS_DATADIR=' + meson.project_source_root() / 'data'])
