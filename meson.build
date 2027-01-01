# Set the release version with ./version.sh X.Y.Z, then edit release notes
# and the date in data/io.github.trufae.Parla.appdata.xml.

project(
  'parla',
  ['vala', 'c'],
version : '0.14.0',
  meson_version : '>= 0.59.0',
  default_options : ['werror=true', 'cpp_std=c++17']
)

android = host_machine.system() == 'android'
android_args = {}
if android
  if not meson.version().version_compare('>= 1.9.0')
    error('Android requires Meson >= 1.9.0')
  endif
  if host_machine.cpu_family() != 'aarch64'
    error('The Android package currently supports arm64 only')
  endif
  android_args = {'android_exe_type': 'application',
                  'override_options': ['werror=true']}
  add_project_arguments('--define=ANDROID', language: 'vala')
  # Cross-built libraries have no introspection/VAPI generation. Use the
  # build host's VAPI files; only the generated C is compiled by the NDK.
  add_project_arguments(['--pkg', 'gtk4', '--pkg', 'libadwaita-1',
                         '--pkg', 'json-glib-1.0'], language: 'vala')
endif

# posix vapi provides Posix.getpid () for the StatusNotifierItem bus name.
# mingw-w64 ships pid_t/getpid but no kill()/SIGKILL, so Windows-only code
# paths are selected with the WINDOWS Vala define.
add_project_arguments(['--pkg', 'posix'], language: 'vala')
if host_machine.system() == 'windows'
  add_project_arguments(['--define=WINDOWS'], language: 'vala')
endif
if get_option('sailfish')
  add_project_arguments(['--define=SAILFISHOS'], language: 'vala')
endif
# A11Y gates the accessibility extras Parla adds by hand (accessible
# labels and states); -Da11y=false also selects GTK's no-a11y backend.
if get_option('a11y')
  add_project_arguments(['--define=A11Y'], language: 'vala')
endif

# Silence warnings emitted by valac-generated C and lagging GTK/glib vapi
# bindings (unused temporaries/finally labels, g_once_init_enter atomics,
# const mismatches).
# These are not fixable from the Vala source.
cc = meson.get_compiler('c')
if cc.get_id() == 'gcc'
  # Vala's GCC pragma otherwise re-enables incompatible-pointer warnings.
  add_project_arguments('-DVALA_STRICT_C', language: 'c')
endif
add_project_arguments(
  cc.get_supported_arguments([
    '-Wno-unused-but-set-variable',
    '-Wno-unused-function',
    '-Wno-unused-variable',
    '-Wno-unused-label',
    '-Wno-incompatible-pointer-types',
    '-Wno-discarded-qualifiers',
    '-Wno-address',
  ]),
  language: 'c',
)

core_deps = [dependency('glib-2.0'), dependency('gio-2.0'),
             dependency('json-glib-1.0')]
if host_machine.system() == 'darwin'
  add_project_arguments(['--define=MACOS'], language: 'vala')
  add_languages('objc', native: false)
  add_project_arguments(
    '-DGETTEXT_PACKAGE="' + meson.project_name() + '"',
    language: 'objc',
  )
endif
if get_option('gui') and get_option('webxdc')
  add_project_arguments(['--define=WEBXDC'], language: 'vala')
endif

gst_webrtc = disabler()
gst_call_deps = []
gst_video_calls = false
video_calls = get_option('video_calls')
macos_calls = false
windows_calls = false
webview2_sdk = get_option('webview2_sdk')
if get_option('gui')
  voice_calls = get_option('voice_calls')
  if host_machine.system() == 'linux' and not get_option('sailfish')
    gst_webrtc = dependency('gstreamer-webrtc-1.0', version: '>=1.20', required: voice_calls)
    if gst_webrtc.found()
      add_project_arguments('-DVOICE_CALLS', language: 'c')
      gst_call_deps = [gst_webrtc, dependency('gstreamer-sdp-1.0')]
      gst_app = dependency('gstreamer-app-1.0', required: video_calls)
      gst_video = dependency('gstreamer-video-1.0', required: video_calls)
      gst_video_calls = gst_app.found() and gst_video.found()
      if gst_video_calls
        add_project_arguments('-DVIDEO_CALLS', language: 'c')
        gst_call_deps += [gst_app, gst_video]
      endif
    endif
  elif host_machine.system() == 'darwin'
    macos_calls = not voice_calls.disabled()
  elif host_machine.system() == 'windows'
    if voice_calls.enabled() and webview2_sdk == ''
      error('Windows voice calls need -Dwebview2_sdk=/path/to/Microsoft.Web.WebView2')
    endif
    windows_calls = not voice_calls.disabled() and webview2_sdk != ''
  endif
  summary('Voice calls', gst_webrtc.found() or macos_calls or windows_calls, bool_yn: true)
  summary('Video calls', gst_video_calls, bool_yn: true)
