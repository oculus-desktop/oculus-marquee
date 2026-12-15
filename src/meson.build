# Everything but the entry point, shared with the tests
logic_sources = files(
    'ActivityClient.vala',
    'AllowlistStore.vala',
    'Account.vala',
    'Authorization.vala',
    'Models.vala',
    'ParentalControlService.vala',
    'Policy.vala',
    'Recommender.vala',
    'Related.vala',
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
    'ViewHeader.vala'
)

logic_deps = [
    glib_dep, gobject_dep, gio_dep, gio_unix_dep, soup_dep, json_dep, posix_dep, math_dep, config_vapi
] + malcontent_dep
app_deps = logic_deps + [gtk_dep, adw_dep, granite_dep, gst_dep, webkit_dep]

executable(
    app_id,
    logic_sources,
    ui_sources,
    'Application.vala',
    resources,
    dependencies: app_deps,
    install: true
)
