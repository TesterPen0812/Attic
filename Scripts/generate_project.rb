#!/usr/bin/env ruby
# frozen_string_literal: true

require 'xcodeproj'
require 'rexml/document'
require 'json'

# Every macOS sandbox profile can ship the Notes Print command.
Dir.glob(File.expand_path('../Attic/*.entitlements', __dir__)).sort.each do |profile|
  document = REXML::Document.new(File.read(profile))
  grant = REXML::XPath.first(document, '/plist/dict/key[text()="com.apple.security.print"]/following-sibling::*[1]')
  unless grant&.name == 'true'
    abort "macOS profile must grant printing: #{File.basename(profile)}"
  end
end
require 'fileutils'
require 'optparse'
require 'securerandom'
require 'tmpdir'

ROOT = File.expand_path('..', __dir__)
DEFAULT_PROJECT_PATH = File.join(ROOT, 'Attic.xcodeproj')
options = { project_path: DEFAULT_PROJECT_PATH }

OptionParser.new do |parser|
  parser.banner = 'Usage: ruby Scripts/generate_project.rb [options]'
  parser.on('--output PATH', 'Write the generated project to PATH') do |path|
    options[:project_path] = File.expand_path(path)
  end
  parser.on('-h', '--help', 'Show this help without changing the project') do
    puts parser
    exit
  end
end.parse!

project_path = options.fetch(:project_path)
FileUtils.mkdir_p(File.dirname(project_path))
staging_directory = Dir.mktmpdir('.attic-project-', File.dirname(project_path))
at_exit { FileUtils.rm_rf(staging_directory) if File.exist?(staging_directory) }
staged_project_path = File.join(staging_directory, File.basename(project_path))
# xcodeproj 1.27 can emit Xcode 16 projects but does not expose Apple's
# compatibility object version 71 as a constructor option. Generate using its
# supported format, then normalize the serialized project below.
project = Xcodeproj::Project.new(staged_project_path, false, 77)
project.root_object.attributes['LastSwiftUpdateCheck'] = '2660'
project.root_object.attributes['LastUpgradeCheck'] = '2660'
project.add_build_configuration('Local', :debug)

app = project.new_target(:application, 'Attic', :osx, '26.0')
unit_host = project.new_target(:application, 'AtticUnitTestHost', :osx, '26.0')
agent_helper = project.new_target(:application, 'AtticAgentHelper', :osx, '26.0')
unit_tests = project.new_target(:unit_test_bundle, 'AtticTests', :osx, '26.0')
round_trip_tests = project.new_target(:unit_test_bundle, 'AtticRoundTripTests', :osx, '26.0')
ui_tests = project.new_target(:ui_test_bundle, 'AtticUITests', :osx, '26.0')
mobile_app = project.new_target(:application, 'AtticMobile', :ios, '17.0')
mobile_tests = project.new_target(:unit_test_bundle, 'AtticMobileTests', :ios, '17.0')
mobile_ui_tests = project.new_target(:ui_test_bundle, 'AtticMobileUITests', :ios, '17.0')
# Isolated, store-free Canvas measurement lab; no shipping target dependency.
canvas_lab = project.new_target(:application, 'CanvasLab', :osx, '26.0')
canvas_driver = project.new_target(:command_line_tool, 'CanvasLabDriver', :osx, '26.0')
canvas_recorder = project.new_target(:command_line_tool, 'CanvasLabRecorder', :osx, '26.0')
canvas_tests = project.new_target(:command_line_tool, 'CanvasLabTests', :osx, '26.0')
# Exact released parser dependency; the app and the invisible unit host (whose
# executable is also the crash helper) compile NoteMarkdownImport. Test bundles
# consume the host's adapter.
markdown_package = project.new(Xcodeproj::Project::Object::XCRemoteSwiftPackageReference)
markdown_package.repositoryURL = 'https://github.com/swiftlang/swift-markdown.git'
markdown_package.requirement = { 'kind' => 'exactVersion', 'version' => '0.9.0' }
project.root_object.package_references << markdown_package
[app, unit_host].each do |target|
  product = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
  product.package = markdown_package
  product.product_name = 'Markdown'
  target.package_product_dependencies << product
  build_file = project.new(Xcodeproj::Project::Object::PBXBuildFile)
  build_file.product_ref = product
  target.frameworks_build_phase.files << build_file
end

unit_tests.add_dependency(unit_host)
round_trip_tests.add_dependency(unit_host)
app.add_dependency(agent_helper)
unit_host.add_dependency(agent_helper)
ui_tests.add_dependency(app)
mobile_tests.add_dependency(mobile_app)
mobile_ui_tests.add_dependency(mobile_app)

def add_swift_sources(project, target, group_name, directory)
  group = project.main_group.new_group(group_name, group_name)
  Dir.glob(File.join(ROOT, directory, '**', '*.swift')).sort.each do |path|
    relative = path.delete_prefix("#{ROOT}/")
    reference = group.new_file(relative.delete_prefix("#{group_name}/"))
    target.source_build_phase.add_file_reference(reference)
  end
  group
