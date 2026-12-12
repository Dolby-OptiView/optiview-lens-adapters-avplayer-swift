Pod::Spec.new do |s|
  s.name             = 'OptiView-Lens-Adapters-AVPlayer'
  s.module_name      = 'LensAdaptersAVPlayer'
  s.version          = '1.0.1'
  s.summary          = 'OptiView Lens adapter for AVPlayer'
  s.homepage         = 'https://github.com/Dolby-OptiView/optiview-lens-adapters'
  s.license          = { :type => 'MIT' }
  s.author           = 'Dolby Laboratories'
  s.source           = { :git => 'https://github.com/Dolby-OptiView/optiview-lens-adapters-avplayer-swift.git', :tag => s.version.to_s }

  s.platforms        = { :ios => '13.0', :tvos => '13.0' }
  s.source_files     = 'Sources/LensAdaptersAVPlayer/**/*'
  s.static_framework = true
  s.swift_versions   = ['5.10']
  s.frameworks       = 'AVFoundation'

  s.dependency 'OptiViewLensSDK', '~> 1.0'
end
