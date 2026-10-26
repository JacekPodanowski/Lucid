Pod::Spec.new do |s|
  s.name             = 'lucid_native'
  s.version          = '0.1.0'
  s.summary          = 'Lucid iOS helpers: m4a decoding and battery state.'
  s.description      = 'Same method channel as the Android plugin (lucid/transcription).'
  s.homepage         = 'https://example.invalid'
  s.license          = { :type => 'Proprietary' }
  s.author           = { 'Lucid' => 'none@example.invalid' }
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.libraries        = 'bz2'
  s.platform         = :ios, '15.0'
  s.swift_version    = '5.0'
end
