{{flutter_js}}
{{flutter_build_config}}

// 日本語・絵文字などの予備フォントを Google Fonts ではなくこのサーバー（web/fonts）から読む。
// ネットにつながっていなくても、見張り役（share-sw.js）が覚えた分で文字が出る
_flutter.loader.load({
  config: { fontFallbackBaseUrl: '/app/fonts/' },
});
