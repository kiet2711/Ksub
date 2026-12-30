Pod::Spec.new do |s|
  s.name             = 'KsubTinyAsr'
  s.version          = '0.1.0'
  s.summary          = 'On-device TinyASR (Telegram Zipformer INT4) native bridge for Ksub iOS.'
  s.homepage         = 'https://github.com/dkaraush/tinyasr'
  s.license          = { :type => 'Apache-2.0' }
  s.author           = { 'Ksub' => 'dev@ksub.local' }
  s.source           = { :path => '.' }

  s.platform         = :ios, '15.5'
  s.swift_version    = '5.9'
  s.static_framework = true

  s.dependency 'Flutter'
  s.source_files        = 'Classes/**/*.{h,c,swift}'
  s.public_header_files = 'Classes/KsubTinyAsrBridge.h'
  s.preserve_paths      = 'Include/*.h', 'Vendor/*.a', 'build_ios.sh'
  s.frameworks          = 'AVFoundation', 'CoreMedia', 'Foundation', 'Security'

  vendor_lib = File.join(__dir__, 'Vendor', 'libtinyasr.a')
  if File.exist?(vendor_lib)
    Pod::UI.puts '[KsubTinyAsr] Linking prebuilt static Vendor/libtinyasr.a'
    s.vendored_libraries = 'Vendor/libtinyasr.a'
    s.pod_target_xcconfig = {
      'HEADER_SEARCH_PATHS' => '"$(PODS_TARGET_SRCROOT)/Include"',
      'GCC_PREPROCESSOR_DEFINITIONS' => '$(inherited) KSUB_TINYASR_LINKED=1',
      'SWIFT_ACTIVE_COMPILATION_CONDITIONS' => '$(inherited) KSUB_TINYASR_LINKED'
    }
  else
    Pod::UI.puts '[KsubTinyAsr] Vendor/libtinyasr.a not found — building graceful stub (run ios/KsubTinyAsr/build_ios.sh on macOS to link TinyASR)'
    s.pod_target_xcconfig = {
      'HEADER_SEARCH_PATHS' => '"$(PODS_TARGET_SRCROOT)/Include"'
    }
  end
end
