# Snowflake（Tor のブリッジ）。tladesignz/IPtProxy 5.7.0 に入っている、ビルド済みの IPtProxy.xcframework をそのまま使う
# （公開の podspec は Go から作り直すので、クラウドの Mac では重い）。
# xcframework は ios-test.yml / ios-tor-check.yml が、タグのコミットを確かめてから取ってくる
Pod::Spec.new do |s|
  s.name     = 'IPtProxy'
  s.version  = '5.7.0'
  s.summary  = 'Snowflake pluggable transport (prebuilt IPtProxy 5.7.0)'
  s.homepage = 'https://github.com/tladesignz/IPtProxy'
  s.license  = { :type => 'MIT' }
  s.authors  = { 'Benjamin Erhart' => 'berhart@netzarchitekten.com' }
  s.source   = { :git => 'https://github.com/tladesignz/IPtProxy.git', :tag => '5.7.0' }
  s.platform = :ios, '15.0'
  s.vendored_frameworks = 'IPtProxy.xcframework'
  s.libraries = 'resolv'
end
