logic_library = static_library(
    'logic',
    logic_sources,
    dependencies: logic_deps + [dependency('gobject-2.0')],
    vala_header: 'logic.h',
    vala_vapi: 'logic.vapi'
)
logic = declare_dependency(
    link_with: logic_library,
    include_directories: include_directories('.'),
    dependencies: logic_deps
)

test(
    'logic', executable('logic-test', 'LogicTest.vala', dependencies: logic),
    env: {'MARQUEE_FIXTURES': meson.current_source_dir() / 'fixtures'}
)
test('engine', executable('engine-test', 'EngineTest.vala', dependencies: logic), timeout: 120)

python = find_program('python3')
probe = executable('policy-probe', 'PolicyProbe.vala', dependencies: logic)
test(
    'parental controls', python,
    args: [files('test-parental.py'), probe],
    timeout: 120,
    is_parallel: false
)
