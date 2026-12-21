# Everything but the entry point, shared with the tests
logic_sources = files(
    'ActivityClient.vala',
    'AllowlistStore.vala',
    'Account.vala',
    'Authorization.vala',
    'Models.vala',
    'ParentalControlService.vala',
    'Policy.vala',
    'Download.vala',
    'Recommender.vala',
    'Related.vala',
    'Speech.vala',
    'SpeechModel.vala',
    'Quality.vala',
    'YtDlpManager.vala'
)
ui_sources = files(
    'FamilyView.vala',
    'HistoryView.vala',
    'MainWindow.vala',
    'SignInView.vala',
    'ThumbnailLoader.vala',
    'VideoPlayerView.vala',
    'ViewHeader.vala',
    'VoiceSearch.vala'
)

logic_deps = [
    glib_dep, gobject_dep, gio_dep, gio_unix_dep, soup_dep, json_dep, posix_dep, math_dep, config_vapi
] + malcontent_dep
app_deps = logic_deps + [
    gtk_dep, adw_dep, granite_dep, gst_dep, gst_app_dep, webkit_dep, whisper_shim_vapi
]

# A library of its own: only C calls whisper.cpp, and valac would otherwise look for a package of its name
whisper_shim = static_library(
    'whisper-shim',
    'whisper-shim.c',
    dependencies: [gio_dep, whisper_dep] + ggml_deps
)

executable(
    app_id,
    logic_sources,
    ui_sources,
    'Application.vala',
    resources,
    dependencies: app_deps,
    link_with: whisper_shim,
    install: true
)
