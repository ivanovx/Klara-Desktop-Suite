AppImage оркестраторът (appd / apporchd) е един от най-критичните компоненти в архитектурата, защото при „AppImage-only“ модел той замества едновременно пакетния мениджър, systemd лаунчера и sandbox/cgroup координатора.

Най-чистият подход е да го реализираш на Go (за да споделя протокола, типовете и Unix сокет библиотеките с ttbusd) като отделен демон, който стои между шината (ttbusd), файловата система и Linux ядрото (cgroup v2, FUSE, pidfd).

1. Роли и отговорности на оркестратора
Discovery & Cataloger (Индексиране):

Наблюдава ~/Applications и /opt/ShellApps чрез inotify.

При нов/променен .AppImage: проверява +x права, изчислява SHA-256 (за идентичност и ACL в ttbusd), монтира или чете --appimage-offset / squashfs метаданните (.desktop, икони, MimeType, StartupWMClass) и ги кешира в ~/.cache/shell/apps/.

Публикува Notice(catalog.app_registered) / catalog.app_removed през ttbusd.

Lifecycle & Process Orchestrator (Стартиране и изолация):

При Request(app.launch, package_id):

Създава отделен cgroup v2 slice (напр. app-<package_id>-<instance_id>.scope), за да следи всички дъщерни процеси, дори ако AppImage-ът е wrapper скрипт.

Проверява наличието на FUSE (/dev/fuse + fusermount3); при проблем автоматично прави fallback към --appimage-extract-and-run (в изолирана временна директория в ~/.cache/shell/run/).

Инжектира средата: WAYLAND_DISPLAY, TTBUS_SOCK, XDG_RUNTIME_DIR и уникален APP_INSTANCE_ID.

Отваря pidfd за наблюдение на главния процес и следи състоянието му без polling.

Window-to-App Binder (Свързване с Wayland хоста):

Предава на ttbusd двойката { package_id, instance_id, cgroup_path, pid }.

Когато Wayland композиторът получи нов xdg_toplevel, той чете SO_PEERCRED / /proc/<pid>/cgroup на клиента, намира package_id и праща Notice(window.opened, window_id, package_id). Така Dock-ът винаги знае коя икона „държи“ прозореца.

Health, Quotas & Graceful Shutdown:

Следи за забивания, излизания с грешка (изпраща Notice(app.launch_failed) с код и stderr лог към Flutter) и ресурсни лимити (RAM/CPU тегло през cgroup).

При Request(app.uninstall) или при затваряне от Dock: изпраща SIGTERM на cgroup-а, чака кратко (напр. 3 сек.), след това SIGKILL, почиства временните FUSE/extract директории и обновява каталога.

2. Архитектурен поток
Mermaid

Diagram

Code

3. Договор с ttbusd (ключови съобщения)
Команди (Request → Reply/Error):

app.install { "source_path": "..." } → валидира, копира/премества, слага +x, вади метаданни и връща AppCatalogItem.

app.launch { "package_id": "...", "args": [], "uri": "..." } → връща { "instance_id": "...", "cgroup": "..." }.

app.stop { "package_id": "...", "instance_id": "...", "force": false } → спира инстанцията.

app.uninstall { "package_id": "..." } → затваря процеси, чисти кеш и изтрива файла.

Събития (Notice):

catalog.app_registered / catalog.app_removed / catalog.app_updated

app.starting (пуска bounce анимацията в Dock)

app.exited { "package_id": "...", "instance_id": "...", "exit_code": 0 }

app.launch_failed { "package_id": "...", "reason": "fuse_unavailable", "detail": "..." }

4. Минимален план за първата версия (MVP)
Индексатор: Скениране на ~/Applications при старт + inotify + извличане на .desktop и PNG/SVG икона.

Launcher с cgroup v2: Пускане на .AppImage в собствен scope (или systemd-run --user --scope), инжектиране на WAYLAND_DISPLAY и TTBUS_SOCK.

Fallback: Автоматично превключване към --appimage-extract-and-run при липсващ FUSE.

Интеграция с Dock: Излъчване на app.starting, window.opened (от Wayland хоста) и app.exited.

Искаш ли да разпишем конкретния Go скелет за оркестратора (структурата на пакетите, cgroup v2 + FUSE fallback логиката и ttbusd хендлърите)?