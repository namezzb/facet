Pod::Spec.new do |s|
  s.name             = 'facet_flutter'
  s.version          = '0.1.1'
  s.summary          = 'Facet Flutter view tree collector'
  s.homepage         = 'https://github.com/namezzb/facet'
  s.license          = { :type => 'MIT' }
  s.author           = 'Facet'
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.dependency 'FacetSDK'
  s.platform         = :ios, '13.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version    = '5.0'
end