endif
if video_calls.enabled() and not gst_video_calls
  error('Video calls require the Linux GTK frontend with GStreamer voice calls')
endif

config = configuration_data()
config.set('VERSION', meson.project_version())
config.set('RPC_SERVER_PATH', get_option('rpc_server_path'))
config.set('UPDATE_CHECKS', get_option('update_checks').to_string())
config.set('GETTEXT_PACKAGE', meson.project_name())
config.set('LOCALEDIR', get_option('prefix') / get_option('localedir'))
translation_languages = []
foreach line : import('fs').read('po/LINGUAS').split('\n')
  translation_languages += line.split('#')[0].strip().split()
endforeach
config.set('TRANSLATION_LANGUAGES', ' '.join(translation_languages))
config_file = configure_file(
  input: 'src/config.vala.in',
  output: 'config.vala',
  configuration: config,
)

glottie_opt = get_option('glottie')
have_glottie = false
if get_option('sticker_tools') or (get_option('gui') and not glottie_opt.disabled())
  glottie = subproject('glottie',
    required: get_option('sticker_tools') or glottie_opt.enabled(),
    default_options: ['default_library=static', 'warning_level=0', 'werror=false'],
  )
  if glottie.found()
    glottie_dep = declare_dependency(
      link_with: glottie.get_variable('glottie'),
      include_directories: glottie.get_variable('glottie_inc'),
      dependencies: glottie.get_variable('glottie_deps'),
    )
    have_glottie = get_option('gui') and not glottie_opt.disabled()
  endif
endif
if have_glottie
  add_project_arguments('--define=GLOTTIE', language: 'vala')
endif

python = import('python').find_installation()
i18n = import('i18n')
subdir('po')
src_inc = include_directories('src')
# Define the gettext domain for the C preprocessor so glib/gi18n-lib.h can
# expand the _()/C_()/N_() macros generated by valac.
add_project_arguments(
  '-DGETTEXT_PACKAGE="' + meson.project_name() + '"',
  language: 'c'
)
# Link the same public Vala dependency used by the standalone consumers.
# Device targets compile the API but advertise no encryption backend support.
safestore_desktop = not android and not get_option('sailfish') and host_machine.system() in ['linux', 'darwin', 'windows']
safestore_install_devel = false
subdir('safestore/lib')
core_deps += safestore_dep

core_sources = files(
  'src/localization.vala',
  'src/subprocess.vala',
  'src/rpc_transport.vala',
  'src/rpc_params.vala',
  'src/rpc_blob.vala',
  'src/attachment_types.vala',
  'src/vcard.vala',
  'src/rpc_parsers.vala',
  'src/rpc_client.vala',
  'src/account_finder.vala',
  'src/profile_setup.vala',
  'src/rpc_installer.vala',
  'src/models.vala',
  'src/message_history.vala',
  'src/message_search.vala',
  'src/message_deletion.vala',
  'src/chat_actions.vala',
  'src/link.vala',
  'src/removeparam_filter.vala',
  'src/webxdc_security.vala',
  'src/account_backup.vala',
  'src/settings.vala',
  'src/settings_types.vala',
  'src/core_session.vala',
  'src/core_platform.vala',
  'src/core_platform.c',
)
if host_machine.system() == 'darwin'
  core_sources += files('src/core_platform_macos.m')
  core_deps += dependency('appleframeworks', modules: ['Foundation'])
elif host_machine.system() == 'windows'
  core_sources += files('src/platform_win32.c')
  core_deps += dependency('gio-windows-2.0')
endif

parla_core = static_library('parla-core', core_sources, config_file,
  dependencies: core_deps,
  include_directories: src_inc,
  vala_header: 'parla-core.h',
  vala_vapi: 'parla-core.vapi',
  install: false,
)
parla_core_dep = declare_dependency(
  link_with: parla_core,
  dependencies: core_deps,
  include_directories: [include_directories('.'), src_inc],
)

