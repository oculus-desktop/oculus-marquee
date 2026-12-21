project(
    'com.oculusdesktop.Marquee',
    'vala', 'c',
    version: '0.3.0',
    license: 'GPL-3.0-or-later',
    meson_version: '>= 1.1'
)

app_id = meson.project_name()

gnome = import('gnome')
i18n = import('i18n')
cc = meson.get_compiler('c')
valac = meson.get_compiler('vala')

glib_dep = dependency('glib-2.0', version: '>= 2.80')
gobject_dep = dependency('gobject-2.0')
gio_dep = dependency('gio-2.0')
gio_unix_dep = dependency('gio-unix-2.0')
gtk_dep = dependency('gtk4', version: '>= 4.14')
adw_dep = dependency('libadwaita-1', version: '>= 1.6')
granite_dep = dependency('granite-9')
gst_dep = dependency('gstreamer-1.0', version: '>= 1.24')
gst_app_dep = dependency('gstreamer-app-1.0')
whisper_dep = dependency('whisper')
ggml_deps = [cc.find_library('ggml'), cc.find_library('ggml-base')]
soup_dep = dependency('libsoup-3.0')
json_dep = dependency('json-glib-1.0')
webkit_dep = dependency('webkitgtk-6.0')
posix_dep = valac.find_library('posix')
math_dep = cc.find_library('m')
whisper_shim_vapi = valac.find_library('whisper-shim', dirs: meson.current_source_dir() / 'vapi')

subdir('vapi')

config = configuration_data()
config.set_quoted('APP_ID', app_id)
config.set_quoted('VERSION', meson.project_version())
config.set_quoted('GETTEXT_PACKAGE', app_id)
config.set_quoted('LOCALEDIR', get_option('prefix') / get_option('localedir'))
configure_file(output: 'config.h', configuration: config)
config_vapi = valac.find_library('config', dirs: meson.current_source_dir() / 'vapi')

add_project_arguments(
    '-I' + meson.current_build_dir(),
    '-I' + meson.current_source_dir() / 'src',
    '-include', meson.current_build_dir() / 'config.h',
    '-DG_LOG_DOMAIN="marquee"',
    language: 'c'
)

subdir('data')
subdir('src')
subdir('tests')
subdir('po')

gnome.post_install(
    glib_compile_schemas: true,
    gtk_update_icon_cache: true,
    update_desktop_database: true
)
