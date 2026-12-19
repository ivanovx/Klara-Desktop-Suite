# Pod

Инсталира, индексира, пуска и спира AppImage приложенията на Klara. Моделът е
като `.dmg` + Applications: едно приложение е един файл в `~/Applications`.

| Програма | Роля |
|---|---|
| `ttbusd` | шината: `Notice`, `Request`, `Offer` през `$XDG_RUNTIME_DIR/ttbus.sock` |
| `appd` | каталогът и процесите |
| `podctl` | същото от терминал |
| `sessiond` | заключване, захранване и акаунти (виж [session/README.md](../session/README.md)) |

```sh
go build -o bin/ ./cmd/...
go test -race ./...
bin/ttbusd & bin/appd &
bin/podctl install ~/Downloads/Krita.AppImage
bin/podctl list
bin/podctl launch krita            # podctl ps, stop, uninstall, watch
```

`klara-session` пуска трите услуги сам. Без него: програмите в `~/.local/bin`, файловете от `systemd/` в
`~/.config/systemd/user/`, после `systemctl --user enable --now ttbusd appd sessiond`.

## Как работи

- **Индексиране.** `appd` следи `~/Applications` и `/opt/ShellApps` с inotify.
  Име, версия, икона и MIME типове се четат с `unsquashfs`, **без файлът да се
  изпълнява**. Файл, копиран направо в папката, също се появява и получава `+x`.
- **Инсталиране.** Копие под временно име, проверка, после преименуване. Друга
  версия на същото приложение се сменя само с `replace`.
- **Пускане.** Всяко копие е в собствен `app-klara.pod-<пакет>-<копие>.scope`.
  Без работещ FUSE се ползва `--appimage-extract-and-run` в `~/.cache/shell/run/`.
- **Спиране.** SIGTERM до цялата cgroup, три секунди, после `cgroup.kill`.
- **Рестарт на `appd`** не спира приложенията; новият процес ги поема.
- Дневници: `~/.cache/shell/logs/<пакет>/`, последните пет.

## Шината

Рамка: 4 байта дължина (big-endian) и JSON, вижте `internal/bus/wire.go`.

| Request | Полета |
|---|---|
| `app.list` | – |
| `app.install` | `source_path`, `replace` |
| `app.launch` | `package_id`, `args`, `uri`, `wayland_display`, `limits` |
| `app.stop` | `package_id`, `instance_id`, `force` |
| `app.uninstall` | `package_id`, `force` |

Notice: `catalog.ready`, `catalog.app_registered`, `app_updated`,
`app_removed`, `app_invalid`; `app.installing`, `install_finished`, `starting`,
`bound`, `exited`, `launch_failed`; от Sora – `window.opened`, `window.closed`.

## Ограничения

- **Това не е sandbox.** Приложенията имат правата на потребителя. Шината само
  не им дава да командват други приложения.
- Подписите на AppImage не се проверяват.
- Само AppImage тип 2. Приложения само за X11 не тръгват: Klara няма Xwayland.
- Забило приложение не се открива автоматично.