markdown_table_source = files('src/markdown_table.vala')
code_syntax_source = files('src/code_syntax.vala')

# The GTK and terminal frontends both speak the poll status-update protocol.
gnome = import('gnome')
poll_sources = files('src/poll.vala', 'src/poll_session.vala', 'src/local_file.vala')
poll_resources = gnome.compile_resources('poll-resources',
  'data/poll.gresource.xml', source_dir: 'data')

if get_option('cli') and not android
  cli_sources = files('src/cli.vala', 'src/cli_polls.vala') + poll_sources + poll_resources
  cli_deps = [parla_core_dep]
  cli_vala_args = []
  if host_machine.system() != 'windows'
    subdir('terminal')
    cli_sources += files('src/cli_tui.vala', 'src/cli_options.vala', 'src/cli_qr.vala')
    cli_deps += parla_terminal_dep
    cli_vala_args += '--define=TERMINAL_UI'
  endif
  parla_cli = executable('parla-cli', cli_sources,
    dependencies: cli_deps, vala_args: cli_vala_args, install: true)
  core_session_test = executable('core-session-test', 'tests/core_session_test.vala',
    dependencies: parla_core_dep, install: false)
  test('cli', python, args: [files('tests/cli_test.py'), parla_cli, core_session_test])
  if host_machine.system() != 'windows'
    terminal_test = executable('terminal-test', 'tests/terminal_test.vala',
      dependencies: parla_terminal_dep, install: false)
    test('terminal', terminal_test)
    cli_options_test = executable('cli-options-test', 'tests/cli_options_test.vala', 'src/cli_options.vala',
      dependencies: parla_terminal_dep, install: false)
    test('cli-options', cli_options_test)
    test('terminal-pty', python, args: [files('tests/terminal_pty_test.py'), parla_cli, core_session_test], timeout: 30)
    test('terminal-commands', python, args: [files('tests/terminal_commands_test.py'), parla_cli, core_session_test], timeout: 90)
  endif
endif

if not android
  link_cleaner_test = executable('link-cleaner-test', 'tests/link_cleaner_test.vala',
    dependencies: parla_core_dep, install: false)
  test('link-cleaner', link_cleaner_test)

  rpc_transport_test = executable(
    'rpc-transport-test', 'tests/rpc_transport_test.vala',
    dependencies: parla_core_dep,
    install: false,
  )
  test('rpc-transport', rpc_transport_test, timeout: 30)
endif

if get_option('sticker_tools')
  executable('tgs-render', 'scripts/stickers/tgs_render.vala',
    dependencies: [glottie_dep, dependency('gio-2.0')], install: false)
endif

if get_option('gui')
deps = [parla_core_dep, dependency('gmodule-2.0'), dependency('gtk4'),
        dependency('libadwaita-1', version: '>= 1.5')]
if have_glottie
  deps += glottie_dep
  install_data('data/glottie-LICENSE.txt',
    install_dir: get_option('datadir') / 'licenses' / 'parla',
  )
endif
appdata_xml = files('data/io.github.trufae.Parla.appdata.xml')
appdata_vala = custom_target(
  'appdata-vala',
  input: appdata_xml,
  output: 'appdata.vala',
  command: [
    python,
    files('scripts/gen-appdata.py'),
    '@INPUT@',
    '@OUTPUT@',
  ],
)
html_entity_sources = files('src/html_entities.vala') + [custom_target(
  'html-named-references-vala',
  output: 'html_named_references.vala',
  command: [python, files('scripts/gen-html-entities.py'), '@OUTPUT@'],
)]
configure_file(
  input: appdata_xml,
  output: 'io.github.trufae.Parla.metainfo.xml',
  copy: true,
  install: true,
  install_dir: get_option('datadir') / 'metainfo',
)

resources = gnome.compile_resources(
  'parla-resources',
  'data/parla.gresource.xml',
  source_dir: 'data/icons/hicolor',
)
resources += poll_resources
resources += gnome.compile_resources('call-ringtone', 'data/call-ringtone.gresource.xml',
  source_dir: 'data')
if get_option('bundle_icons')
  resources += gnome.compile_resources(
    'parla-fallback-icons',
    'data/parla-fallback-icons.gresource.xml',
    source_dir: 'data/icons/hicolor',
  )
endif


