{{flutter_js}}
{{flutter_build_config}}

// 自定义启动脚本：刻意不传 serviceWorkerSettings。
// Flutter 自带的 flutter_service_worker.js 在新版中只做「自我注销」，
// 而且要页面里已存在注册时才会被写回注册表，从而顶掉我们自己的 sw.js。
// PWA 的离线与可安装能力统一交给 web/sw.js，由 index.html 注册。
_flutter.loader.load();
