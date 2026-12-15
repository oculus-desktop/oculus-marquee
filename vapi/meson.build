# libmalcontent ships no Vala bindings, so they are generated from its introspection data unless the system has them
malcontent_c_dep = dependency('malcontent-0', version: '>= 0.14')
malcontent_vapi = valac.find_library('malcontent-0', required: false)

if malcontent_vapi.found()
    malcontent_dep = [malcontent_c_dep, malcontent_vapi]
else
    girdir = dependency('gobject-introspection-1.0').get_variable(pkgconfig: 'girdir', default_value: '/usr/share/gir-1.0')
    # A libmalcontent built by the Flatpak manifest puts its data under /app
    gir = ''
    foreach dir : [malcontent_c_dep.get_variable(pkgconfig: 'prefix', default_value: '/usr') / 'share/gir-1.0', girdir]
        if gir == '' and import('fs').is_file(dir / 'Malcontent-0.gir')
            gir = dir / 'Malcontent-0.gir'
        endif
    endforeach
    if gir == ''
        error('Malcontent-0.gir was not found')
    endif

    # The dependency on the C library makes valac ask for the package by name, so it has to be findable
    add_project_arguments('--vapidir', meson.current_build_dir(), language: 'vala')
    malcontent_dep = [malcontent_c_dep, gnome.generate_vapi(
        'malcontent-0',
        sources: gir,
        packages: ['gio-2.0'],
        metadata_dirs: [meson.current_source_dir()]
    )]
endif