sources = files(
  'src/platform.vala',
  'src/ui_helpers.vala',
  'src/vcard_preview.vala',
  'src/settings_fonts.vala',
  'src/platform.c',
  'src/application.vala',
  'src/icon_fallback.vala',
  'src/window.vala',
  'src/notification_composer.vala',
  'src/chat_split_view.vala',
  'src/vcard_dialog.vala',
  'src/search_results_view.vala',
  'src/chat_row.vala',
  'src/markdown.vala',
  'src/syntax_highlight.vala',
  'src/mentions.vala',
  'src/image_utils.vala',
  'src/message_row.vala',
  'src/image_viewer.vala',
  'src/video_player.vala',
  'src/audio_player.vala',
  'src/whisper.vala',
  'src/audio_recorder.vala',
  'src/voice_call.vala',
  'src/verification_code.vala',
  'src/message_key_comparison.vala',
  'src/call_media.vapi',
  'src/conversation_media_bar.vala',
  'src/compose_bar.vala',
  'src/link_fetch.vala',
  'src/emoji.vala',
  'src/file_drop.vala',
  'src/conversation_view.vala',
  'src/conversation_export.vala',
  'src/conversation_export_dialog.vala',
  'src/full_message_dialog.vala',
  'src/chat_info_dialog.vala',
  'src/ephemeral.vala',
  'src/sticker_store.vala',
  'src/sticker_manager_dialog.vala',
  'src/sticker_picker.vala',
  'src/contact_picker_dialog.vala',
  'src/new_group_dialog.vala',
  'src/settings_dialog.vala',
  'src/backup_dialog.vala',
  'src/context_menu.vala',
  'src/touch_text_menu.vala',
  'src/selectable_label.vala',
  'src/storage_quota.vala',
  'src/disk_space.c',
  'src/profile_dialog.vala',
  'src/qr_code_view.vala',
  'src/pinned_messages_manager.vala',
  'src/webxdc_bar.vala',
  'src/webxdc_card.vala',
  'src/poll_card.vala',
  'src/poll_dialog.vala',
  'src/webxdc_manager_dialog.vala',
  'src/webxdc_realtime.vala',
  'src/quick_switch_dialog.vala',
  'src/event_handler.vala',
  'src/message_details_dialog.vala',
  'src/message_actions.vala',
  'src/save_folder.vala',
  'src/gallery_dialog.vala',
  'src/account_creation.vala',
  'src/classic_email_dialog.vala',
  'src/relay_picker.vala',
) + poll_sources + markdown_table_source + code_syntax_source + html_entity_sources

webview2_cpp_args = []
if host_machine.system() == 'windows' and (get_option('webxdc') or windows_calls)
  if webview2_sdk == ''
    error('Windows Webxdc builds need -Dwebview2_sdk=/path/to/Microsoft.Web.WebView2')
  endif
  add_languages('cpp', native: false)
  webview2_inc = include_directories(
    webview2_sdk / 'build/native/include',
    is_system: true,
  )
  # Match the SDK default without depending on its environment options implementation.
  webview2_options = import('fs').read(webview2_sdk / 'build/native/include/WebView2EnvironmentOptions.h')
  webview2_target = webview2_options.split('#define CORE_WEBVIEW_TARGET_PRODUCT_VERSION L"')[1].split('"')[0]
  webview2_cpp_args = ['-DPARLA_WEBVIEW2_TARGET_VERSION=L"' + webview2_target + '"']
  webview2_deps = [declare_dependency(include_directories: webview2_inc),
    cc.find_library('ole32'), cc.find_library('uuid')]

  webview2_arch = {'x86_64': 'x64', 'x86': 'x86', 'aarch64': 'arm64'}.get(host_machine.cpu_family(), '')
  if webview2_arch == ''
    error('WebView2 has no loader for ' + host_machine.cpu_family())
  endif
  configure_file(
    input: webview2_sdk / 'build/native' / webview2_arch / 'WebView2Loader.dll',
    output: 'WebView2Loader.dll',
    copy: true,
    install: true,
    install_dir: get_option('bindir'),
  )
  configure_file(
    input: webview2_sdk / 'LICENSE.txt',
    output: 'WebView2-LICENSE.txt',
    copy: true,
    install: true,
    install_dir: get_option('datadir') / 'licenses' / 'parla',
  )
endif

if macos_calls or windows_calls
  resources += gnome.compile_resources('call-webrtc-resources',
    'data/call-webrtc.gresource.xml', source_dir: 'data')
endif
if macos_calls
  sources += files('src/call_media_macos.m')
  deps += dependency('appleframeworks', modules: ['WebKit'])
