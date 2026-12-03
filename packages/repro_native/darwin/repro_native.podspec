Pod::Spec.new do |s|
  s.name             = 'repro_native'
  s.version          = '0.0.1'
  s.summary          = 'Test-only native helpers for spinner_repro.'
  s.description      = <<-DESC
Drives an external texture so the engine redraws the last frame without running
Dart, and reports the CPU time of every thread. Only for spinner_repro.
                       DESC
  s.homepage         = 'https://github.com/mohamedalsamrai/spinner_repro'
  s.license          = { :type => 'BSD', :text => 'Test-only code for spinner_repro.' }
  s.author           = { 'spinner_repro' => 'noreply@example.com' }
  s.source           = { :path => '.' }
  s.source_files     = 'repro_native/Sources/repro_native/**/*.swift'
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '15.0'
  s.osx.deployment_target = '12.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  s.swift_version = '5.0'
end
