# Replaces malcontent's own top-level meson.build in the Flatpak: only the part of libmalcontent that reads and follows
# the parental controls, without the user management (accountsservice), PAM, polkit, the daemons and the interfaces.
project('malcontent', 'c', version: '0.14.0', meson_version: '>= 1.3.0', default_options: ['c_std=gnu11'])

gnome = import('gnome')
pkgconfig = import('pkgconfig')
includedir = get_option('prefix') / get_option('includedir') / 'malcontent-0' / 'libmalcontent'

config_h = configuration_data()
config_h.set_quoted('GETTEXT_PACKAGE', 'malcontent')
config_h.set_quoted('PACKAGE_LOCALE_DIR', get_option('prefix') / get_option('localedir'))
config_h.set_quoted('VERSION', meson.project_version())
configure_file(output: 'config.h', configuration: config_h)
root_inc = include_directories('.')

sources = files(
  'libmalcontent/app-filter.c',
  'libmalcontent/init.c',
  'libmalcontent/manager.c',
  'libmalcontent/session-limits.c',
  'libmalcontent/web-filter.c',
)
headers = files(
  'libmalcontent/app-filter.h',
  'libmalcontent/malcontent.h',
  'libmalcontent/manager.h',
  'libmalcontent/session-limits.h',
  'libmalcontent/web-filter.h',
)
deps = [dependency('gio-2.0'), dependency('gio-unix-2.0'), dependency('glib-2.0'), dependency('gobject-2.0')]

subdir('libmalcontent')
