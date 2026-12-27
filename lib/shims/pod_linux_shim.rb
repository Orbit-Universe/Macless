# Loaded into CocoaPods via RUBYOPT=-r<this file> so `pod install` runs on Linux.
# It only papers over host-tool differences; it never changes what gets built.
require 'open3'

module RNIOSLinuxShim
  # Expo's precompiled_modules.rb calls /usr/bin/tar expecting bsdtar member globbing.
  # On Ubuntu /usr/bin/tar is GNU tar, so route those calls to bsdtar (libarchive-tools).
  def self.rewrite(args)
    return args unless args.first == '/usr/bin/tar'
    [ENV['RNIOS_BSDTAR'] || 'bsdtar', *args.drop(1)]
  end

  module Open3Patch
    %i[capture2 capture2e capture3 popen2 popen2e popen3].each do |m|
      define_method(m) do |*args, **kw, &blk|
        super(*RNIOSLinuxShim.rewrite(args), **kw, &blk)
      end
    end
  end
end

Open3.singleton_class.prepend(RNIOSLinuxShim::Open3Patch)