elif windows_calls
  sources += files('src/call_media_windows.cpp')
  deps += webview2_deps
else
  sources += files('src/call_media.c')
endif

deps += gst_call_deps

# Each platform ships only its own tray backend: the freedesktop
# StatusNotifierItem (tray_icon.vala) everywhere except macOS, where an
# NSStatusItem shim replaces it (tray_macos.*, selected in window.vala
# through the MACOS Vala define).
if host_machine.system() == 'darwin'
  sources += files(
    'src/platform_macos.m',
    'src/video_macos.m',
    'src/tray_macos.m',
    'src/tray_macos.vala',
  )
  deps += dependency('appleframeworks', modules: ['Cocoa', 'AVFoundation', 'CoreMedia', 'CoreVideo'])
else
  sources += files('src/tray_icon.vala')
endif

# Experimental Webxdc runner (docs/webxdc.md), enabled by default. Linux uses
# WebKitGTK, macOS uses its system WebKit framework, and Windows uses the
# installed Evergreen WebView2 Runtime through Microsoft's SDK loader.
# Native implementations remain isolated in their platform files.
if get_option('webxdc')
  sources += files('src/webxdc.vala', 'src/webxdc_host.vala', 'src/webxdc_wire.vala')
  webxdc_sources = files('src/webxdc_helper.vala', 'src/webxdc_wire.vala',
                         'src/webxdc_helper_platform.c')
  webxdc_deps = [dependency('gio-2.0'), dependency('json-glib-1.0')]
  webxdc_cpp_args = []
  resources += gnome.compile_resources(
    'webxdc-resources',
    'data/webxdc.gresource.xml',
    source_dir: 'data',
  )
  if host_machine.system() == 'darwin'
    sandbox_sources = files('src/webxdc_sandbox_macos.m')
    sandbox_deps = [dependency('gio-unix-2.0'), dependency('appleframeworks', modules: ['Foundation', 'Security'])]
    webxdc_sources += files('src/webxdc_macos.m', 'src/webxdc_helper_macos.m')
    webxdc_deps += [dependency('gio-unix-2.0'),
      dependency('appleframeworks', modules: ['Cocoa', 'WebKit'])]
    executable('parla-webxdc-launcher', 'src/webxdc_launcher_macos.m',
      dependencies: dependency('appleframeworks', modules: ['Foundation', 'Security']),
      install: false)
  elif host_machine.system() == 'windows'
    sandbox_sources = files('src/webxdc_sandbox_windows.c')
    sandbox_deps = [dependency('gio-windows-2.0'), cc.find_library('userenv'), cc.find_library('advapi32'), cc.find_library('ole32')]
    webxdc_sources += files('src/webxdc_windows.cpp')
    webxdc_deps += webview2_deps + [dependency('gio-windows-2.0')]
    webxdc_cpp_args = webview2_cpp_args
  elif host_machine.system() == 'linux'
    sandbox_sources = files('src/webxdc_sandbox_linux.c')
    sandbox_deps = [dependency('gio-unix-2.0')]
    webxdc_sources += files('src/webxdc_linux.c')
    webxdc_deps += [dependency('gio-unix-2.0'), dependency('libadwaita-1'),
      dependency('webkitgtk-6.0'), cc.find_library('seccomp')]
  else
    error('Webxdc has no sandbox backend for this platform; configure with -Dwebxdc=false')
  endif
  sources += sandbox_sources
  deps += sandbox_deps
  webxdc_helper = executable('parla-webxdc', webxdc_sources,
    dependencies: webxdc_deps, include_directories: src_inc,
    cpp_args: webxdc_cpp_args,
    win_subsystem: 'windows', install: true)
  executable('webxdc-sandbox-probe', 'tests/webxdc_sandbox_probe.c',
    dependencies: dependency('gio-2.0'), install: false)
  executable('webxdc-sandbox-boundary-test', 'tests/webxdc_sandbox_boundary_test.c', sandbox_sources,
    dependencies: [dependency('gio-2.0')] + sandbox_deps,
    include_directories: src_inc, install: false)
  executable('webxdc-sandbox-test', 'tests/webxdc_sandbox_test.vala',
    'src/webxdc_wire.vala', sandbox_sources,
    dependencies: [dependency('gio-2.0'), dependency('json-glib-1.0')] + sandbox_deps,
    include_directories: src_inc, install: false)
  webxdc_wire_test = executable('webxdc-wire-test',
    files('tests/webxdc_wire_test.vala', 'src/webxdc_wire.vala'),
    dependencies: [dependency('gio-2.0'), dependency('json-glib-1.0')], install: false)
  test('webxdc-wire', webxdc_wire_test)
