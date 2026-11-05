Pod::Spec.new do |s|
  s.name = 'FacetSDK'
  s.version = '1.0.2'
  s.summary = 'Facet in-process mobile inspection SDK.'
  s.homepage = 'https://github.com/namezzb/facet'
  s.license = { :type => 'Proprietary' }
  s.author = { 'Facet' => 'facet@example.invalid' }
  s.source = { :path => '.' }
  s.ios.deployment_target = '13.0'
  s.swift_version = '5.9'
  s.source_files = 'Sources/**/*.{swift,h,m}'
  s.public_header_files = 'Sources/FacetSDKObjC/include/*.h'
  s.frameworks = 'Foundation', 'Network', 'UIKit', 'CoreText', 'UserNotifications', 'AVFoundation', 'CoreImage', 'CoreMedia', 'CoreVideo', 'QuartzCore', 'ReplayKit', 'VideoToolbox'
  # 包版本带进运行时（getDeviceInfo 自报，快照元数据据此记下是哪版 SDK 采的）。
  # MTL 构建时注入 MUPP_VERSION_NAME（发布版本，含 -SNAPSHOT 后缀）；本地构建退回 s.version。
  sdk_package_version = ENV['FACET_SDK_VERSION'].to_s.strip
  sdk_package_version = s.version.to_s if sdk_package_version.empty?
  s.pod_target_xcconfig = {
    'BUILD_LIBRARY_FOR_DISTRIBUTION' => 'YES',
    'DEFINES_MODULE' => 'YES',
    'GCC_PREPROCESSOR_DEFINITIONS' => "$(inherited) FACET_SDK_PACKAGE_VERSION=\\\"#{sdk_package_version}\\\""
  }
end
