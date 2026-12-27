# Summarise an Xcode workspace's targets: sources by language, script phases, product types.
# Usage: ruby inspect-pods.rb <ios dir>
require 'xcodeproj'

ios = ARGV[0] or abort 'usage: inspect-pods.rb <ios dir>'
projects = Dir[File.join(ios, '*.xcodeproj')] + [File.join(ios, 'Pods', 'Pods.xcodeproj')]
totals = Hash.new(0)
projects.each do |pp|
  next unless File.exist?(pp)
  proj = Xcodeproj::Project.open(pp)
  puts "== #{File.basename(pp)}"
  proj.native_targets.sort_by(&:name).each do |t|
    exts = t.source_build_phase.files_references.compact.map { |f| File.extname(f.path.to_s) }
    counts = exts.tally
    counts.each { |k, v| totals[k] += v }
    scripts = t.shell_script_build_phases.map(&:name)
    puts format('  %-45s %-28s %-40s %s', t.name, t.product_type.to_s.sub('com.apple.product-type.', ''),
                counts.map { |k, v| "#{k}:#{v}" }.join(' '), scripts.empty? ? '' : "scripts=#{scripts.inspect}")
  end
end
puts "== total sources: #{totals.sort_by { |_, v| -v }.map { |k, v| "#{k}:#{v}" }.join(' ')}"
