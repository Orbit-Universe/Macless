# tv-icon.rb <ios dir> <app target>: print the name of the project's own Apple TV icon (a .brandassets in one of its
# catalogs), or nothing. ios/ can be a cached copy patch_project.rb has been over; that keeps the project's own
# setting in RNIOS_APPICON_NAME.
require 'xcodeproj'

ios, target_name = ARGV
abort 'usage: tv-icon.rb <ios dir> <target>' unless ios && target_name
path = Dir[File.join(ios, '*.xcodeproj')].reject { |p| p.include?('Pods') }.first or abort "no .xcodeproj in #{ios}"
target = Xcodeproj::Project.open(path).native_targets.find { |t| t.name == target_name } or abort "no target #{target_name}"
s = (target.build_configurations.find { |c| c.name == 'Release' } || target.build_configurations.first).build_settings
name = (s['RNIOS_APPICON_NAME'] || s['ASSETCATALOG_COMPILER_APPICON_NAME']).to_s
puts name if !name.empty? && Dir[File.join(ios, target_name, '**', '*.brandassets')].any? { |d| File.basename(d, '.brandassets') == name }
