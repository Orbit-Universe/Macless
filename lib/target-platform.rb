# target-platform.rb <ios dir> <app target>: print the SDK the app target builds for: iphoneos or appletvos.
#
# An Apple TV project looks like an iPhone one (same ios/ folder, same tools) except for its SDKROOT, which
# @react-native-tvos/config-tv sets on the project or the target during `expo prebuild`.
require 'xcodeproj'

ios, target_name = ARGV
abort 'usage: target-platform.rb <ios dir> <target>' unless ios && target_name
path = Dir[File.join(ios, '*.xcodeproj')].reject { |p| p.include?('Pods') }.first or abort "no .xcodeproj in #{ios}"
proj = Xcodeproj::Project.open(path)
target = proj.native_targets.find { |t| t.name == target_name } or abort "no target #{target_name}"
release = ->(list) { list.find { |c| c.name == 'Release' } || list.first }
sdk = [target, proj].map { |o| release.(o.build_configurations)&.build_settings&.[]('SDKROOT') }.compact.first.to_s
puts sdk.start_with?('appletv') ? 'appletvos' : 'iphoneos'