end

lab_core = add_swift_sources(project, canvas_lab, 'CanvasLab/Core', 'CanvasLab/Core')
add_swift_sources(project, canvas_lab, 'CanvasLab/App', 'CanvasLab/App')
add_swift_sources(project, canvas_driver, 'CanvasLab/Driver', 'CanvasLab/Driver')
add_swift_sources(project, canvas_recorder, 'CanvasLab/Recorder', 'CanvasLab/Recorder')
add_swift_sources(project, canvas_tests, 'CanvasLab/Tests', 'CanvasLab/Tests')
lab_core.files.each { |ref| canvas_tests.source_build_phase.add_file_reference(ref) }
canvas_driver.source_build_phase.add_file_reference(lab_core.files.find { |ref| ref.path == 'Clock.swift' })
[canvas_lab, canvas_driver, canvas_recorder, canvas_tests].each do |target|
  target.build_configurations.each do |config|
    settings = config.build_settings
    settings['SWIFT_VERSION'] = '5.0'
    settings['SWIFT_STRICT_CONCURRENCY'] = 'complete'
    settings['OTHER_SWIFT_FLAGS'] = '$(inherited) -DATTIC_LOCAL_ONLY'
    settings['SWIFT_OPTIMIZATION_LEVEL'] = '-O'
    settings['PRODUCT_BUNDLE_IDENTIFIER'] = "com.taha.Attic.lab.canvas-#{target.name.downcase}"
    settings['GENERATE_INFOPLIST_FILE'] = 'YES'
    settings['CODE_SIGN_STYLE'] = 'Manual'
    settings['CODE_SIGN_IDENTITY'] = '-'
    settings['DEVELOPMENT_TEAM'] = ''
    settings['ENABLE_HARDENED_RUNTIME'] = 'NO'
    settings['ENABLE_DEBUG_DYLIB'] = 'NO'
  end
end
canvas_tests.build_configurations.each do |config|
  config.build_settings['FRAMEWORK_SEARCH_PATHS'] = '$(inherited) $(PLATFORM_DIR)/Developer/Library/Frameworks'
  # Xcode 26's Swift support dylib references XCTestCore from PrivateFrameworks.
  # A command-line test host does not receive xctest's injected loader paths.
  config.build_settings['LD_RUNPATH_SEARCH_PATHS'] = '$(inherited) $(PLATFORM_DIR)/Developer/Library/Frameworks $(PLATFORM_DIR)/Developer/Library/PrivateFrameworks $(PLATFORM_DIR)/Developer/usr/lib $(DEVELOPER_DIR)/../SharedFrameworks'
  config.build_settings['LIBRARY_SEARCH_PATHS'] = '$(inherited) $(PLATFORM_DIR)/Developer/usr/lib'
  config.build_settings['SWIFT_INCLUDE_PATHS'] = '$(inherited) $(PLATFORM_DIR)/Developer/usr/lib'
end
canvas_lab.build_configurations.each do |config|
  config.build_settings['INFOPLIST_KEY_LSUIElement'] = 'YES'
end
app_group = add_swift_sources(project, app, 'Attic', 'Attic')
idle_mach = app_group.new_file('Performance/IdleLatencyMach.c')
app.source_build_phase.add_file_reference(idle_mach)
unit_host.source_build_phase.add_file_reference(idle_mach)
add_swift_sources(
  project,
  unit_host,
  'AtticUnitTestHost',
  'AtticUnitTestHost'
)
app_group.files.each do |reference|
  next if reference.path == 'App/AtticApp.swift'

  # The crash helper is a copy of this executable (below), so it runs the same
  # source/model graph: never maintain a helper-only schema.
  unit_host.source_build_phase.add_file_reference(reference)