else
  sources += files('src/webxdc_stub.vala')
endif

# Ubuntu 24.04 and newer can restrict unprivileged user namespaces with
# AppArmor. WebKitGTK's bubblewrap sandbox needs those namespaces, so native
# Linux installs carry a narrowly attached profile for the installed Parla
# executable. Flatpak has its own outer sandbox and must not install host
# policy below /app.
if get_option('webxdc') \
    and host_machine.system() == 'linux' \
    and get_option('prefix') != '/app'
  apparmor_conf = configuration_data()
  apparmor_conf.set(
    'PARLA_BINARY',
    get_option('prefix') / get_option('bindir') / 'parla',
  )
  apparmor_profile = configure_file(
    input: 'data/apparmor/parla.in',
    output: 'parla.apparmor',
    configuration: apparmor_conf,
  )
  meson.add_install_script(
    'scripts/install-apparmor-profile.sh',
    apparmor_profile,
  )
endif

if host_machine.system() == 'windows'
  deps += [dependency('gio-windows-2.0'), cc.find_library('advapi32'), cc.find_library('shell32')]
  sources += files('src/file_associations_win32.c')
  windows = import('windows')
  sources += windows.compile_resources(
    'data/parla.rc',
    depend_files: files('data/parla.ico'),
    include_directories: include_directories('data'),
  )
endif

if android
  sources += files('src/platform_android.c')
endif

if have_glottie
  sources += files('src/tgs_sticker.vala')
endif

parla = executable('parla',
  files('src/main.vala'), sources, appdata_vala, resources,
  dependencies: deps,
  cpp_args: webview2_cpp_args,
  include_directories: src_inc,
  install: true,
  # GUI subsystem on Windows so no console window pops up; ignored elsewhere.
  win_subsystem: 'windows',
  kwargs: android_args,
)

install_data(
  'data/io.github.trufae.Parla.desktop',
  install_dir: get_option('datadir') / 'applications',
)

if host_machine.system() == 'linux' and not get_option('sailfish')
  install_data(
    'data/io.github.trufae.Parla.xml',
    install_dir: get_option('datadir') / 'mime' / 'packages',
  )
  if get_option('prefix') != '/app'
    meson.add_install_script(
      'sh', files('scripts/update-file-associations.sh'),
      get_option('prefix') / get_option('datadir'),
    )
  endif
endif

# D-Bus activation (DBusActivatable=true in the desktop file): launchers
# start Parla by asking the bus for this name instead of forking Exec.
dbus_service_conf = configuration_data()
dbus_service_conf.set('bindir', get_option('prefix') / get_option('bindir'))
configure_file(
  input: 'data/io.github.trufae.Parla.service.in',
  output: 'io.github.trufae.Parla.service',
  configuration: dbus_service_conf,
  install: true,
  install_dir: get_option('datadir') / 'dbus-1' / 'services',
)

install_data(
  'data/icons/hicolor/scalable/apps/io.github.trufae.Parla.svg',
  'data/icons/hicolor/scalable/apps/parla-welcome.svg',
  'data/icons/hicolor/scalable/apps/parla-tray.svg',
  install_dir: get_option('datadir') / 'icons' / 'hicolor' / 'scalable' / 'apps',
)

# Device packages do not ship or run the desktop test executables.
if not android
local_file_test = executable(
  'local-file-test',
  files('tests/local_file_test.vala', 'src/local_file.vala'), resources,
  dependencies: [dependency('gio-2.0')],
  install: false,
)
test('local-file', local_file_test)

save_folder_test = executable(
  'save-folder-test',
  files('tests/save_folder_test.vala', 'src/save_folder.vala'),
  dependencies: [dependency('glib-2.0'), dependency('gobject-2.0'),
                 dependency('gio-2.0')],
  install: false,
)

test('save-folder', save_folder_test)

link_preview_test = executable(
  'link-preview-test',
  files('tests/link_preview_test.vala', 'src/link.vala', 'src/link_fetch.vala',
        'src/removeparam_filter.vala'),
  dependencies: [dependency('glib-2.0'), dependency('gobject-2.0'),
                 dependency('gio-2.0'), dependency('gdk-pixbuf-2.0')],
  install: false,
)

