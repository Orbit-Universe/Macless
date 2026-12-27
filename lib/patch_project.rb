# patch_project.rb <ios dir> <app target> <actool path> [iphoneos|appletvos] [Apple TV icon name]
#
# Prepares a prebuilt Expo/RN Xcode project for a Linux build. Applied to a staging copy, never to
# the user's checkout. Changes:
#   * ASSETCATALOG_EXEC -> rnios-actool (Linux asset catalog compiler)
#   * storyboards removed from the Resources phase (no Linux ibtool); the launch screen is replaced
#     by a UILaunchScreen Info.plist dict later in the pipeline
#   * Icon Composer `.icon` bundles removed from Resources; ASSETCATALOG_COMPILER_APPICON_NAME=AppIcon
#   * code signing disabled inside the build (rcodesign signs the finished bundle)
require 'json'
require 'xcodeproj'

ios, target_name, actool = ARGV[0], ARGV[1], ARGV[2]
tv = ARGV[3] == 'appletvos'
abort 'usage: patch_project.rb <ios dir> <target> <actool>' unless ios && target_name && actool

proj_path = Dir[File.join(ios, '*.xcodeproj')].reject { |p| p.include?('Pods') }.first
proj = Xcodeproj::Project.open(proj_path)
target = proj.native_targets.find { |t| t.name == target_name } or abort "no target #{target_name}"

removed = []
target.resources_build_phase.files.dup.each do |bf|
  path = bf.file_ref&.path.to_s
  if path.end_with?('.storyboard', '.xib', '.icon')
    removed << path
    target.resources_build_phase.remove_build_file(bf)
  end
end

settings = {
  'ASSETCATALOG_EXEC' => actool,
  'ASSETCATALOG_COMPILER_APPICON_NAME' => 'AppIcon',
  'CODE_SIGNING_ALLOWED' => 'NO',
  'CODE_SIGNING_REQUIRED' => 'NO',
  'CODE_SIGN_IDENTITY' => '',
  'DEVELOPMENT_TEAM' => '',
  'ENABLE_USER_SCRIPT_SANDBOXING' => 'NO',
  # Debug only: keep the code in the main executable instead of <App>.debug.dylib (for Xcode previews).
  'ENABLE_DEBUG_DYLIB' => 'NO',
  # llvm-objcopy crashes stripping a linked app extension while copying it into the app. The linker has already
  # dropped its debug info and local symbols, so there is nothing left to gain.
  'COPY_PHASE_STRIP' => 'NO',
}
# Apple TV icons are brand assets. An empty name means there are none. The project's own name is kept for the next
# build, because ios/ may be reused (tv-icon.rb reads it).
if tv
  settings['ASSETCATALOG_COMPILER_APPICON_NAME'] = ARGV[4].to_s
  target.build_configurations.each { |c| c.build_settings['RNIOS_APPICON_NAME'] ||= c.build_settings['ASSETCATALOG_COMPILER_APPICON_NAME'].to_s }
end
target.build_configurations.each { |c| settings.each { |k, v| c.build_settings[k] = v } }

# App extensions (widgets, share sheets...) are built along with the app: same signing and tool settings,
# but no app icon of their own.
extensions = proj.native_targets.select { |t| %w[com.apple.product-type.app-extension com.apple.product-type.tv-app-extension].include?(t.product_type) }
extensions.each do |t|
  t.build_configurations.each do |c|
    settings.each { |k, v| c.build_settings[k] = v unless k == 'ASSETCATALOG_COMPILER_APPICON_NAME' }
  end
  sb = t.resources_build_phase.files.map { |bf| bf.file_ref&.path.to_s }.select { |f| f.end_with?('.storyboard', '.xib') }
  abort "extension #{t.name} uses #{sb.join(', ')}: storyboards can't be compiled on Linux" unless sb.empty?