end
unit_host.source_build_phase.add_file_reference(project.main_group['AtticUnitTestHost'].new_file('InvisiblePresentation.m'))
add_swift_sources(project, agent_helper, 'AtticAgentHelper', 'AtticAgentHelper')
# The helper refuses any agent model or thinking level the app does not list,
# so it compiles the app's one closed catalog rather than a copy of it.
agent_catalog = app_group.files.find { |file| file.path == 'Agent/Run/AgentModelCatalog.swift' }
abort 'Missing shared agent model catalog' unless agent_catalog
agent_helper.source_build_phase.add_file_reference(agent_catalog)
# The operation crash helper is the host's own linked executable, copied to
# Contents/MacOS/AtticOperationCrashHelper and signed on its own with only the
# sandbox-inherit entitlements, hardened runtime and no injected base
# entitlements. main.swift enters helper mode under that name. This compiles
# the app sources once per unit-host build instead of a second time for a
# separate helper target. It runs after linking and before Xcode seals the
# bundle; Scripts/sign_crash_harness.zsh re-signs it the same way.
embed_helper = unit_host.new_shell_script_build_phase('Embed operation crash helper')
embed_helper.shell_path = '/bin/sh'
embed_helper.input_paths = [
  '$(TARGET_BUILD_DIR)/$(EXECUTABLE_PATH)',
  '$(SRCROOT)/AtticOperationCrashHelper/Helper.entitlements'
]
embed_helper.output_paths = ['$(TARGET_BUILD_DIR)/$(EXECUTABLE_FOLDER_PATH)/AtticOperationCrashHelper']
embed_helper.shell_script = <<~'SH'
  set -eu
  host="${TARGET_BUILD_DIR}/${EXECUTABLE_PATH}"
  helper="${TARGET_BUILD_DIR}/${EXECUTABLE_FOLDER_PATH}/AtticOperationCrashHelper"
  /bin/rm -f "$helper"
  /bin/cp -c "$host" "$helper" 2>/dev/null || /bin/cp "$host" "$helper"
  if [ "${CODE_SIGNING_ALLOWED:-NO}" = YES ] && [ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" ]; then
    /usr/bin/codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --options runtime --timestamp=none \
      --entitlements "${SRCROOT}/AtticOperationCrashHelper/Helper.entitlements" "$helper"
  fi
SH
[app, unit_host].each do |host|
  embed_agent = host.new_copy_files_build_phase('Embed unsandboxed agent helper')
  embed_agent.dst_subfolder_spec = '1' # The app wrapper, at Contents/Helpers.
  embed_agent.dst_path = 'Contents/Helpers'
  nested = embed_agent.add_file_reference(agent_helper.product_reference)
  nested.settings = { 'ATTRIBUTES' => ['CodeSignOnCopy'] }
end
add_swift_sources(project, unit_tests, 'AtticTests', 'AtticTests')
observer_loader = project.main_group['AtticTests'].new_file('InvisibleHostObserverLoader.m')
unit_tests.source_build_phase.add_file_reference(observer_loader)
# Keep every FX3 assertion, but let CI schedule its thousands of generated
# notes independently of the already near-budget legacy unit lane.
%w[RoundFX3Tests.swift TestSupport.swift InvisibleHostObserver.swift].each do |path|
  reference = project.main_group['AtticTests'].files.find { |file| file.path == path }
  abort "Missing round-trip source: #{path}" unless reference
  round_trip_tests.source_build_phase.add_file_reference(reference)
  if path == 'RoundFX3Tests.swift'
    unit_tests.source_build_phase.files.find { |file| file.file_ref == reference }.remove_from_project
  end
end
round_trip_tests.source_build_phase.add_file_reference(observer_loader)
# Mixed regression files share their fixtures, but compile each test method in
# exactly one bundle. Keep CIT routing separate from the FX3/Markdown sources.
generated_routes = JSON.parse(File.read(File.join(ROOT, 'Scripts/generated_test_routes.json')))
(generated_routes.keys + ['RoundF3Harness.swift']).each do |path|
  reference = project.main_group['AtticTests'].files.find { |file| file.path == path }
  abort "Missing generated-test source: #{path}" unless reference
  round_trip_tests.source_build_phase.add_file_reference(reference)
end
add_swift_sources(project, ui_tests, 'AtticUITests', 'AtticUITests')
mobile_group = add_swift_sources(project, mobile_app, 'AtticMobile', 'AtticMobile')
add_swift_sources(project, mobile_tests, 'AtticMobileTests', 'AtticMobileTests')
add_swift_sources(project, mobile_ui_tests, 'AtticMobileUITests', 'AtticMobileUITests')

shared_mobile_sources = [
  'Canvas/CanvasControls.swift',
  'Canvas/CanvasImageImporter.swift',
  'Canvas/CanvasImageTypes.swift',
  'Canvas/CanvasInputStateMachine.swift',
  'Canvas/CanvasSendable.swift',
  'Canvas/CanvasSession.swift',
  'Canvas/CanvasStrokeCodec.swift',
  'Canvas/CanvasSurface.swift',
  'Canvas/CanvasSurfaceIOS.swift',
  'Canvas/CanvasSurfaceInteraction.swift',
  'Canvas/CanvasSurfaceRenderer.swift',
  'Canvas/CanvasTypes.swift',
  'Canvas/CanvasViewport.swift',
  'Design/AtticTheme.swift',
  'Models/CanvasBoardItem.swift',
  'Models/CanvasImageItem.swift',
  'Models/CanvasStrokeItem.swift',
  'Models/AtticItem.swift',
  'Models/AtticTag.swift',
  'Models/DueDay.swift',
  'Models/ItemLink.swift',
  'Models/TaskItem.swift',
  'Models/TagPicks.swift',
  'Models/TaskTypes.swift',
  'Models/NoteItem.swift',
  'Models/NoteRecord.swift',
  'Services/CanvasStore.swift',
  'Services/CanvasStoreBoards.swift',
  'Services/CanvasStoreCloudSync.swift',
  'Services/CanvasStoreImages.swift',
  'Services/CanvasStoreLifecycle.swift',
  'Services/CanvasStorePersistence.swift',
  'Services/CanvasStoreReplicaResolution.swift',
  'Services/CanvasStoreStrokes.swift',
  'Services/PersistenceController.swift',
  'Services/NoteStore.swift',
  'Services/TaskDrafts.swift',
  'Services/TaskStore.swift',
  'Services/TaskTextParser.swift',
  'Services/WholeTableRead.swift'
]
shared_mobile_sources.each do |path|
  reference = app_group.files.find { |file| file.path == path }
  abort "Missing shared source: Attic/#{path}" unless reference

  mobile_app.source_build_phase.add_file_reference(reference)
end

assets = app_group.new_file('Resources/Assets.xcassets')
app.resources_build_phase.add_file_reference(assets)
mobile_app.resources_build_phase.add_file_reference(assets)
notice = app_group.new_file('Resources/ThirdPartyNotices.txt')
[app, unit_host].each { |target| target.resources_build_phase.add_file_reference(notice) }
# Interface sounds (Scripts/generate_sounds.py): one folder reference, so
# they keep their `Sounds/` path in the bundle. The unit host carries them
# too, for the tests that check every cue has its file.
sounds = app_group.new_file('Resources/Sounds')
sounds.last_known_file_type = 'folder'
[app, unit_host].each { |target| target.resources_build_phase.add_file_reference(sounds) }
privacy_manifest = app_group.new_file('Resources/PrivacyInfo.xcprivacy')
app.resources_build_phase.add_file_reference(privacy_manifest)
mobile_app.resources_build_phase.add_file_reference(privacy_manifest)
app_group.new_file('Attic.entitlements')
app_group.new_file('AtticDebug.entitlements')
app_group.new_file('AtticLocal.entitlements')
app_group.new_file('AtticNotesLocal.entitlements')
app_group.new_file('Info.plist')
mobile_group.new_file('AtticMobile.entitlements')
mobile_group.new_file('Info.plist')

project.build_configurations.each do |config|
  config.build_settings['MACOSX_DEPLOYMENT_TARGET'] = '26.0'
  config.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
end

app.build_configurations.each do |config|
  settings = config.build_settings
  # Keep the official defaults while giving isolated UI hosts target-specific
  # override points. A global PRODUCT_BUNDLE_IDENTIFIER override also changes
  # the UI-test bundle and can make XCTest's runner unlaunchable.
  settings['ATTIC_MACOS_BUNDLE_IDENTIFIER'] = 'com.taha.Attic'
  settings['ATTIC_MACOS_PRODUCT_NAME'] = 'Attic'
  settings['ATTIC_MACOS_EXECUTABLE_NAME'] = 'Attic'
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = '$(ATTIC_MACOS_BUNDLE_IDENTIFIER)'
  settings['PRODUCT_NAME'] = '$(ATTIC_MACOS_PRODUCT_NAME)'
  settings['EXECUTABLE_NAME'] = '$(ATTIC_MACOS_EXECUTABLE_NAME)'
  settings['PRODUCT_MODULE_NAME'] = 'Attic'
  settings['ATTIC_DISPLAY_NAME'] = 'Attic'
  settings['GENERATE_INFOPLIST_FILE'] = 'NO'
  settings['INFOPLIST_FILE'] = 'Attic/Info.plist'
  # An app-only override point, like the identity above: a global
  # CODE_SIGN_ENTITLEMENTS override would also sign the embedded agent
  # helper (which has none) with the app's sandbox entitlements.
  settings['ATTIC_MACOS_ENTITLEMENTS'] = 'Attic/AtticNotesLocal.entitlements'
  settings['CODE_SIGN_ENTITLEMENTS'] = '$(ATTIC_MACOS_ENTITLEMENTS)'
  settings['CODE_SIGN_STYLE'] = 'Automatic'
  settings['DEVELOPMENT_TEAM'] = 'ZGZWS73268'
  settings['ENABLE_APP_SANDBOX'] = 'YES'
  settings['ENABLE_HARDENED_RUNTIME'] = 'YES'
  settings['ASSETCATALOG_COMPILER_APPICON_NAME'] = 'AppIcon'
  settings['ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME'] = 'AccentColor'
  settings['SWIFT_VERSION'] = '5.0'
  settings['SWIFT_STRICT_CONCURRENCY'] = 'minimal'
  settings['SWIFT_EMIT_LOC_STRINGS'] = 'YES'
  settings['OTHER_SWIFT_FLAGS'] = '$(inherited) -DATTIC_LOCAL_ONLY'
  if config.name == 'Local'
    settings['OTHER_SWIFT_FLAGS'] += ' -DATTIC_IDLE_SAMPLER -DATTIC_FIRST_TOUCH_LOG'
    settings['GCC_PREPROCESSOR_DEFINITIONS'] = '$(inherited) ATTIC_IDLE_SAMPLER=1 ATTIC_FIRST_TOUCH_LOG=1'
  end
  settings['MARKETING_VERSION'] = '1.1'
  settings['CURRENT_PROJECT_VERSION'] = '11'
  if config.name == 'Release'
    # Generate the dSYM before postprocessing, then strip the shipping
    # executable before signing. Local/Debug keep their usual symbols.
    settings['DEBUG_INFORMATION_FORMAT'] = 'dwarf-with-dsym'
    settings['DEPLOYMENT_POSTPROCESSING'] = 'YES'
    settings['STRIP_INSTALLED_PRODUCT'] = 'YES'
    settings['STRIP_STYLE'] = 'all'
  end

end

unit_host.build_configurations.each do |config|
  settings = config.build_settings
  # The hardened ad-hoc crash host must load its code from the signed executable.
  settings['ENABLE_DEBUG_DYLIB'] = 'NO'
  settings['ATTIC_MACOS_UNIT_HOST_BUNDLE_IDENTIFIER'] = 'com.taha.Attic.UnitTestHost'
  settings['ATTIC_MACOS_UNIT_HOST_PRODUCT_NAME'] = 'AtticUnitTestHost'
  settings['ATTIC_MACOS_UNIT_HOST_EXECUTABLE_NAME'] = 'AtticUnitTestHost'
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = '$(ATTIC_MACOS_UNIT_HOST_BUNDLE_IDENTIFIER)'
  settings['PRODUCT_NAME'] = '$(ATTIC_MACOS_UNIT_HOST_PRODUCT_NAME)'
  settings['EXECUTABLE_NAME'] = '$(ATTIC_MACOS_UNIT_HOST_EXECUTABLE_NAME)'
  settings['PRODUCT_MODULE_NAME'] = 'AtticUnitTestHost'
  # Exercise the same exported drag types as the app without duplicating its
  # declaration. Identity and version remain specific to the isolated host.
  settings['GENERATE_INFOPLIST_FILE'] = 'NO'
  settings['INFOPLIST_FILE'] = 'Attic/Info.plist'
  settings['ATTIC_DISPLAY_NAME'] = '$(ATTIC_MACOS_UNIT_HOST_PRODUCT_NAME)'
  settings['MARKETING_VERSION'] = '1.0'
  settings['CURRENT_PROJECT_VERSION'] = '1'
  # Socket-level MCP tests exercise the real loopback listener while retaining
  # the same local-only sandbox/network permissions as the application.
  settings['CODE_SIGN_ENTITLEMENTS'] = 'Attic/AtticNotesLocal.entitlements'
  settings['CODE_SIGN_STYLE'] = 'Automatic'
  settings['DEVELOPMENT_TEAM'] = 'ZGZWS73268'
  settings['ENABLE_APP_SANDBOX'] = 'YES'
  settings['ENABLE_HARDENED_RUNTIME'] = 'YES'
  # Xcode disables runtime automatically for an ad-hoc local override.
  settings['OTHER_CODE_SIGN_FLAGS'] = '--options runtime'
  settings['SWIFT_VERSION'] = '5.0'
  settings['SWIFT_STRICT_CONCURRENCY'] = 'minimal'
  settings['OTHER_SWIFT_FLAGS'] = '$(inherited) -DATTIC_LOCAL_ONLY -DATTIC_OPERATION_CRASH_TESTS'
  if config.name == 'Local'
    settings['OTHER_SWIFT_FLAGS'] += ' -DATTIC_IDLE_SAMPLER -DATTIC_FIRST_TOUCH_LOG'
    settings['GCC_PREPROCESSOR_DEFINITIONS'] = '$(inherited) ATTIC_IDLE_SAMPLER=1 ATTIC_FIRST_TOUCH_LOG=1'
  end
  settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = '$(inherited) ATTIC_UNIT_TEST_HOST'
  settings['SWIFT_OBJC_BRIDGING_HEADER'] = 'AtticUnitTestHost/InvisiblePresentation.h'
  # The crash-helper phase signs with the developer's identity outside a
  # script sandbox, as the former helper target's own CodeSign step did.
  settings['ENABLE_USER_SCRIPT_SANDBOXING'] = 'NO'
end


# Launch Services starts this nested background application independently of
# Attic's sandbox. It has no entitlements and never links the Attic data model.
agent_helper.build_configurations.each do |config|
  settings = config.build_settings
  settings['PRODUCT_NAME'] = 'AtticAgentHelper'
  settings['ATTIC_MACOS_BUNDLE_IDENTIFIER'] = 'com.taha.Attic'
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = '$(ATTIC_MACOS_BUNDLE_IDENTIFIER).AgentHelper'
  settings['GENERATE_INFOPLIST_FILE'] = 'YES'
  settings['INFOPLIST_KEY_LSUIElement'] = 'YES'
  settings['INFOPLIST_KEY_CFBundleDisplayName'] = 'Attic Agent Helper'
  settings['SWIFT_VERSION'] = '5.0'
  settings['SWIFT_STRICT_CONCURRENCY'] = 'minimal'
  settings['OTHER_SWIFT_FLAGS'] = '$(inherited) -DATTIC_LOCAL_ONLY'
  settings['CODE_SIGN_STYLE'] = 'Manual'
  settings['CODE_SIGN_INJECT_BASE_ENTITLEMENTS'] = 'NO'
  settings['ENABLE_APP_SANDBOX'] = 'NO'
  settings['ENABLE_HARDENED_RUNTIME'] = 'NO'
  settings['SKIP_INSTALL'] = 'YES'
end

unit_tests.build_configurations.each do |config|
  settings = config.build_settings
  # TEST_HOST is evaluated in the unit-test target's build-setting scope, so
  # keep ordinary Local/Debug runs usable when no isolated-host overrides are
  # supplied on the xcodebuild command line.
  settings['ATTIC_MACOS_UNIT_TEST_BUNDLE_IDENTIFIER'] = 'com.taha.AtticTests'
  settings['ATTIC_MACOS_UNIT_HOST_BUNDLE_IDENTIFIER'] = 'com.taha.Attic.UnitTestHost'
  settings['ATTIC_MACOS_UNIT_HOST_PRODUCT_NAME'] = 'AtticUnitTestHost'
  settings['ATTIC_MACOS_UNIT_HOST_EXECUTABLE_NAME'] = 'AtticUnitTestHost'
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = '$(ATTIC_MACOS_UNIT_TEST_BUNDLE_IDENTIFIER)'
  settings['GENERATE_INFOPLIST_FILE'] = 'YES'
  settings['SWIFT_VERSION'] = '5.0'
  settings['SWIFT_STRICT_CONCURRENCY'] = 'minimal'
  settings['OTHER_SWIFT_FLAGS'] = '$(inherited) -DATTIC_LOCAL_ONLY -DATTIC_OPERATION_CRASH_TESTS -module-alias Attic=AtticUnitTestHost'
  settings['OTHER_SWIFT_FLAGS'] += ' -DATTIC_IDLE_SAMPLER -DATTIC_FIRST_TOUCH_LOG' if config.name == 'Local'
  settings['CODE_SIGN_STYLE'] = 'Automatic'
  settings['DEVELOPMENT_TEAM'] = 'ZGZWS73268'
  settings['TEST_HOST'] = '$(BUILT_PRODUCTS_DIR)/$(ATTIC_MACOS_UNIT_HOST_PRODUCT_NAME).app/Contents/MacOS/$(ATTIC_MACOS_UNIT_HOST_EXECUTABLE_NAME)'
  settings['BUNDLE_LOADER'] = '$(TEST_HOST)'
end

round_trip_tests.build_configurations.each do |config|
  source = unit_tests.build_configurations.find { |candidate| candidate.name == config.name }
  config.build_settings = Marshal.load(Marshal.dump(source.build_settings))
  settings = config.build_settings
  settings['ATTIC_MACOS_ROUND_TRIP_TEST_BUNDLE_IDENTIFIER'] = 'com.taha.Attic.RoundTripTests'
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = '$(ATTIC_MACOS_ROUND_TRIP_TEST_BUNDLE_IDENTIFIER)'
  settings['OTHER_SWIFT_FLAGS'] += ' -DATTIC_GENERATED_TESTS'
end

ui_tests.build_configurations.each do |config|
  settings = config.build_settings
  settings['ATTIC_MACOS_UI_TEST_BUNDLE_IDENTIFIER'] = 'com.taha.AtticUITests'
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = '$(ATTIC_MACOS_UI_TEST_BUNDLE_IDENTIFIER)'
  settings['GENERATE_INFOPLIST_FILE'] = 'YES'
  settings['SWIFT_VERSION'] = '5.0'
  settings['SWIFT_STRICT_CONCURRENCY'] = 'minimal'
  settings['CODE_SIGN_STYLE'] = 'Automatic'
  settings['DEVELOPMENT_TEAM'] = 'ZGZWS73268'
  settings['TEST_TARGET_NAME'] = 'Attic'
end

mobile_app.build_configurations.each do |config|
  settings = config.build_settings
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.emanueledipietro.Attic'
  settings['PRODUCT_NAME'] = '$(TARGET_NAME)'
  settings['PRODUCT_MODULE_NAME'] = 'AtticMobile'
  settings['GENERATE_INFOPLIST_FILE'] = 'NO'
  settings['INFOPLIST_FILE'] = 'AtticMobile/Info.plist'
  settings['CODE_SIGN_ENTITLEMENTS'] = 'AtticMobile/AtticMobile.entitlements'
  settings['CODE_SIGN_STYLE'] = 'Automatic'
  settings['DEVELOPMENT_TEAM'] = 'HR24WHR326'
  settings['ASSETCATALOG_COMPILER_APPICON_NAME'] = 'AppIcon'
  settings['ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME'] = 'AccentColor'
  settings['SWIFT_VERSION'] = '5.0'
  settings['SWIFT_STRICT_CONCURRENCY'] = 'minimal'
  settings['SWIFT_EMIT_LOC_STRINGS'] = 'YES'
  settings['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
  settings['SDKROOT'] = 'iphoneos'
  settings['SUPPORTED_PLATFORMS'] = 'iphoneos iphonesimulator'
  settings['TARGETED_DEVICE_FAMILY'] = '1'
  settings['SUPPORTS_MACCATALYST'] = 'NO'
  settings['MARKETING_VERSION'] = '1.0'
  settings['CURRENT_PROJECT_VERSION'] = '9'
  settings['ICLOUD_CONTAINER_ENVIRONMENT'] = config.name == 'Release' ? 'Production' : 'Development'
  settings['APS_ENVIRONMENT'] = config.name == 'Release' ? 'production' : 'development'
  abort "Mismatched AtticMobile CloudKit/APNs environment for #{config.name}" unless
    (settings['ICLOUD_CONTAINER_ENVIRONMENT'] == 'Production') ==
      (settings['APS_ENVIRONMENT'] == 'production')
end

mobile_tests.build_configurations.each do |config|
  settings = config.build_settings
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.emanueledipietro.AtticMobileTests'
  settings['GENERATE_INFOPLIST_FILE'] = 'YES'
  settings['SWIFT_VERSION'] = '5.0'
  settings['SWIFT_STRICT_CONCURRENCY'] = 'minimal'
  settings['CODE_SIGN_STYLE'] = 'Automatic'
  settings['DEVELOPMENT_TEAM'] = 'HR24WHR326'
  settings['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
  settings['SDKROOT'] = 'iphoneos'
  settings['SUPPORTED_PLATFORMS'] = 'iphoneos iphonesimulator'
  settings['TARGETED_DEVICE_FAMILY'] = '1'
  settings['TEST_HOST'] = '$(BUILT_PRODUCTS_DIR)/AtticMobile.app/AtticMobile'
  settings['BUNDLE_LOADER'] = '$(TEST_HOST)'
end

mobile_ui_tests.build_configurations.each do |config|
  settings = config.build_settings
  settings['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.emanueledipietro.AtticMobileUITests'
  settings['GENERATE_INFOPLIST_FILE'] = 'YES'
  settings['SWIFT_VERSION'] = '5.0'
  settings['SWIFT_STRICT_CONCURRENCY'] = 'minimal'
  settings['CODE_SIGN_STYLE'] = 'Automatic'
  settings['DEVELOPMENT_TEAM'] = 'HR24WHR326'
  settings['IPHONEOS_DEPLOYMENT_TARGET'] = '17.0'
  settings['SDKROOT'] = 'iphoneos'
  settings['SUPPORTED_PLATFORMS'] = 'iphoneos iphonesimulator'
  settings['TARGETED_DEVICE_FAMILY'] = '1'
  settings['TEST_TARGET_NAME'] = 'AtticMobile'
end

# xcodeproj includes the current random project/target UUIDs in proxy paths when
# predictabilizing target dependencies. Stable placeholders remove that random
# input; the real deterministic UUIDs are restored immediately afterwards.
target_proxies = project.objects.grep(Xcodeproj::Project::Object::PBXContainerItemProxy)
proxy_targets = target_proxies.to_h do |proxy|
  target = project.targets.find { |candidate| candidate.uuid == proxy.remote_global_id_string }
  abort "Missing target for dependency proxy #{proxy.uuid}" unless target

  [proxy, target]
end
proxy_targets.each_with_index do |(proxy, _target), index|
  proxy.container_portal = 'PROJECT'
  proxy.remote_global_id_string = "DEPENDENCY_TARGET_#{index}"
end
project.predictabilize_uuids
proxy_targets.each do |proxy, target|
  proxy.container_portal = project.root_object.uuid
  proxy.remote_global_id_string = target.uuid
end

target_attributes = project.root_object.attributes['TargetAttributes'] ||= {}
target_attributes[mobile_app.uuid] = {
  'SystemCapabilities' => {
    'com.apple.BackgroundModes' => { 'enabled' => 1 },
    'com.apple.iCloud' => { 'enabled' => 1 },
    'com.apple.Push' => { 'enabled' => 1 }
  }
}

scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(app)
scheme.build_action.entries.last.build_for_testing = false
scheme.add_build_target(unit_host, false)
scheme.set_launch_target(app)
scheme.launch_action.build_configuration = 'Local'
scheme.add_test_target(unit_tests)
scheme.add_test_target(round_trip_tests)
scheme.test_action.environment_variables = Xcodeproj::XCScheme::EnvironmentVariables.new([
  { key: 'ATTIC_TESTING', value: '1', enabled: true }
])
scheme.save_as(staged_project_path, 'Attic', true)

round_trip_scheme = Xcodeproj::XCScheme.new
round_trip_scheme.add_build_target(unit_host, false)
round_trip_scheme.add_test_target(round_trip_tests)
round_trip_scheme.test_action.build_configuration = 'Local'
round_trip_scheme.test_action.environment_variables = Xcodeproj::XCScheme::EnvironmentVariables.new([
  { key: 'ATTIC_TESTING', value: '1', enabled: true }
])
round_trip_scheme.save_as(staged_project_path, 'AtticRoundTrips', true)

ui_scheme = Xcodeproj::XCScheme.new
ui_scheme.add_build_target(app)
ui_scheme.set_launch_target(app)
ui_scheme.launch_action.build_configuration = 'Local'
ui_scheme.add_test_target(ui_tests)
ui_scheme.test_action.environment_variables = Xcodeproj::XCScheme::EnvironmentVariables.new([
  { key: 'ATTIC_TESTING', value: '1', enabled: true }
])
ui_scheme.save_as(staged_project_path, 'AtticUI', true)

mobile_scheme = Xcodeproj::XCScheme.new
mobile_scheme.add_build_target(mobile_app)
mobile_scheme.set_launch_target(mobile_app)
mobile_scheme.launch_action.build_configuration = 'Local'
mobile_scheme.add_test_target(mobile_tests)
mobile_scheme.add_test_target(mobile_ui_tests)
mobile_scheme.test_action.environment_variables = Xcodeproj::XCScheme::EnvironmentVariables.new([
  { key: 'ATTIC_TESTING', value: '1', enabled: true }
])
mobile_scheme.save_as(staged_project_path, 'AtticMobile', true)

lab_scheme = Xcodeproj::XCScheme.new
[canvas_lab, canvas_driver, canvas_recorder, canvas_tests].each { |target| lab_scheme.add_build_target(target) }
lab_scheme.set_launch_target(canvas_lab)
lab_scheme.launch_action.build_configuration = 'Local'
lab_scheme.save_as(staged_project_path, 'CanvasLab', true)

# Keep target UUIDs stable when the macOS source graph changes. The checked-in
# schemes are part of the generated project contract, and changing only the
# macOS target's source list must not churn their buildable references.
stable_target_uuids = {
  app => 'A7714C2169D9DBD5A01DC94837E1C051',
  unit_host => '91B51DB0FF2546EAAA06E2521BC7D6A8',
  agent_helper => 'A6E1A6E1A6E1A6E1A6E1A6E1A6E1A6E1',
  unit_tests => '6276F3101BBBD6791E37F0DC63F158C3',
  round_trip_tests => 'F3330000000000000000000000000001',
  ui_tests => '29D42C445B39133F6CE8ED3394F0BD54',
  mobile_app => '6A9C0775F09BF19B3C70496EEC4AF237',
  mobile_tests => 'A7E2FBB4FDEEC93FE643B32D6940915E',
  mobile_ui_tests => '1BD194A0EE08899209C8473CFFD68DA0',
  canvas_lab => 'CA440000000000000000000000000001',
  canvas_driver => 'CA440000000000000000000000000002',
  canvas_recorder => 'CA440000000000000000000000000003',
  canvas_tests => 'CA440000000000000000000000000004'
}.freeze

project.save

project_file = File.join(staged_project_path, 'project.pbxproj')
project_contents = File.read(project_file)
stable_target_uuids.each do |target, stable_uuid|
  project_contents.gsub!(target.uuid, stable_uuid)
end
project_contents.sub!("\tobjectVersion = 77;", "\tobjectVersion = 71;")
project_contents.gsub!(/^\s*minimizedProjectReferenceProxies = 0;\n/, '')
project_contents.gsub!(/^\s*preferredProjectObjectVersion = 77;\n/, '')
File.write(project_file, project_contents)

['Attic', 'AtticUI', 'AtticMobile', 'AtticRoundTrips', 'CanvasLab'].each do |scheme_name|
  scheme_file = File.join(
    staged_project_path,
    'xcshareddata',
    'xcschemes',
    "#{scheme_name}.xcscheme"
  )
  scheme_contents = File.read(scheme_file)
  stable_target_uuids.each do |target, stable_uuid|
    scheme_contents.gsub!(target.uuid, stable_uuid)
  end
  File.write(scheme_file, scheme_contents)
end

# Package.resolved is resolver output, not generator output. Preserve the
# checked-in lockfile across atomic regeneration, including --output checks.
resolved = File.join(DEFAULT_PROJECT_PATH, 'project.xcworkspace/xcshareddata/swiftpm/Package.resolved')
if File.file?(resolved)
  destination = File.join(staged_project_path, 'project.xcworkspace/xcshareddata/swiftpm')
  FileUtils.mkdir_p(destination)
  FileUtils.cp(resolved, destination)
end

Xcodeproj::Project.open(staged_project_path)

backup_path = "#{project_path}.backup-#{Process.pid}-#{SecureRandom.hex(4)}"
FileUtils.mv(project_path, backup_path) if File.exist?(project_path)
begin
  FileUtils.mv(staged_project_path, project_path)
rescue StandardError
  FileUtils.mv(backup_path, project_path) if File.exist?(backup_path) && !File.exist?(project_path)
  raise
ensure
  FileUtils.rm_rf(backup_path) if File.exist?(project_path)
  FileUtils.rm_rf(staging_directory)
end

puts "Generated #{project_path}"