test('link-preview', link_preview_test)

storage_quota_test = executable(
  'storage-quota-test',
  files('tests/storage_quota_test.vala', 'src/storage_quota.vala', 'src/disk_space.c'),
  dependencies: [dependency('glib-2.0'), dependency('gobject-2.0')],
  include_directories: src_inc,
  install: false,
)

test('storage-quota', storage_quota_test)

markdown_test = executable(
  'markdown-test',
  files('tests/markdown_test.vala', 'src/markdown.vala',
        'src/syntax_highlight.vala', 'src/settings_types.vala') + markdown_table_source + code_syntax_source,
  dependencies: [dependency('glib-2.0'), dependency('pango')],
  install: false,
)

test('markdown', markdown_test)

mentions_test = executable(
  'mentions-test',
  files('tests/mentions_test.vala', 'src/mentions.vala', 'src/markdown.vala',
        'src/syntax_highlight.vala', 'src/settings_types.vala') + markdown_table_source + code_syntax_source,
  dependencies: [dependency('glib-2.0'), dependency('gobject-2.0'),
                 dependency('pango')],
  install: false,
)

test('mentions', mentions_test)

attachment_types_test = executable(
  'attachment-types-test',
  files('tests/attachment_types_test.vala', 'src/attachment_types.vala'),
  dependencies: [dependency('glib-2.0'), dependency('gobject-2.0')],
  install: false,
)

test('attachment-types', attachment_types_test)

sticker_store_test = executable(
  'sticker-store-test',
  files('tests/sticker_store_test.vala', 'src/sticker_store.vala'),
  dependencies: [dependency('glib-2.0'), dependency('gobject-2.0'),
                 dependency('gio-2.0')],
  install: false,
)

test('sticker-store', sticker_store_test)

whisper_test = executable(
  'whisper-test',
  files('tests/whisper_test.vala', 'src/whisper.vala',
        'src/subprocess.vala'),
  dependencies: [dependency('glib-2.0'), dependency('gobject-2.0'),
                 dependency('gio-2.0')],
  install: false,
)

test('whisper', whisper_test)

message_history_test = executable(
  'message-history-test',
  files('tests/message_history_test.vala', 'src/message_history.vala'),
  dependencies: [dependency('glib-2.0'), dependency('gobject-2.0'),
                 dependency('json-glib-1.0')],
  install: false,
)

test('message-history', message_history_test)

message_deletion_test = executable(
  'message-deletion-test',
  files('tests/message_deletion_test.vala', 'src/message_deletion.vala',
        'src/chat_actions.vala'),
  dependencies: [dependency('glib-2.0'), dependency('gobject-2.0'),
                 dependency('json-glib-1.0')],
  install: false,
)

test('message-deletion', message_deletion_test)

webxdc_security_test = executable(
  'webxdc-security-test',
  files('tests/webxdc_security_test.vala', 'src/webxdc_security.vala'),
  dependencies: [dependency('glib-2.0'), dependency('gobject-2.0')],
  include_directories: src_inc,
  install: false,
)

test('webxdc-security', webxdc_security_test)

rpc_blob_test = executable(
  'rpc-blob-test',
  files('tests/rpc_blob_test.vala', 'src/rpc_blob.vala'),
  dependencies: [dependency('gtk4')],
  install: false,
)

test('rpc-blob', rpc_blob_test)

if gst_webrtc.found()
  call_media_test = executable('call-media-test',
    files('tests/call_media_test.c', 'src/call_media.c',
          'tests/call_verification_test.vala', 'src/verification_code.vala'),
    dependencies: gst_call_deps + [dependency('gtk4'), dependency('json-glib-1.0')],
    include_directories: src_inc,
  )
  test('call-media', call_media_test, env: ['GST_PLUGIN_FEATURE_RANK=fakeaudiosink:MAX'])
endif

# Every symbolic icon used by the UI must be bundled in the GResource or
# built into GTK4/libadwaita, so it renders without a system icon theme.
test('bundled-icons', python, args: [files('tests/check_icons.py')])

