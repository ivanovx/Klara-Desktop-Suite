# Klara Desktop Suite

Десктоп система за Linux с Wayland. Обвивката е изцяло на Dart/Flutter.

| Компонент | Какво е |
|---|---|
| **Klara** | системата / композиторът |
| **Sora** | десктоп обвивката (`sora/`) |
| **Dock** | `packages/klara_dock` |
| **Pane** | горният панел с менюта (`packages/klara_pane`) |
| **Аплети** | Wi-Fi, Bluetooth, звук, яркост, батерия, език, часовник и др. горе вдясно (`packages/klara_applets`) |
| **Skal** | терминалът: табове, панели, търсене, профили (`packages/klara_skal`, `skal/`) |
| **Стил** | GTK и Qt програмите изглеждат и се държат като прозорците на Klara ([`style/`](style/), [`klara/styles/`](klara/styles/)) |
| **Pod** | инсталира и управлява AppImage приложенията ([Pod/README.md](Pod/README.md)) |
| **Сесия** | вход, изход, заключване и акаунти ([session/README.md](session/README.md)) |

Архитектура и поведение: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md). Спецификации: [specs/](specs/).

## Стартиране (Windows/Linux за разработка)

```sh
cd sora
flutter pub get
flutter run -d windows     # или: -d linux
```

Dev клавиши: `Ctrl+Shift+T` включва и изключва Reduce Transparency,
`Ctrl+Shift+D` превключва тъмното стъкло, `Ctrl+←/→` сменя Space,
`Ctrl+↑` (или F3) отваря Mission Control, `Ctrl+↓` Exposé на приложението,
`Space` Quick Look, `Esc` затваря. Всички клавиши на Finder са в
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

`F4` отваря Launchpad, `Super+Ctrl+Q` заключва, `Super+Shift+Q` е изход.

**Внимание:** Finder работи с истинските файлове на потребителя: мести,
преименува и трие. Повечето действия се връщат с `Ctrl+Z`; изпразването на
коша и „Delete Immediately“ не се връщат.
Двете настройки са и в Control Centre в Pane, както и в System Settings → Menu Bar.

## Klara: истински композитор (Linux / WSLg)

`klara/` е wlroots композитор с вграден Flutter engine. Sora е целият екран, а
Wayland клиентите се показват в прозорци с рамката на Sora. За вида на Qt
програмите инсталирайте `qt6-base-dev` (и `qtbase5-dev`) преди `meson setup`.

```sh
klara/tools/fetch-engine.sh
meson setup klara/build klara && ninja -C klara/build
(cd sora && flutter build bundle --debug)
(cd Pod && go build -o bin/ ./cmd/...)      # AppImage и сесията, Go 1.27
klara/tools/run-nested.sh -s klara/build/klara-demo-client
```

Като истинска сесия с екран за вход: [session/README.md](session/README.md).
Зависимостите и подробностите са в
[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#klara--композиторът).

## Тестове

```sh
cd packages/klara_dock && flutter test   # също klara_applets, klara_pane, klara_core, klara_finder, klara_wayland, klara_pod, klara_session, klara_skal, klara_vt, sora
flutter analyze sora packages
(cd Pod && go test -race ./...)       # ttbusd, appd и sessiond
meson test -C klara/build              # C тестовете на Klara (в Linux)
```

## Икони

Иконите в `sora/assets/icons` са подмножество от
[Papirus](https://github.com/PapirusDevelopmentTeam/papirus-icon-theme)
(GPL-3.0, вижте `sora/assets/icons/LICENSE-Papirus`).