end
puts "extensions: #{extensions.map(&:name).join(', ')}" unless extensions.empty?
# sign.sh needs each extension's entitlements file: {"<Product>.appex": "/abs/path.entitlements"}.
ents = extensions.to_h do |t|
  bs = t.build_configurations.first.build_settings
  name = bs['PRODUCT_NAME'].to_s.gsub(/\$[({]TARGET_NAME[^)}]*[)}]/, t.name)
  name = t.name if name.empty? || name.include?('$')
  ent = bs['CODE_SIGN_ENTITLEMENTS'].to_s.gsub(/\$[({]SRCROOT[)}]\/?/, '')
  ["#{name}.appex", ent.empty? ? nil : File.expand_path(ent, ios)]
end
File.write(File.join(ios, 'rnios-extensions.json'), JSON.pretty_generate(ents))

# Xcode runs script phases with /bin/sh, which is bash on macOS but dash on Ubuntu. RN/Expo/CocoaPods
# scripts rely on bash (`source`, `set -o pipefail`, arrays), so run every phase with bash.
def bashify(project)
  project.targets.each do |t|
    t.build_phases.grep(Xcodeproj::Project::Object::PBXShellScriptBuildPhase).each do |ph|
      ph.shell_path = '/bin/bash' if ph.shell_path.nil? || ph.shell_path == '/bin/sh'
    end
  end
end
bashify(proj)

# The npm `xcode` library (expo-widgets and other config plugins) can write `explicitFileType = undefined`.
# SwiftBuild takes it literally and silently leaves the file out of the build, so drop it: lastKnownFileType applies.
proj.files.select { |f| f.explicit_file_type == 'undefined' }.each do |f|
  f.explicit_file_type = nil
  puts "file type of #{f.path}: using #{f.last_known_file_type || 'its extension'}"
end
proj.save
puts "patched #{File.basename(proj_path)}: removed #{removed.inspect}"

# Pods project: same signing/sandbox settings so resource bundles don't try to sign.
pods = File.join(ios, 'Pods', 'Pods.xcodeproj')
if File.exist?(pods)
  pp = Xcodeproj::Project.open(pods)
  # CocoaPods marks project-scope headers ATTRIBUTES = (Project, ). "Project" is Xcode's default
  # visibility and xtool 2.0.0-beta.2's pbxproj reader rejects it ("not a known ATTRIBUTES value"),
  # so drop it. Public/Private are kept.
  stripped = 0
  pp.objects.grep(Xcodeproj::Project::Object::PBXBuildFile).each do |bf|
    attrs = bf.settings && bf.settings['ATTRIBUTES']
    next unless attrs.is_a?(Array) && attrs.include?('Project')
    attrs = attrs - ['Project']
    stripped += 1
    if attrs.empty?
      bf.settings.delete('ATTRIBUTES')
      bf.settings = nil if bf.settings.empty?
    else
      bf.settings['ATTRIBUTES'] = attrs
    end
  end
  puts "Pods: stripped 'Project' header attribute from #{stripped} build files"
  pp.targets.each do |t|
    t.build_configurations.each do |c|
      c.build_settings['CODE_SIGNING_ALLOWED'] = 'NO'
      c.build_settings['ASSETCATALOG_EXEC'] = actool
      c.build_settings['ENABLE_USER_SCRIPT_SANDBOXING'] = 'NO'
      # clang 21 crashes on tvOS while checking doc comments (-Wdocumentation) in expo-modules-core's
      # SwiftUIVirtualViewObjC.mm. It's only a warning, so TV builds do without it. Not changed for iPhone, where it
      # doesn't crash and the setting would throw away every compile cache.
      c.build_settings['CLANG_WARN_DOCUMENTATION_COMMENTS'] = 'NO' if tv
    end
  end
  bashify(pp)
  pp.save

  # CocoaPods' generated helper scripts (…-xcframeworks.sh, …-frameworks.sh, …-resources.sh) start
  # with #!/bin/sh but use bash syntax.
  Dir[File.join(ios, 'Pods', 'Target Support Files', '**', '*.sh')].each do |f|
    src = File.read(f)
    next unless src.start_with?("#!/bin/sh\n")
    File.write(f, src.sub("#!/bin/sh\n", "#!/bin/bash\n"))
  end
end