# Exercise the actual RPC parsers and client models without starting GTK.
core_compat_test = executable(
  'core-compat-test',
  files('tests/core_compat_test.vala', 'tests/vcard_test.vala', 'tests/unread_ui_test.vala',
        'tests/call_verification_test.vala',
        'tests/mention_completion_ui_test.vala', 'tests/poll_test.vala',
        'tests/message_retry_test.vala', 'tests/message_reactions_test.vala', 'tests/message_search_test.vala',
        'tests/ephemeral_ui_test.vala', 'tests/pinned_messages_ui_test.vala',
        'tests/search_ui_test.vala', 'tests/webxdc_realtime_test.vala',
        'tests/webxdc_realtime_ui_test.vala', 'tests/sync_ui_test.vala',
        'tests/chat_lifetime_test.vala', 'tests/chat_navigation_ui_test.vala',
        'tests/long_press_ui_test.vala',
        'tests/touch_scroll_ui_test.vala',
        'tests/conversation_scroll_ui_test.vala',
        'tests/sidebar_scroll_ui_test.vala',
        'tests/audio_player_ui_test.vala', 'tests/language_test.vala',
        'tests/account_backup_test.vala', 'tests/storage_cleanup_test.vala',
        'tests/compose_scroll_ui_test.vala', 'tests/image_preview_ui_test.vala',
        'tests/video_thumbnail_ui_test.vala', 'tests/video_player_ui_test.vala',
        'tests/touch_text_menu_ui_test.vala',
        'tests/attachment_drag_ui_test.vala', 'tests/link_cursor_ui_test.vala',
        'tests/conversation_export_test.vala', 'tests/message_action_ui_test.vala'),
  sources, appdata_vala, resources,
  dependencies: deps,
  cpp_args: webview2_cpp_args,
  include_directories: src_inc,
  install: false,
)
test('core-compat', core_compat_test)
if host_machine.system() == 'linux' and find_program('dbus-daemon', required: false).found()
  test('network-hints', core_compat_test, args: ['--network-hints'],
    env: ['GIO_USE_NETWORK_MONITOR=base', 'XDG_CONFIG_HOME=' + meson.current_build_dir() / 'network-test'])
endif
if have_glottie
  test('tgs-fixtures', core_compat_test,
    args: ['--tgs-fixtures', meson.project_source_root() / 'subprojects/glottie/tests/fixtures'])
endif
test('startup-updates', python, args: [
  files('tests/startup_updates_test.py'), core_compat_test,
  get_option('update_checks').to_string(),
  (get_option('rpc_server_path') != '').to_string(),
])
vcard_rpc_server = find_program('deltachat-rpc-server', required: false)
if vcard_rpc_server.found()
  test('vcard-core', core_compat_test,
    args: ['--vcard-core', vcard_rpc_server.full_path(),
           files('tests/fixtures/vcard-contact.vcf')])
endif
if host_machine.system() == 'darwin'
  if get_option('cli')
    test('poll-ui', core_compat_test,
      args: ['--poll-ui', core_session_test, files('data/digues-poll-1.0.0.xdc')],
      env: ['GTK_A11Y=none', 'G_DEBUG=fatal-warnings'])
  endif
  test('compose-line-keys', core_compat_test,
    args: ['--compose-line-keys-ui'],
    env: ['GTK_A11Y=none', 'G_DEBUG=fatal-warnings'])
endif
test('accounts-path-environment', core_compat_test,
  args: ['--accounts-settings', '/environment/accounts'],
  env: ['DC_ACCOUNTS_PATH= /environment/accounts/ '])
test('accounts-path-configured', core_compat_test,
  args: ['--accounts-settings', '/configured/accounts'],
  env: ['DC_ACCOUNTS_PATH=  '])
test('language', python, args: [
  files('tests/language_test.py'), parla, core_compat_test,
])
test('long-press-settings', python, args: [
  files('tests/long_press_test.py'), core_compat_test,
])
test('webxdc-realtime-settings', python, args: [
  files('tests/webxdc_realtime_test.py'), core_compat_test,
])

node = find_program('node', 'nodejs', required: false)
if node.found()
  test('call-webrtc-js', node, args: [
    files('tests/call_webrtc_test.js'),
    files('data/call-webrtc.js'),
  ])
  test('webxdc-realtime-js', node, args: [
    files('tests/webxdc_realtime_test.js'),
    files('data/webxdc-realtime.js'),
  ])
endif

endif

if not android and not get_option('sailfish')
  safestore_api_test = executable('safestore-api-test',
    'safestore/tests/public_api_test.vala', dependencies: safestore_dep,
    c_args: safestore_c_args)
  test('safestore-public-api', safestore_api_test)
endif

endif # gui
